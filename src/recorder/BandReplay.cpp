// Lyra — BandReplay (see BandReplay.h).

#include "recorder/BandReplay.h"

#include "hl2_stream.h"
#include "prefs.h"
#include "recorder/IqTap.h"
#include "wdsp_engine.h"

#include <algorithm>
#include <chrono>
#include <cmath>

namespace lyra::recorder {

namespace {
constexpr uint64_t kBlock = BandRing::kFrames;
// The usable part of the recorded width, each side of the centre: the edges
// are the decimator's slopes.
constexpr double kReach = 0.46;

int64_t nowMs() {
    using namespace std::chrono;
    return duration_cast<milliseconds>(system_clock::now().time_since_epoch()).count();
}
QString mhz(double hz) { return QString::number(hz / 1e6, 'f', 3); }
} // namespace

std::atomic<BandReplay *> BandReplay::feeding_{nullptr};

BandReplay::BandReplay(lyra::ipc::HL2Stream *stream, lyra::dsp::WdspEngine *engine,
                       lyra::ui::Prefs *prefs, QString dir, QObject *parent)
    : QObject(parent), stream_(stream), engine_(engine), prefs_(prefs), dir_(std::move(dir)) {
    settle_.setSingleShot(true);
    settle_.setInterval(300);
    connect(&settle_, &QTimer::timeout, this, [this] {
        if (enabled_ && stream_->isRunning()) history_.start(prefs_->sampleRate());
        emit changed();
    });
    const auto modeIs = [this] { liveMode_.store(bandModeIndex(prefs_->mode().toStdString())); };
    modeIs();
    connect(prefs_, &lyra::ui::Prefs::modeChanged, this, modeIs);
    onAir_.store(stream_->txDisplayActive());
    connect(stream_, &lyra::ipc::HL2Stream::txDisplayActiveChanged, this, [this](bool on) {
        onAir_.store(on);
        emit changed();
    });
    // A radio that stopped or was lost, or that now sends at another rate:
    // live again first, then start afresh.
    connect(stream_, &lyra::ipc::HL2Stream::runningChanged, this, &BandReplay::restartHistory);
    connect(prefs_, &lyra::ui::Prefs::sampleRateChanged, this, &BandReplay::restartHistory);
    connect(stream_, &lyra::ipc::HL2Stream::bandReplayRefused, this, [this](bool keying) {
        emit message(keying ? tr("Transmit is off while the band replays. Click Live first.")
                            : tr("The band is replaying. Click Live first."));
    });
    feeding_.store(this);
}

BandReplay::~BandReplay() {
    shutdown();
    if (lister_.joinable()) lister_.join();
}

void BandReplay::feedRadio(int n, const double *iq) {
    BandReplay *me = feeding_.load(std::memory_order_acquire);
    if (!me || me->onAir_.load(std::memory_order_relaxed)) return;
    BandMark now;
    now.centerHz = me->stream_->rx1HardwareHz();
    now.dialHz   = now.centerHz + std::llround(me->stream_->rx1ShiftHz());
    now.mode     = me->liveMode_.load(std::memory_order_relaxed);
    now.utcMs    = nowMs();
    me->history_.feed(n, iq, now);
}

void BandReplay::setEnabled(bool on) {
    if (on == enabled_) return;
    enabled_ = on;
    restartHistory();
    if (on) refreshFiles();
}

void BandReplay::restartHistory() {
    goLive();
    history_.stop();
    if (enabled_ && stream_->isRunning()) settle_.start();
    else settle_.stop();
    emit changed();
}

bool BandReplay::available() const {
    return enabled_ && stream_->isRunning() && (active() || !IqTap::instance().radioHeld());
}

double BandReplay::historySec() const {
    const auto ring = history_.ring();
    return ring ? double((ring->head() - ring->oldest()) * kBlock) / ring->rate() : 0.0;
}

// ---- the replay ----------------------------------------------------------

bool BandReplay::rewind(double secondsBack) {
    const auto ring = history_.ring();
    if (!available() || !ring || ring->head() == 0) {
        emit message(tr("There is nothing to rewind yet."));
        return false;
    }
    const uint64_t first = ring->oldest() * kBlock, end = ring->head() * kBlock;
    const uint64_t back  = uint64_t(std::max(0.0, secondsBack) * ring->rate());
    const uint64_t at    = back < end - first ? end - back : first;
    if (active() && !fromFile()) {
        source_->seek(at);
        emit changed();
        return true;
    }
    return play(std::make_shared<HistorySource>(ring), at, {});
}

void BandReplay::skip(double seconds) {
    if (!active()) return;
    const Timeline t = timeline();
    if (t.position + seconds >= t.length) goLive();
    else seek(t.position + seconds);
}

void BandReplay::seek(double seconds) {
    if (!active()) return;
    const uint64_t first = source_->begin(), end = source_->end();
    source_->seek(std::min(end, first + uint64_t(std::max(0.0, seconds) * rate_)));
    emit changed();
}

bool BandReplay::openFile(const QString &path) {
    if (!available()) {
        emit message(tr("Start the radio to replay a recording."));
        return false;
    }
    std::string why;
    std::shared_ptr<BandSource> file = FileSource::open(path.toStdString(), &why);
    if (!file) {
        emit message(QString::fromStdString(why));
        return false;
    }
    return play(std::move(file), 0, path);
}

bool BandReplay::play(std::shared_ptr<BandSource> source, uint64_t at, const QString &path) {
    const bool wasActive = active();
    if (wasActive) {
        stopPlayer();
    } else {
        if (!stream_->beginBandReplay()) {
            emit message(tr("Stop transmitting first, then rewind."));
            return false;
        }
        prefs_->holdMode(true);
        IqTap::instance().holdRadio(true);
        engine_->setBandReplay(true);
        liveRate_ = prefs_->sampleRate();
        dial_     = stream_->rx1HardwareHz() + std::llround(stream_->rx1ShiftHz());
        mode_      = prefs_->mode();
        bandwidth_ = prefs_->rxBandwidth();
        filterLow_ = prefs_->filterLow();
    }
    source_ = std::move(source);
    path_   = path;
    rate_   = source_->sampleRate();
    const int run = ++run_;
    engine_->setBandReplayRate(rate_);

    const BandMark mark = source_->markAt(at);
    centre_ = mark.centerHz;
    // The band as it was a moment ago keeps the operator's dial; a recording
    // opens where it was made.
    if (!path_.isEmpty() || !covers(dial_, centre_)) takeMark(mark);

    source_->onCentre = [this, run](const BandMark &m) {
        const bool moved = centreIs(m);
        QMetaObject::invokeMethod(this, [this, run, m, moved] {
            if (run != run_ || !active()) return;
            if (moved && m.mode >= 0) applyMode(QString::fromStdString(bandModeName(m.mode)));
            emit changed();
        }, Qt::QueuedConnection);
    };
    source_->onEnded = [this, run] {
        QMetaObject::invokeMethod(this, [this, run] { if (run == run_) goLive(); }, Qt::QueuedConnection);
    };
    startPlayer(at);
    emit changed();
    return true;
}

void BandReplay::startPlayer(uint64_t at) {
    engine_->setRxShiftHz(double(dial_ - centre_));
    source_->seek(at);
    lyra::dsp::WdspEngine *engine = engine_;
    // RX2 has no recording: it hears nothing, in step, as the mixer needs both.
    auto quiet = std::make_shared<std::vector<double>>();
    IqTap::instance().startPlayback(source_, [engine, quiet](int n, const double *iq) {
        if (quiet->size() < size_t(2 * n)) quiet->assign(size_t(2 * n), 0.0);
        engine->feedIqRx2(quiet->data(), n);
        engine->feedIq(iq, n);
    }, false);
}

void BandReplay::stopPlayer() {
    ++run_;
    IqTap::instance().stopPlayback();
    source_.reset();
}

void BandReplay::goLive() {
    if (!active()) return;
    stopPlayer();                               // the radio is still held off
    path_.clear();
    engine_->setBandReplayRate(liveRate_);
    engine_->setMode(prefs_->mode());
    engine_->setBandwidth(prefs_->rxBandwidth());
    engine_->setFilterLowHz(prefs_->filterLow());
    engine_->setRxShiftHz(stream_->rx1ShiftHz());
    engine_->setBandReplay(false);
    prefs_->holdMode(false);
    stream_->endBandReplay();                   // keys work again from here
    IqTap::instance().holdRadio(false);
    emit changed();
}

void BandReplay::shutdown() {
    BandReplay *me = this;
    goLive();
    enabled_ = false;
    settle_.stop();
    feeding_.compare_exchange_strong(me, nullptr);
    history_.stop();
    if (saver_.joinable()) {
        for (int i = 0; i < 80 && !saverDone_.load(); ++i)
            std::this_thread::sleep_for(std::chrono::milliseconds(50));
        cancel_.store(true);
        saver_.join();
    }
}

BandReplay::Timeline BandReplay::timeline() const {
    std::shared_ptr<BandSource> source = source_;
    if (!source) {
        if (!history_.ring()) return {};
        source = std::make_shared<HistorySource>(history_.ring());
    }
    const uint64_t first = source->begin(), end = std::max(first, source->end());
    const uint64_t at    = source_ ? std::clamp(source->position(), first, end) : end;
    const double   rate  = source->sampleRate();
    Timeline t;
    t.length   = double(end - first) / rate;
    t.position = double(at - first) / rate;
    t.back     = double(end - at) / rate;
    if (end > first) {
        t.startUtcMs    = source->markAt(first).utcMs;
        t.positionUtcMs = source->markAt(std::min(at, end - 1)).utcMs;
        t.endUtcMs      = source->markAt(end - 1).utcMs;
    }
    return t;
}

// ---- its receiver --------------------------------------------------------

bool BandReplay::covers(qint64 dial, qint64 centre) const {
    return std::abs(double(dial - centre)) <= kReach * rate_;
}

qint64 BandReplay::dialFrom(const BandMark &mark) const {
    return covers(mark.dialHz, mark.centerHz) ? mark.dialHz : mark.centerHz;
}

qint64 BandReplay::dialHz() const { std::lock_guard lk(tuneMtx_); return dial_; }
qint64 BandReplay::centreHz() const { std::lock_guard lk(tuneMtx_); return centre_; }

bool BandReplay::centreIs(const BandMark &mark) {
    std::lock_guard lk(tuneMtx_);
    if (mark.centerHz == centre_) return false;
    centre_ = mark.centerHz;
    const bool gone = !covers(dial_, centre_);
    if (gone) dial_ = dialFrom(mark);
    engine_->setRxShiftHz(double(dial_ - centre_));
    return gone;
}

void BandReplay::takeMark(const BandMark &mark) {
    dial_ = dialFrom(mark);
    if (mark.mode >= 0) applyMode(QString::fromStdString(bandModeName(mark.mode)));
}

bool BandReplay::tune(qint64 hz) {
    if (!active()) return false;
    {
        std::lock_guard lk(tuneMtx_);
        if (std::abs(double(hz - centre_)) <= 0.5 * rate_) {
            const qint64 reach = qint64(kReach * rate_);
            dial_ = std::clamp(hz, centre_ - reach, centre_ + reach);
            engine_->setRxShiftHz(double(dial_ - centre_));
            hz = 0;
        }
    }
    if (hz != 0) {
        const double c = double(centreHz()), r = kReach * rate_;
        emit message(tr("The recording covers %1 to %2 MHz.").arg(mhz(c - r), mhz(c + r)));
        return false;
    }
    emit changed();
    return true;
}

void BandReplay::applyMode(const QString &mode) {
    if (mode.isEmpty() || mode == mode_) return;
    mode_      = mode;
    bandwidth_ = prefs_->rxBandwidthFor(mode);
    engine_->setMode(mode);
    engine_->setBandwidth(bandwidth_);
}

void BandReplay::setMode(const QString &mode) {
    if (!active()) return;
    applyMode(mode);
    emit changed();
}

void BandReplay::setBandwidth(int hz) {
    if (!active()) return;
    engine_->setBandwidth(hz);
    bandwidth_ = hz;
    emit changed();
}

void BandReplay::setFilterLow(int hz) {
    if (!active()) return;
    engine_->setFilterLowHz(hz);
    filterLow_ = engine_->filterLowHz();
    emit changed();
}

// ---- files ---------------------------------------------------------------

bool BandReplay::save(double secondsBack) {
    const auto ring = history_.ring();
    if (!ring) return saveFrames(0);
    const uint64_t end = ring->head() * kBlock, back = uint64_t(std::max(0.0, secondsBack) * ring->rate());
    return saveFrames(back < end ? end - back : 0);
}

bool BandReplay::saveFromHere() {
    return active() && !fromFile() && saveFrames(source_->position());
}

bool BandReplay::saveFrames(uint64_t from) {
    const auto ring = history_.ring();
    if (saving_) return false;
    if (!ring || ring->head() == ring->oldest()) {
        emit message(tr("There is nothing to save yet."));
        return false;
    }
    from = std::max(from, ring->oldest() * kBlock);
    const uint64_t to = ring->head() * kBlock;
    if (saver_.joinable()) saver_.join();       // the last one, long done
    saving_ = true;
    saverDone_.store(false);
    saver_ = std::thread([this, ring, from, to, dir = dir_.toStdString()] {
        const BandSaved r = saveBand(*ring, from, to, dir, &cancel_);
        QMetaObject::invokeMethod(this, [this, r] {
            saving_ = false;
            if (r.path.empty()) {
                emit message(QString::fromStdString(r.error));
            } else {
                emit message(tr("Saved %1 s of the band.").arg(std::llround(r.seconds)));
                emit saved(QString::fromStdString(r.path));
                refreshFiles();
            }
            emit changed();
        }, Qt::QueuedConnection);
        saverDone_.store(true);
    });
    emit changed();
    return true;
}

void BandReplay::refreshFiles() {
    if (listing_) { listAgain_ = true; return; }
    if (lister_.joinable()) lister_.join();
    listing_ = true;
    lister_ = std::thread([this, dir = dir_.toStdString()] {
        auto found = listBands(dir);
        QMetaObject::invokeMethod(this, [this, found = std::move(found)] {
            files_ = found;
            listing_ = false;
            emit filesChanged();
            if (std::exchange(listAgain_, false)) refreshFiles();
        }, Qt::QueuedConnection);
    });
}

} // namespace lyra::recorder

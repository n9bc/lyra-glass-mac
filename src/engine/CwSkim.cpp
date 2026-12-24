#include "engine/CwSkim.h"
#include "engine/SkimDxcc.h"

#include "bandplan.h"
#include "dsp/skim/SkimSpan.h"
#include "dsp/skim/SkimWorker.h"
#include "hl2_stream.h"
#include "prefs.h"
#include "spotstore.h"
#include "wdsp_engine.h"

#include <QSettings>
#include <QTimer>

#include <algorithm>
#include <cmath>
#include <mutex>
#include <thread>
#include <unordered_set>

namespace lyra::engine {

namespace {
constexpr auto kKeyEnabled = "cwSkim/enabled";
constexpr int  kTickMs = 100;                  // rows publish at most ~10 a second
constexpr int  kKnownRefreshTicks = 600;       // re-read the Known calls every minute
constexpr quint32 kSkimArgb = 0xFF00E5FFu;     // cyan (ticket 06 makes it a setting)
// The HL2's raw RX1 IQ is spectrally reversed (see WdspEngine::zeroBeatOffsetHz).
constexpr bool kSpectrumReversed = true;

using lyra::dsp::skim::SkimWorker;

// Known calls shared with the decoder pool's threads: a snapshot swapped whole.
struct KnownCalls {
    std::mutex mx;
    std::shared_ptr<const std::unordered_set<std::string>> set =
        std::make_shared<std::unordered_set<std::string>>();
};
KnownCalls &known() { static KnownCalls k; return k; }
}

CwSkim::CwSkim(lyra::ui::Prefs *prefs, lyra::ipc::HL2Stream *stream,
               lyra::dsp::WdspEngine *engine, lyra::ui::SpotStore *spots,
               std::function<qint64()> centreHz, bool playback, QObject *parent)
    : QObject(parent), prefs_(prefs), stream_(stream), engine_(engine),
      spotStore_(spots), centreHz_(std::move(centreHz)),
      worker_(std::make_unique<SkimWorker>()) {
    SkimWorker::Config cfg;
    if (engine_) cfg.modelDir = engine_->cwModelDir().toStdString();
    cfg.workers = std::clamp(int(std::thread::hardware_concurrency()) / 4, 2, 4);
    cfg.waitWhenBehind = playback;
    cfg.spectrumReversed = kSpectrumReversed;
    cfg.hasRealPrefix = skimHasDxccPrefix;
    worker_->setConfig(cfg);
    worker_->setKnownCall([](const std::string &c) {
        std::shared_ptr<const std::unordered_set<std::string>> s;
        { std::lock_guard<std::mutex> lk(known().mx); s = known().set; }
        return s->count(c) > 0;
    });
    if (engine_) engine_->setSkimTap(worker_.get());

    timer_ = new QTimer(this);
    timer_->setInterval(kTickMs);
    connect(timer_, &QTimer::timeout, this, &CwSkim::tick);
    columnTimer_ = new QTimer(this);
    connect(columnTimer_, &QTimer::timeout, this, &CwSkim::columnTick);
    if (prefs_) connect(prefs_, &lyra::ui::Prefs::waterfallSpeedChanged, this, &CwSkim::liveChanged);
    if (stream_) {
        connect(stream_, &lyra::ipc::HL2Stream::moxActiveChanged, this, [this](bool) { updateTransmitting(); });
        connect(stream_, &lyra::ipc::HL2Stream::txDisplayActiveChanged, this, [this](bool) { updateTransmitting(); });
    }
    // LYRA_CW_SKIM=1 turns it on at launch (headless IQ playback demos), the
    // same as the switch, so it is saved.
    if (qEnvironmentVariableIntValue("LYRA_CW_SKIM") == 1
        || QSettings().value(QString::fromLatin1(kKeyEnabled), false).toBool())
        setEnabled(true);
}

CwSkim::~CwSkim() = default;

void CwSkim::setEnabled(bool on) {
    if (on == enabled_) return;
    enabled_ = on;
    QSettings().setValue(QString::fromLatin1(kKeyEnabled), on);
    if (on) {
        refreshKnownCalls();
        updateSpan();
        updateTransmitting();
        worker_->setEnabled(true);
        timer_->start();
        qInfo("[cwskim] on (model dir %s)", qUtf8Printable(engine_ ? engine_->cwModelDir() : QString()));
    } else {
        timer_->stop();
        worker_->setEnabled(false);
        for (auto it = pushed_.cbegin(); it != pushed_.cend(); ++it)
            if (spotStore_) spotStore_->endSkim(it.key());
        pushed_.clear();
        rows_.clear();
        spots_.clear();
        emit rowsChanged();
        emit spotsChanged();
        qInfo("[cwskim] off");
    }
    runColumnTimer();
    tick();
    emit enabledChanged();
}

void CwSkim::tuneTo(double freqHz) {
    if (!stream_ || freqHz <= 0) return;
    const QString cur = prefs_ ? prefs_->mode() : QString();
    const QString mode = (cur == QLatin1String("CWL") || cur == QLatin1String("CWU"))
                             ? cur : QStringLiteral("CWU");
    // Spot convention: freqHz is the carrier; the DDS sits pitch Hz off it.
    qint64 dds = qint64(std::llround(freqHz));
    if (engine_) dds -= engine_->cwMarkerOffsetForMode(mode);
    if (stream_->txBlocksBandJump(quint32(dds))) return;
    if (prefs_ && mode != cur) prefs_->setMode(mode);
    stream_->setRx1FreqHz(quint32(dds));
}

QString CwSkim::skimColor() const {
    return spotStore_ ? spotStore_->skimColor() : QStringLiteral("#00e5ff");
}

int CwSkim::spectrumRowsPerSecond() const { return prefs_ ? prefs_->waterfallSpeed() : 20; }

void CwSkim::setColumnsPerSecond(double perSecond) {
    if (perSecond == columnsPerSecond_) return;
    columnsPerSecond_ = perSecond;
    worker_->setColumnsPerSecond(perSecond);
    runColumnTimer();
}

// Twice a column, so that they come evenly: the 100 ms tick would hand over
// none, then two, of ten a second.
void CwSkim::runColumnTimer() {
    if (enabled_ && columnsPerSecond_ > 0)
        columnTimer_->start(std::clamp(int(500 / columnsPerSecond_), 16, kTickMs));
    else
        columnTimer_->stop();
}

void CwSkim::columnTick() {
    const qint64 serial = worker_->columnSerial();
    if (serial == columnSerial_) return;
    columnSerial_ = serial;
    emit columnsChanged();
}

qint64 CwSkim::columnSerial() const { return worker_->columnSerial(); }

std::vector<CwSkim::Column> CwSkim::columnsAfter(qint64 serial) const {
    std::vector<Column> out;
    for (auto &c : worker_->columnsAfter(serial))
        out.push_back({c.serial, c.lowHz, c.binHz, std::move(c.db)});
    return out;
}

void CwSkim::shutdown() {
    timer_->stop();
    columnTimer_->stop();
    worker_->setEnabled(false);
}

void CwSkim::refreshKnownCalls() {
    if (!engine_) return;
    const auto calls = engine_->cwKnownCalls();
    std::shared_ptr<const std::unordered_set<std::string>> s =
        std::make_shared<std::unordered_set<std::string>>(calls.begin(), calls.end());
    std::lock_guard<std::mutex> lk(known().mx);
    known().set = std::move(s);
}

void CwSkim::updateSpan() {
    const double centre = centreHz_ ? double(centreHz_()) : 0.0;
    const int rate = worker_->iqRate();
    std::optional<lyra::dsp::skim::Segment> span;
    if (centre > 0 && rate > 0) {
        std::vector<lyra::dsp::skim::Segment> segs;
        for (const auto &p : lyra::ui::usCwSegments()) segs.push_back({double(p.first), double(p.second)});
        span = lyra::dsp::skim::skimSpan(centre, rate, segs);
    }
    worker_->setSpan(centre, span);
    double vfo = 0;
    if (stream_) {
        vfo = double(stream_->rx1FreqHz());
        if (engine_ && prefs_) vfo += engine_->cwMarkerOffsetForMode(prefs_->mode());
    }
    const double lo = span ? span->lowHz : 0, hi = span ? span->highHz : 0;
    if (vfo != vfoHz_ || lo != spanLowHz_ || hi != spanHighHz_) {
        vfoHz_ = vfo; spanLowHz_ = lo; spanHighHz_ = hi;
        emit liveChanged();
    }
}

void CwSkim::updateTransmitting() {
    const bool tx = stream_ && (stream_->moxActive() || stream_->txDisplayActive()
                                || stream_->keyIntentOrMox() || stream_->bandReplayOn());
    worker_->setTransmitting(tx);
}

void CwSkim::tick() {
    QString st;
    switch (enabled_ ? worker_->state() : SkimWorker::State::Off) {
    case SkimWorker::State::Off:            st = QStringLiteral("off"); break;
    case SkimWorker::State::Loading:        st = QStringLiteral("loading"); break;
    case SkimWorker::State::NoModel:        st = QStringLiteral("model not found"); break;
    case SkimWorker::State::OutsideSegment: st = QStringLiteral("outside CW segment"); break;
    case SkimWorker::State::Transmitting:   st = stream_ && stream_->bandReplayOn() ? QStringLiteral("paused for band replay")
                                                : QStringLiteral("paused for TX"); break;
    case SkimWorker::State::Running:        st = QStringLiteral("skimming"); break;
    }
    if (st != status_) {
        status_ = st;
        if (st == QLatin1String("model not found"))
            qWarning("[cwskim] Deep CW model not loaded: %s", worker_->lastError().c_str());
        emit statusChanged();
    }
    if (!enabled_) return;
    updateSpan();
    updateTransmitting();
    if (++knownTicks_ >= kKnownRefreshTicks) { knownTicks_ = 0; refreshKnownCalls(); }
    publish();
}

void CwSkim::publish() {
    const auto rows = worker_->rows();
    qint64 stamp = qint64(rows.size());
    for (const auto &r : rows) stamp = stamp * 31 + r.lastHeardMs + qint64(r.text.size()) + r.id;
    if (stamp != rowsStamp_) {
        rowsStamp_ = stamp;
        rows_.clear();
        rows_.reserve(int(rows.size()));
        for (const auto &r : rows)
            rows_.append({r.id, r.freqHz, r.snrDb, r.wpm, QString::fromStdString(r.text),
                          r.firstSeenMs, r.lastHeardMs});
        emit rowsChanged();
    }

    const auto spots = worker_->spots();
    QVector<Spot> out;
    out.reserve(int(spots.size()));
    QHash<QString, qint64> live;
    bool changed = int(spots.size()) != spots_.size();
    for (const auto &s : spots) {
        Spot sp{QString::fromStdString(s.call), s.freqHz, s.snrDb, 0, s.lastHeardMs};
        for (const auto &r : rows)       // the WPM of the row it was heard on
            if (std::fabs(r.freqHz - s.freqHz) < 150) { sp.wpm = r.wpm; break; }
        out.append(sp);
        live.insert(sp.call, sp.lastHeardMs);
        if (spotStore_ && pushed_.value(sp.call, -1) != sp.lastHeardMs) {
            const QString text = QStringLiteral("CW Skim %1 dB%2")
                .arg(int(std::lround(sp.snrDb)))
                .arg(sp.wpm > 0 ? QStringLiteral(" %1 WPM").arg(sp.wpm) : QString());
            spotStore_->addSpot(sp.call, QStringLiteral("CW"), qint64(std::llround(sp.freqHz)),
                                kSkimArgb, text, QStringLiteral("skimmer"));
            changed = true;
        }
    }
    for (auto it = pushed_.cbegin(); it != pushed_.cend(); ++it)
        if (!live.contains(it.key()) && spotStore_)
            spotStore_->endSkim(it.key());
    pushed_ = live;
    if (changed) {
        spots_ = out;
        emit spotsChanged();
    }
}

} // namespace lyra::engine

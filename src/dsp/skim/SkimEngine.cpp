#include "dsp/skim/SkimEngine.h"

#include <algorithm>
#include <cmath>

#include "dsp/skim/SkimChannelizer.h"
#include "dsp/skim/SkimDecoderPool.h"
#include "dsp/skim/SkimSignalFinder.h"

namespace lyra::dsp::skim {

namespace {
constexpr double    kLookS        = 0.5;              // how often the finder's list is read
constexpr double    kSameSignalHz = 50.0;             // a found signal this close is the same row
constexpr long long kLostMs       = 20 * 1000;        // stop decoding a signal not found for this long
constexpr long long kRowLifeMs    = 2 * 60 * 1000;    // a row goes 2 min after it was last heard
// A row that has copied fewer than kMinRowCopy characters this long after it
// opened is no CW signal (a drifting carrier, a digital signal, noise; Deep CW
// copies a stray letter or two off those): it goes, with its channel.  A CW
// station at 12 WPM sends about 25 characters in that time.
constexpr long long kNoCopyMs     = 20 * 1000;
constexpr long      kMinRowCopy   = 8;
constexpr size_t    kMaxText      = 400;              // characters of text kept per row
constexpr size_t    kMaxTracks    = 200;              // follow at most this many signals at once
// A Deep CW window takes about 60 ms on an M5 core and each channel wants one
// every 2 s: about 30 channels a worker.  Uncapped, 80 m on 2026-12-05 (~150
// channels, mostly carriers) made two workers skip nearly half of all windows,
// and the busy Nov 29 capture ran 10 s behind live.  At 30 a worker no window
// is skipped and both keep pace; the price is on a packed band, where Nov 29's
// first minute copied 69 stations instead of 129.
constexpr int       kChannelsPerWorker = 30;
// A strong signal's keying sidebands can look like a weak signal ~100 Hz away.
constexpr double    kSidebandHz   = 150.0;
constexpr float     kSidebandDb   = 15.0f;
// A carrier sweeping through the band leaves the kSameSignalHz match behind
// and would open a fresh row every ~100 Hz.  A new signal is that carrier when
// at least kSweepSteps rows (or earlier sweep steps) opened within kSweepMs and
// kSweepHz of it, all on one side, the older ones farther, and each copied next
// to nothing and is no longer found where it opened: it opens no row, and is
// kept as a step so the sweep is followed on.  (The finder's 4 s history
// smears a fast sweep over a few hundred Hz, so only steps that old count as
// gone.)  Nor does a row open beside one just dropped for copying nothing.
constexpr long long kSweepMs      = 12 * 1000;
constexpr double    kSweepHz      = 700.0;
constexpr int       kSweepSteps   = 2;
constexpr double    kSweepTrendHz = 30.0;
constexpr double    kNearDroppedHz = 150.0;
constexpr long long kDroppedMs    = 20 * 1000;
constexpr size_t    kWpmHistory   = 5;                // WPM shown = median of the last few windows
// A window's WPM counts only if it decoded this many characters.  A window of
// noise (the sender listening, or a signal too weak to copy) still passes the
// keying gate now and then, Deep CW copies a stray letter from it, and the
// keying envelope of noise reads 40-60 WPM.
constexpr int       kWpmMinChars  = 3;
// A window "hears" its row (keeps it alive) only if it copied this many
// characters: with the skim's low keying gate, noise windows now and then
// pass and Deep CW copies a stray letter from them.
constexpr int       kHeardMinChars = 2;
}

SkimEngine::SkimEngine(Options o)
    : opt_(o),
      finder_(std::make_unique<SkimSignalFinder>(o.iqRate)),
      chan_(std::make_unique<SkimChannelizer>(o.iqRate)),
      waterfall_(o.iqRate),
      rules_([this](const std::string& c) { return isKnown_ && isKnown_(c); }, o.hasRealPrefix),
      columnSerial_(o.columnSerial) {
    SkimDecoderPool::Options po;
    po.workers = o.workers;
    po.waitWhenBehind = o.waitWhenBehind;
    // Live, decode no more channels than the workers keep up with (playback
    // waits instead, so it decodes them all).
    if (!o.waitWhenBehind) po.maxChannels = std::max(1, o.workers) * kChannelsPerWorker;
    pool_ = std::make_unique<SkimDecoderPool>(po);
    pool_->onText = [this](int ch, const std::string& t, int wpm) { onText(ch, t, wpm); };
}

SkimEngine::~SkimEngine() { pool_.reset(); }   // joins the workers before the rest goes

bool SkimEngine::loadModel(const std::string& dir, const std::string& stem) {
    return pool_->loadModel(dir, stem);
}
bool SkimEngine::ready() const { return pool_->ready(); }
std::string SkimEngine::lastError() const { return pool_->lastError(); }

void SkimEngine::setKnownCall(std::function<bool(const std::string&)> isKnown) {
    std::lock_guard<std::mutex> lk(mx_);
    isKnown_ = std::move(isKnown);
}

void SkimEngine::setSpan(double centreHz, double lowHz, double highHz) {
    if (haveSpan_ && centreHz == centreHz_ && lowHz == lowHz_ && highHz == highHz_) return;
    if (!haveSpan_ || centreHz != centreHz_) {
        finder_->setSpan(centreHz, lowHz, highHz);
        chan_->setCentre(centreHz);
    } else {
        finder_->setSpan(centreHz, lowHz, highHz);
    }
    waterfall_.setSpan(centreHz, lowHz, highHz);
    haveSpan_ = true;
    centreHz_ = centreHz; lowHz_ = lowHz; highHz_ = highHz;
    std::lock_guard<std::mutex> lk(mx_);
    for (auto it = tracks_.begin(); it != tracks_.end();) {
        const double f = rows_[it->second.rowId].freqHz;
        if (f < lowHz || f > highHz) {
            chan_->removeChannel(it->first);
            pool_->removeChannel(it->first);
            it = tracks_.erase(it);
        } else {
            ++it;
        }
    }
    std::erase_if(rows_, [&](const auto& kv) { return kv.second.freqHz < lowHz || kv.second.freqHz > highHz; });
}

void SkimEngine::clearSpan() {
    haveSpan_ = false;
    std::lock_guard<std::mutex> lk(mx_);
    for (auto& [ch, t] : tracks_) {
        chan_->removeChannel(ch);
        pool_->removeChannel(ch);
    }
    tracks_.clear();
    rows_.clear();
}

void SkimEngine::setTransmitting(bool on) {
    transmitting_.store(on);
    std::lock_guard<std::mutex> lk(mx_);
    rules_.setTransmitting(on);
}

void SkimEngine::process(const std::complex<float>* iq, int n, const std::vector<int>& joins) {
    if (n <= 0) return;
    if (haveSpan_ && !transmitting_.load()) {
        const std::complex<float>* x = iq;
        if (opt_.spectrumReversed) {
            flipped_.resize(size_t(n));
            for (int i = 0; i < n; ++i) flipped_[size_t(i)] = std::conj(iq[i]);
            x = flipped_.data();
        }
        finder_->feed(x, n);
        chan_->feed(x, n, [this](int id, const float* a, int m) { pool_->push(id, a, m); });
        feedWaterfall(x, n, joins);
    } else {
        waterfall_.gap();
    }
    samples_.fetch_add(n);
    if (samples_.load() >= nextLookSamples_) {
        nextLookSamples_ = samples_.load() + (long long)(kLookS * opt_.iqRate);
        if (haveSpan_ && !transmitting_.load()) updateTracks();
        expire();
    }
}

void SkimEngine::drain() { pool_->drain(); }

long long SkimEngine::nowMs() const {
    return opt_.startMs + (long long)(double(samples_.load()) * 1000.0 / opt_.iqRate);
}

std::vector<SkimRow> SkimEngine::rows() const {
    std::lock_guard<std::mutex> lk(mx_);
    std::vector<SkimRow> out;
    out.reserve(rows_.size());
    for (const auto& [id, r] : rows_) out.push_back(r);
    return out;
}

std::vector<SkimColumn> SkimEngine::columnsAfter(long long serial) const {
    std::lock_guard<std::mutex> lk(mx_);
    auto it = std::find_if(columns_.begin(), columns_.end(), [&](const SkimColumn& c) { return c.serial > serial; });
    return {it, columns_.end()};
}

void SkimEngine::feedWaterfall(const std::complex<float>* iq, int n, const std::vector<int>& joins) {
    const double speed = columnsPerSecond_.load();
    if (speed != waterfallSpeed_) {
        if (waterfallSpeed_ <= 0) waterfall_.gap();
        waterfallSpeed_ = speed;
        waterfall_.setColumnsPerSecond(speed);
    }
    if (speed <= 0) return;
    auto keep = [this](SkimColumn&& c) {
        std::lock_guard<std::mutex> lk(mx_);
        c.serial = columnSerial_.load() + 1;
        columns_.push_back(std::move(c));
        if (columns_.size() > kKeptColumns) columns_.pop_front();
        columnSerial_.store(columns_.back().serial);
    };
    int from = 0;
    for (int join : joins) {
        waterfall_.feed(iq + from, join - from, keep);
        waterfall_.gap();
        from = join;
    }
    waterfall_.feed(iq + from, n - from, keep);
}

std::vector<SkimSpot> SkimEngine::spots() const {
    std::lock_guard<std::mutex> lk(mx_);
    return rules_.spots();
}

void SkimEngine::updateTracks() {
    auto found = finder_->signals();
    std::sort(found.begin(), found.end(),
              [](const SkimSignal& a, const SkimSignal& b) { return a.snrDb > b.snrDb; });
    const long long now = nowMs();
    std::lock_guard<std::mutex> lk(mx_);
    for (const SkimSignal& s : found) {
        if (s.freqHz < lowHz_ || s.freqHz > highHz_) continue;
        // A signal already followed: refresh it.
        Track* hit = nullptr;
        int hitCh = 0;
        for (auto& [ch, t] : tracks_)
            if (std::fabs(rows_[t.rowId].freqHz - s.freqHz) < kSameSignalHz) { hit = &t; hitCh = ch; break; }
        if (hit) {
            hit->lastFoundMs = now;
            rows_[hit->rowId].snrDb = s.snrDb;
            pool_->setStrength(hitCh, s.snrDb);
            continue;
        }
        if (tracks_.size() >= kMaxTracks) continue;
        bool sideband = false;
        for (auto& [ch, t] : tracks_) {
            const SkimRow& r = rows_[t.rowId];
            sideband |= std::fabs(r.freqHz - s.freqHz) < kSidebandHz && r.snrDb - s.snrDb > kSidebandDb;
        }
        if (sideband) continue;
        if (sweepOrNearDropped(s.freqHz, found, now)) continue;
        // A row whose decoding stopped: pick it up again; otherwise a new row.
        int rowId = 0;
        for (auto& [id, r] : rows_) {
            if (std::fabs(r.freqHz - s.freqHz) >= kSameSignalHz) continue;
            bool tracked = false;
            for (auto& [ch, t] : tracks_) tracked |= t.rowId == id;
            if (!tracked) { rowId = id; break; }
        }
        if (!rowId) {
            rowId = nextRowId_++;
            SkimRow r;
            r.id = rowId; r.freqHz = s.freqHz; r.snrDb = s.snrDb;
            r.firstSeenMs = r.lastHeardMs = now;
            rows_[rowId] = r;
            opened_.push_back({s.freqHz, now, rowId});
        }
        const int ch = chan_->addChannel(rows_[rowId].freqHz);
        pool_->setStrength(ch, s.snrDb);
        Track t;
        t.rowId = rowId;
        t.lastFoundMs = now;
        tracks_[ch] = t;
    }
    // Stop decoding signals the finder lost a while ago (the row stays).
    for (auto it = tracks_.begin(); it != tracks_.end();) {
        if (now - it->second.lastFoundMs > kLostMs) {
            chan_->removeChannel(it->first);
            pool_->removeChannel(it->first);
            it = tracks_.erase(it);
        } else {
            ++it;
        }
    }
}

bool SkimEngine::sweepOrNearDropped(double hz, const std::vector<SkimSignal>& found, long long now) {
    std::erase_if(dropped_, [&](const Opened& d) { return now - d.ms > kDroppedMs; });
    std::erase_if(opened_, [&](const Opened& o) { return now - o.ms > kSweepMs; });
    for (const Opened& d : dropped_)
        if (std::fabs(d.hz - hz) < kNearDroppedHz) return true;

    // Copied next to nothing, and no longer found where it opened.
    auto quietAndGone = [&](const Opened& o) {
        if (o.rowId) {
            auto r = rows_.find(o.rowId);
            if (r != rows_.end()
                && std::count_if(r->second.text.begin(), r->second.text.end(),
                                 [](char c) { return c != ' '; }) >= kMinRowCopy) return false;
        }
        for (const SkimSignal& f : found)
            if (std::fabs(f.freqHz - o.hz) < kSameSignalHz) return false;
        return true;
    };
    for (int side : {1, -1}) {
        std::vector<const Opened*> steps;
        for (const Opened& o : opened_) {
            const double d = (o.hz - hz) * side;   // > 0: on this side
            if (d >= kSameSignalHz && d <= kSweepHz && quietAndGone(o)) steps.push_back(&o);
        }
        if (int(steps.size()) < kSweepSteps) continue;
        std::sort(steps.begin(), steps.end(), [](const Opened* a, const Opened* b) { return a->ms < b->ms; });
        // On average the older half is farther than the newer half.
        const size_t half = steps.size() / 2;
        double older = 0, newer = 0;
        for (size_t i = 0; i < steps.size(); ++i)
            (i < half ? older : newer) += (steps[i]->hz - hz) * side;
        older /= double(half); newer /= double(steps.size() - half);
        if (older < newer + kSweepTrendHz) continue;
        opened_.push_back({hz, now, 0});   // follow the sweep on
        return true;
    }
    return false;
}

void SkimEngine::expire() {
    const long long now = nowMs();
    std::lock_guard<std::mutex> lk(mx_);
    for (auto it = rows_.begin(); it != rows_.end();) {
        const SkimRow& r = it->second;
        const bool neverCopied = now - r.firstSeenMs > kNoCopyMs
            && std::count_if(r.text.begin(), r.text.end(), [](char c) { return c != ' '; }) < kMinRowCopy;
        if (now - r.lastHeardMs <= kRowLifeMs && !neverCopied) { ++it; continue; }
        if (neverCopied) dropped_.push_back({r.freqHz, now, 0});
        for (auto t = tracks_.begin(); t != tracks_.end();) {
            if (t->second.rowId == it->first) {
                chan_->removeChannel(t->first);
                pool_->removeChannel(t->first);
                t = tracks_.erase(t);
            } else {
                ++t;
            }
        }
        it = rows_.erase(it);
    }
    rules_.tick(now);
}

void SkimEngine::onText(int channel, const std::string& text, int wpm) {
    if (transmitting_.load()) return;
    const long long now = nowMs();
    std::lock_guard<std::mutex> lk(mx_);
    auto t = tracks_.find(channel);
    if (t == tracks_.end()) return;
    auto r = rows_.find(t->second.rowId);
    if (r == rows_.end()) return;
    SkimRow& row = r->second;
    row.text += text;
    if (row.text.size() > kMaxText) row.text.erase(0, row.text.size() - kMaxText);
    const auto copied = std::count_if(text.begin(), text.end(), [](char c) { return c != ' '; });
    if (wpm > 0 && copied >= kWpmMinChars) {
        auto& h = t->second.wpms;
        h.push_back(wpm);
        if (h.size() > kWpmHistory) h.erase(h.begin());
        std::vector<int> m = h;
        std::nth_element(m.begin(), m.begin() + m.size() / 2, m.end());
        row.wpm = m[m.size() / 2];
    }
    if (copied >= kHeardMinChars) row.lastHeardMs = now;
    // Whole words go to the spot rules; a partial word waits for its space.
    std::string& w = t->second.word;
    w += text;
    const size_t cut = w.find_last_of(' ');
    if (cut == std::string::npos) return;
    rules_.heard(row.freqHz, row.snrDb, w.substr(0, cut + 1), now);
    w.erase(0, cut + 1);
}

}  // namespace lyra::dsp::skim

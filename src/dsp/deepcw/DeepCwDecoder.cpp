// SPDX-License-Identifier: MIT
// Copyright (C) 2026 Brent Crier (N9BC) - part of Lyra (GPLv3+) per NOTICE.md

#include "dsp/deepcw/DeepCwDecoder.h"

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <deque>
#include <utility>
#include <string>

#include "dsp/deepcw/DeepCwCommit.h"
#include "dsp/deepcw/DeepCwCtc.h"

namespace lyra::dsp {

namespace {
constexpr int    kSr        = 3200;
constexpr int    kWindow    = 6 * kSr;      // 19200 samples (6 s), zero-padded
constexpr double kWindowS   = 6.0;
constexpr int    kTickMs    = 400;          // re-decode ~2.5x/s
constexpr double kGuardBase = 1.3;          // a char this old is committed even when its
                                            // letter gap wasn't heard
constexpr double kGuardSlow = 2.4;          // that guard at very slow speeds (<=10 WPM)
constexpr int    kMinSamp   = kSr;          // need >=1 s buffered before decoding
constexpr float  kKeyingMin = 9.0f;         // default min keying ratio (p90/p10) to decode
                                            // (dead air ~4, keyed CW 12-600+) — gates
                                            // dead air / steady carriers so the model
                                            // doesn't hallucinate on no signal.  12
                                            // cut copy off below ~9 dB SNR (500 Hz)
                                            // although the model copies to ~6 dB;
                                            // white noise reads ~4.7.
constexpr float  kToneSpanHz = 80.0f;       // tone lock: pitch +/- this

// Env overrides for A/B on real signals:
//   LYRA_CW_TONELOCK=loudest  strongest tone anywhere in 400-1200 Hz
//   LYRA_CW_GATE=<ratio>      keying gate (p90/p10)
float envFloat(const char* name, float dflt) {
    const char* e = std::getenv(name);
    return e ? std::strtof(e, nullptr) : dflt;
}
bool envIs(const char* name, const char* value) {
    const char* e = std::getenv(name);
    if (!e) return false;
    std::string s(e);
    for (char& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return s == value;
}
}  // namespace

DeepCwDecoder::DeepCwDecoder() {
    ring_.assign(kWindow, 0.0f);
    // Initial blank penalty from LYRA_CW_BLANKPEN (default 0); the panel can
    // override it live via setBlankPenalty().
    if (const char* e = std::getenv("LYRA_CW_BLANKPEN"))
        blankPen_.store(std::strtof(e, nullptr), std::memory_order_relaxed);

    pinTone_   = !envIs("LYRA_CW_TONELOCK", "loudest");
    keyingMin_ = envFloat("LYRA_CW_GATE", kKeyingMin);
}

DeepCwDecoder::~DeepCwDecoder() {
    stopWorker();
}

bool DeepCwDecoder::loadModel(const std::string& modelDir, const std::string& stem) {
    const bool ok = model_.load(modelDir, stem);
    if (ok) startWorker();
    return ok;
}

void DeepCwDecoder::setSampleRate(double hz) {
    decim_.setInRate(hz);
    reset();
}

void DeepCwDecoder::reset() {
    std::lock_guard<std::mutex> lk(mx_);
    decim_.reset();
    std::fill(ring_.begin(), ring_.end(), 0.0f);
    total3200_  = 0;
    committedT_ = 0.0;
    ++gen_;                     // discard any in-flight worker result
}

void DeepCwDecoder::process(const float* mono, int nframes) {
    if (!model_.ready() || !mono || nframes <= 0) return;

    tmp_.clear();
    decim_.process(mono, nframes, tmp_);        // -> 3200 Hz
    if (tmp_.empty()) return;

    std::lock_guard<std::mutex> lk(mx_);
    const size_t p = tmp_.size();
    if (p >= ring_.size()) {
        std::copy(tmp_.end() - ring_.size(), tmp_.end(), ring_.begin());
    } else {
        std::move(ring_.begin() + p, ring_.end(), ring_.begin());
        std::copy(tmp_.begin(), tmp_.end(), ring_.end() - p);
    }
    total3200_ += static_cast<long long>(p);
    // The worker polls on its own tick; no need to wake it per audio block.
}

void DeepCwDecoder::startWorker() {
    if (running_.exchange(true)) return;        // already running
    worker_ = std::thread([this] { workerLoop(); });
}

void DeepCwDecoder::stopWorker() {
    if (!running_.exchange(false)) return;
    cv_.notify_all();
    if (worker_.joinable()) worker_.join();
}

void DeepCwDecoder::workerLoop() {
    std::vector<float> window(kWindow);
    std::vector<float> logits;
    long long lastTotal = -1;           // skip decoding when no new audio arrived
    // Recently committed chars, for lining up the next window (see newChars),
    // and every char the last gated-in decode saw (flushed when the gate
    // closes — see below).  Both belong to reset generation `histGen`.
    std::vector<TimedChar> committed;
    std::vector<TimedChar> lastDecode;
    unsigned histGen = 0;
    std::deque<int> wpmHist;            // last few per-tick speed estimates
    int medianWpm = 0;                  // their median; 0 = none since reset()

    // Append `fresh` to the transcript text and the committed history, and
    // raise committedT_ to the newest.  Caller holds mx_.
    auto commit = [&](const std::vector<TimedChar>& fresh, std::string& text) {
        const auto& toks = model_.tokens();
        for (const TimedChar& c : fresh) {
            committed.push_back(c);
            committedT_ = std::max(committedT_, c.t);
            text += toks[static_cast<size_t>(c.id)];
        }
    };

    while (running_.load()) {
        double audioEnd = 0.0;
        unsigned gen = 0;
        {
            std::unique_lock<std::mutex> lk(mx_);
            cv_.wait_for(lk, std::chrono::milliseconds(kTickMs),
                         [this] { return !running_.load(); });
            if (!running_.load()) break;
            // Idle unless we have >=1 s buffered AND new audio since last decode
            // (when Deep CW isn't the active engine, no audio is fed -> no work).
            if (total3200_ < kMinSamp || total3200_ == lastTotal) continue;
            lastTotal = total3200_;
            std::copy(ring_.begin(), ring_.end(), window.begin());
            audioEnd = static_cast<double>(total3200_) / kSr;
            gen      = gen_;
        }
        if (gen != histGen) {           // reset() since the last tick
            committed.clear();
            lastDecode.clear();
            wpmHist.clear();
            medianWpm = 0;
            histGen = gen;
        }

        const double winStart = audioEnd - kWindowS;
        forgetBefore(committed, winStart);

        // Lock the station once per window; the gate, the speed estimate and
        // the letter gaps all come from that one tone's envelope.
        CwToneTracker::ToneSearch search;
        const float pitch = toneHz_.load(std::memory_order_relaxed);
        if (pinTone_ && pitch > 0.0f) {
            search.centerHz    = pitch;
            search.halfSpanHz  = kToneSpanHz;
            search.wholeWindow = true;
        }
        const float tone = model_.lockTone(window.data(), kWindow, search);

        // Keying gate: only decode when the window actually contains keyed CW.
        // A steady carrier / birdie / the CW-AGC artifact tone clears any level
        // test but has a flat envelope, so the model would hallucinate on it.
        // No keying -> run no inference, just advance the commit boundary so
        // silence doesn't back up ("no signal energy -> no characters").
        //
        // The gate closes ~1.4 s after the last keyed element, which can be
        // before that element's char has settled (at slow speeds, or when the
        // speed was misread) and would lose the final char of a transmission.
        // So first commit what the last KEYED window already
        // decoded but hadn't settled: it passed the gate, so this is not the
        // dead-air hallucination the gate exists to stop.
        const CwToneTracker::Keying keying = model_.keying(window.data(), kWindow, tone);
        if (keying.ratio < keyingMin_) {
            std::string flush;
            {
                std::lock_guard<std::mutex> lk(mx_);
                if (gen != gen_) continue;
                commit(newChars(committed, lastDecode, audioEnd, committedT_), flush);
                committedT_ = std::max(committedT_, audioEnd - kGuardBase);
            }
            lastDecode.clear();
            // Emit ONE space at the start of a pause so text across the gap
            // doesn't run together.
            if (!idleGap_) flush += ' ';
            idleGap_ = true;
            if (!flush.empty() && onText) onText(flush);
            continue;
        }
        idleGap_ = false;   // keyed signal present again

        // Estimated RX speed (WPM) from the keying envelope; emit on change.
        // Median of the last 5 ticks (~2 s): one window caught in a deep fade
        // can misread, and it would jump the readout and the guard below.
        int wpm = static_cast<int>(keying.wpm + 0.5f);
        if (wpm > 0) {
            wpmHist.push_back(wpm);
            if (wpmHist.size() > 5) wpmHist.pop_front();
            std::vector<int> h(wpmHist.begin(), wpmHist.end());
            std::nth_element(h.begin(), h.begin() + h.size() / 2, h.end());
            wpm = medianWpm = h[h.size() / 2];
        }
        if (onWpm) {
            const int d = wpm > lastWpm_ ? wpm - lastWpm_ : lastWpm_ - wpm;
            if (wpm > 0 && d >= 2) { lastWpm_ = wpm; onWpm(wpm); }
        }

        // Speed-adaptive guard, for a char whose letter gap can't be told (key
        // held down, QRM or noise filling the gaps, another station's speed,
        // keying too weak to see): wider at slow speeds so the last element
        // settles.
        const double guardS = (wpm >= 20) ? kGuardBase
                            : (wpm > 0)   ? std::min(kGuardSlow, kGuardBase * 20.0 / wpm)
                            :               kGuardBase;
        // What the letter gap is measured against.  A window with too little
        // keying to judge keeps the last median; 0 (guard only) before the first.
        const double ditS = ditSeconds(medianWpm);

        int T = 0, C = 0;
        if (!model_.infer(window.data(), kWindow, logits, T, C)) continue;
        const CtcFrames fr = greedyCtcFrames(logits.data(), T, C,
                                             blankPen_.load(std::memory_order_relaxed));

        lastDecode = timedChars(fr, winStart, kWindowS,
                                static_cast<int>(model_.tokens().size()));

        // Commit this window's settled chars that aren't already committed.
        // committedT_ is NOT advanced to settleTo here: a char just short of
        // settleTo may show up a little earlier next window and must still
        // count as new.
        const double settleTo = settledByGap(lastDecode, keying.keyDown, winStart, audioEnd,
                                             ditS, audioEnd - guardS);
        std::string emit;
        {
            std::lock_guard<std::mutex> lk(mx_);
            if (gen != gen_) continue;          // reset() happened mid-decode
            commit(newChars(committed, lastDecode, settleTo, committedT_), emit);
        }
        if (!emit.empty() && onText) onText(emit);
    }
}

}  // namespace lyra::dsp

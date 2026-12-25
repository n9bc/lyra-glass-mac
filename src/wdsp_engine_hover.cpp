// Hover to listen (WDSP channel 3): the signal under the pointer, without moving the dial.
//
// A receive channel of its own takes the same IQ as the hovered receiver, shifted to the
// pointer.  It opens with the switch and waits there: with no IQ it does no work, and a
// start or stop opens nothing.  Its sound joins at the speakers only, so the recorders,
// decoders, TCI and the pictures keep the receiver as it is.

#include "wdsp_engine.h"

#include <algorithm>
#include <cmath>
#include <mutex>

namespace lyra {
namespace dsp {

namespace {

constexpr double kUnder  = 0.1;     // the receivers while it plays: -20 dB
constexpr double kFadeS  = 0.012;
constexpr int    kPrime  = 1024;    // audio frames in hand before it plays

} // namespace

void WdspEngine::setHoverTxGuards(std::function<bool()> mayStart, std::function<bool()> keyed)
{
    hoverMayStart_ = std::move(mayStart);
    hoverKeyed_    = std::move(keyed);
}

void WdspEngine::setHoverListenEnabled(bool on)
{
    if (hoverWanted_.exchange(on) == on) return;
    if (!on) stopHoverListen();
    std::lock_guard<std::mutex> life(hoverLifeMtx_);
    if (on) openHover_();
    else closeHover_();
}

void WdspEngine::hoverFollowRx1_(bool open)
{
    if (!open) stopHoverListen();
    std::lock_guard<std::mutex> life(hoverLifeMtx_);
    hoverRx1Open_ = open;                 // while it is false, the IQ rate may change
    if (open && hoverWanted_.load()) openHover_();
    else closeHover_();
}

void WdspEngine::openHover_()
{
    if (hoverOpened_ || !hoverRx1Open_ || !wdsp_ || !wdsp_->isLoaded()) return;
    const WdspApi &api = wdsp_->api();
    if (!api.OpenChannel || !api.CloseChannel || !api.fexchange0 || !api.SetRXAMode
        || !api.RXASetPassband || !api.SetRXAShiftFreq || !api.SetRXAShiftRun
        || !api.SetRXAPanelBinaural) {
        emitLog(QStringLiteral("[wdsp] hover to listen: required symbols not resolved"));
        return;
    }
    api.OpenChannel(hoverChannel_, cfg_.inSize, cfg_.dspSize,
                    cfg_.inRate, cfg_.dspRate, cfg_.outRate,
                    0, 1,                 // RX, running
                    cfg_.tDelayUp, cfg_.tSlewUp,
                    cfg_.tDelayDown, cfg_.tSlewDown,
                    cfg_.block);
    api.SetRXAPanelBinaural(hoverChannel_, 0);
    std::lock_guard<std::mutex> lk(hoverMtx_);
    hoverOut_.assign(static_cast<size_t>(2 * outSize_), 0.0);
    // No block of audio is longer than one of IQ, at any rate.  So only the first time
    // allocates, before anything has played; the audio thread may use them at a later one.
    hoverPcm_.reserve(static_cast<size_t>(cfg_.inSize));
    hoverDuck_.reserve(static_cast<size_t>(cfg_.inSize));
    hoverOpened_ = true;
}

void WdspEngine::closeHover_()
{
    if (!hoverOpened_) return;
    { std::lock_guard<std::mutex> lk(hoverMtx_); hoverOpened_ = false; }
    // No one feeds it now, so there is nothing to wait for: no SetChannelState first.
    wdsp_->api().CloseChannel(hoverChannel_);
}

void WdspEngine::configureHover_(bool sub)
{
    const WdspApi &api = wdsp_->api();
    applyModeFilterTo_(hoverChannel_, sub ? modeRx2_ : mode_, sub ? bwRx2_ : bw_);
    applyAgcMode_(hoverChannel_);
    applyAgcThresh_(hoverChannel_);
    if (api.SetRXAPanelGain1)
        api.SetRXAPanelGain1(hoverChannel_,
            std::pow(10.0, afGainDb_.load(std::memory_order_relaxed) / 20.0));
}

// Counted from the receiver's carrier, so CW lands on the operator's pitch as it would
// after a click there.  The whole filter has to be inside what the radio sends: past the
// edge, the other end of the band would play.
bool WdspEngine::aimHover_(double offsetHz)
{
    const bool sub = hoverSub_.load(std::memory_order_relaxed);
    const double hz = offsetHz + (sub ? 0.0 : rxShiftHz_.load(std::memory_order_relaxed));
    double lo, hi;
    computePassband(sub ? modeRx2_ : mode_, sub ? bwRx2_ : bw_, &lo, &hi);
    if (!(std::max({std::abs(hz), std::abs(hz + lo), std::abs(hz + hi)}) < cfg_.inRate / 2.0)) return false;
    const WdspApi &api = wdsp_->api();
    api.SetRXAShiftFreq(hoverChannel_, hz);
    api.SetRXAShiftRun(hoverChannel_, 1);
    return true;
}

bool WdspEngine::startHoverListen(bool sub, double offsetHz, unsigned run)
{
    stopHoverListen();
    {
        std::lock_guard<std::mutex> life(hoverLifeMtx_);
        if (!hoverOpened_ || bandReplay() || txMuted_.load(std::memory_order_acquire)
            || (sub ? mutedRx2_ : muted_).load(std::memory_order_relaxed)
            || (sub && !haveRx2_.load(std::memory_order_acquire))
            || (hoverMayStart_ && !hoverMayStart_()))
            return false;
        hoverSub_.store(sub, std::memory_order_relaxed);
        if (!aimHover_(offsetHz)) return false;
        configureHover_(sub);
        hoverRun_.store(run, std::memory_order_release);
        hoverPlaying_.store(true, std::memory_order_release);
    }
    sayHoverChanged_();
    return true;
}

void WdspEngine::moveHoverListen(double offsetHz)
{
    std::unique_lock<std::mutex> life(hoverLifeMtx_);
    if (!hoverOpened_ || !hoverListening() || aimHover_(offsetHz)) return;
    life.unlock();
    stopHoverListen();                    // off the edge of what the radio sends
}

void WdspEngine::stopHoverListen()
{
    if (hoverPlaying_.exchange(false, std::memory_order_acq_rel)) sayHoverChanged_();
}

void WdspEngine::endHoverListen(unsigned run)
{
    if (hoverRun_.load(std::memory_order_acquire) == run) stopHoverListen();
}

// Always later, on the main thread: a stop comes from any thread, and with locks held.
void WdspEngine::sayHoverChanged_()
{
    QMetaObject::invokeMethod(this, &WdspEngine::hoverListeningChanged, Qt::QueuedConnection);
}

void WdspEngine::feedHover_(const double *block, bool sub)
{
    if (!hoverPlaying_.load(std::memory_order_acquire)
        || hoverSub_.load(std::memory_order_relaxed) != sub)
        return;
    std::lock_guard<std::mutex> lk(hoverMtx_);
    if (!hoverOpened_) return;
    const unsigned run = hoverRun_.load(std::memory_order_acquire);
    if (run != hoverFedRun_) {
        // What comes out first is left from the last time: WDSP holds two blocks, and
        // its filters half of one more.  Counted as it comes out, at the audio rate.
        hoverFedRun_ = run;
        hoverStale_  = static_cast<int>(2.5 * cfg_.dspSize * cfg_.outRate / cfg_.dspRate);
    }
    wdsp_->api().fexchange0(hoverChannel_, const_cast<double *>(block), hoverOut_.data(), &fexErrHover_);
    if (hoverRun_.load(std::memory_order_acquire) != run) return;   // the next one began meanwhile
    if (hoverStale_ > 0) {
        hoverStale_ -= outSize_;
        return;
    }
    for (int i = 0; i < outSize_; ++i)    // both sides are the same: keep one, in place
        hoverOut_[static_cast<size_t>(i)] = hoverOut_[static_cast<size_t>(2 * i)];
    hoverRing_.push(hoverOut_.data(), static_cast<size_t>(outSize_));
}

bool WdspEngine::mixHover_(int nframes)
{
    const bool playing = hoverPlaying_.load(std::memory_order_acquire);
    if (!playing && hoverMix_ == 0.0) return false;

    const bool keyed = txMuted_.load(std::memory_order_relaxed) || (hoverKeyed_ && hoverKeyed_());
    if (keyed) stopHoverListen();
    if (const unsigned run = hoverRun_.load(std::memory_order_acquire); run != hoverMixRun_) {
        hoverMixRun_ = run;
        hoverPrimed_ = false;
        hoverRing_.clear();
    }
    if (!hoverPrimed_ && hoverRing_.available() >= static_cast<size_t>(std::max(kPrime, 2 * nframes))) {
        hoverPrimed_ = true;
        hoverHeardRun_.store(hoverMixRun_, std::memory_order_release);
        sayHoverChanged_();
    }

    hoverPcm_.assign(static_cast<size_t>(nframes), 0.0);      // an underrun is silence
    hoverDuck_.resize(static_cast<size_t>(nframes));
    if (hoverPrimed_) hoverRing_.pop(hoverPcm_.data(), static_cast<size_t>(nframes));
    const double step = (playing && !keyed && hoverPrimed_ ? 1.0 : -1.0) / (kFadeS * cfg_.outRate);
    for (int f = 0; f < nframes; ++f) {
        hoverMix_ = std::clamp(hoverMix_ + step, 0.0, 1.0);
        hoverPcm_[static_cast<size_t>(f)] *= keyed ? 0.0 : hoverMix_;
        hoverDuck_[static_cast<size_t>(f)] = 1.0 - (1.0 - kUnder) * hoverMix_;
    }
    return true;
}

} // namespace dsp
} // namespace lyra

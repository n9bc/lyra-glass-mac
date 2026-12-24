// Lyra — RxControls (see RxControls.h).

#include "engine/RxControls.h"

namespace lyra::engine {

RxControls::RxControls(std::unique_ptr<Port> port) : port_(std::move(port)) {}

void RxControls::applySampleRate(int hz)
{
    // A rate switch touches three places: Prefs (persist), the HL2 wire speed
    // bits (stream), and the WDSP channel + analyzer (engine).
    port_->prefsSetSampleRate(hz);
    port_->streamSetSampleRate(hz);
    port_->engineSetSampleRate(hz);
}

void RxControls::recallBandRx1(const QString &band, int defaultHz)
{
    // A band click releases the GEN slot before the dial moves.
    port_->genDeactivate();
    const int f = port_->hasBandMemory()
        ? port_->bandRecallFreq(band, static_cast<int>(port_->streamRx1FreqHz()), defaultHz, false)
        : defaultHz;
    port_->streamSetRx1FreqHz(static_cast<quint32>(f > 0 ? f : defaultHz));
}

void RxControls::recallBandSub(const QString &band, int defaultHz)
{
    const bool bm = port_->hasBandMemory();
    const int f = bm
        ? port_->bandRecallFreq(band, static_cast<int>(port_->streamRx2FreqHz()), defaultHz, true)
        : defaultHz;
    port_->streamSetRx2FreqHz(static_cast<quint32>(f > 0 ? f : defaultHz));
    port_->streamSetSubEnabled(true);
    if (bm)
        port_->bandApplyRx2Band(band);
}

void RxControls::bindZeroBeatMarkers()
{
    port_->engineSetZeroBeatEnabled(port_->prefsZeroBeatMarkers());
    if (zeroBeatBound_)
        return;
    zeroBeatBound_ = true;
    Port *p = port_.get();
    port_->watchZeroBeatMarkers([p]() {
        p->engineSetZeroBeatEnabled(p->prefsZeroBeatMarkers());
    });
}

void RxControls::applyCwDecoderConfig()
{
    port_->engineSetCwDecodeBandwidthHz(port_->prefsCwDecodeBandwidth());
    port_->engineSetCwDecodeSpeedWpm(port_->prefsCwDecodeSpeed());
    port_->engineSetCwDecodeTracking(port_->prefsCwDecodeTracking());
    port_->engineSetCwDecodeMatchedFilter(port_->prefsCwDecodeMatchedFilter());
    port_->engineSetCwDecodeSquelch(port_->prefsCwDecodeSquelchOn(),
                                    port_->prefsCwDecodeSquelchValue());
    port_->engineSetCwBlankPenalty(port_->prefsCwBlankPenalty());   // Deep CW blank penalty
    // Restore the persisted engine (Deep CW); if its model can't load, the
    // engine stays on Classic.
    if (port_->prefsCwDecodeEngine() == 1)
        port_->engineSetCwDecodeEngine(1);
}

} // namespace lyra::engine

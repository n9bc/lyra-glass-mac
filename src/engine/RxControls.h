// Lyra — RxControls: receive-side logic that lived only in QML panels.
//
// Swift-only Phase 1 step 1a.3d.  Four behaviours the Qt console's QML
// panels carried on their own, re-hosted in C++ so the native console can
// call them once the QML is gone (no Swift control calls them yet):
// - applySampleRate: the rate switch (ModeFilterPanel.qml applyRate);
// - recallBandRx1 / recallBandSub: a band chip's recall (BandPanel.qml
//   tuneRx1 / tuneSub), including the GEN slot release before an RX1 recall;
// - bindZeroBeatMarkers: the zero-beat estimator follows the zero-beat
//   markers preference (TuningPanel.qml, the zbStrip block);
// - applyCwDecoderConfig: the CW decoder's start-up pushes from Prefs
//   (CwDecoderPanel.qml Component.onCompleted).
//
// The logic talks to the engine only through Port, so a unit test can record
// the calls (scratch/test_rx_controls.cpp).  EngineRxPort
// (RxControlsPort.cpp) is the real one over HL2Stream, WdspEngine, Prefs,
// GenSlots and BandMemory.  Owned by EngineHost.  No Qt Widgets.  Main
// thread only.

#pragma once

#include <QString>

#include <functional>
#include <memory>

namespace lyra::engine {

class RxControls {
public:
    // Every engine call RxControls makes, one per method.
    class Port {
    public:
        virtual ~Port() = default;
        // Prefs
        virtual void prefsSetSampleRate(int hz) = 0;
        virtual bool prefsZeroBeatMarkers() const = 0;
        // Calls fn each time the zero-beat markers preference changes.
        virtual void watchZeroBeatMarkers(std::function<void()> fn) = 0;
        virtual int prefsCwDecodeBandwidth() const = 0;
        virtual int prefsCwDecodeSpeed() const = 0;
        virtual bool prefsCwDecodeTracking() const = 0;
        virtual bool prefsCwDecodeMatchedFilter() const = 0;
        virtual bool prefsCwDecodeSquelchOn() const = 0;
        virtual double prefsCwDecodeSquelchValue() const = 0;
        virtual double prefsCwBlankPenalty() const = 0;
        virtual int prefsCwDecodeEngine() const = 0;
        // Stream
        virtual void streamSetSampleRate(int hz) = 0;
        virtual quint32 streamRx1FreqHz() const = 0;
        virtual quint32 streamRx2FreqHz() const = 0;
        virtual void streamSetRx1FreqHz(quint32 hz) = 0;
        virtual void streamSetRx2FreqHz(quint32 hz) = 0;
        virtual void streamSetSubEnabled(bool on) = 0;
        // WDSP engine
        virtual void engineSetSampleRate(int hz) = 0;
        virtual void engineSetZeroBeatEnabled(bool on) = 0;
        virtual void engineSetCwDecodeBandwidthHz(int hz) = 0;
        virtual void engineSetCwDecodeSpeedWpm(int wpm) = 0;
        virtual void engineSetCwDecodeTracking(bool on) = 0;
        virtual void engineSetCwDecodeMatchedFilter(bool on) = 0;
        virtual void engineSetCwDecodeSquelch(bool on, double value) = 0;
        virtual void engineSetCwBlankPenalty(double p) = 0;
        virtual void engineSetCwDecodeEngine(int engine) = 0;
        // GEN slots
        virtual void genDeactivate() = 0;
        // Band memory.  hasBandMemory() is false until the host owns it
        // (1a.3b); a recall then goes to the band's default frequency.
        virtual bool hasBandMemory() const = 0;
        virtual int bandRecallFreq(const QString &band, int currentHz,
                                   int defaultHz, bool rx2) = 0;
        virtual void bandApplyRx2Band(const QString &band) = 0;
    };

    explicit RxControls(std::unique_ptr<Port> port);

    // Prefs (persist), then the stream's wire speed, then the WDSP channel
    // and analyzer, in that order.
    void applySampleRate(int hz);

    // A band chip for RX1: releases the GEN slot, then recalls the band's
    // last frequency (defaultHz if none) and tunes RX1 there.
    void recallBandRx1(const QString &band, int defaultHz);
    // A band chip for SUB: recalls the SUB stack, tunes RX2, turns SUB on and
    // restores the band's SUB settings.  Leaves the GEN slot alone, as the
    // QML did.
    void recallBandSub(const QString &band, int defaultHz);

    // Pushes the zero-beat markers preference to the estimator now and on
    // every later change.  Calling it again does not add a second watch.
    void bindZeroBeatMarkers();

    // The CW decoder's start-up pushes from Prefs, in the QML's order:
    // bandwidth, speed, tracking, matched filter, squelch, blank penalty,
    // then the saved decoder engine (only 1, Deep CW; 0 is Classic and stays).
    void applyCwDecoderConfig();

private:
    std::unique_ptr<Port> port_;
    bool zeroBeatBound_ = false;
};

} // namespace lyra::engine

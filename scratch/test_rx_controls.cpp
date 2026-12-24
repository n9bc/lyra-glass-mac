// Offline test for RxControls (src/engine/RxControls.h): each function makes
// the same engine calls, in the same order, as the QML it re-hosts.  A fake
// Port records every call.
//   build: cmake --build build --target test_rx_controls
//   run:   build/test_rx_controls   (or ctest -R '^rx_controls$')
#include "engine/RxControls.h"

#include <QString>
#include <QStringList>

#include <cstdio>
#include <memory>

using lyra::engine::RxControls;

static int g_failures = 0;

static void check(const char *name, const QStringList &got, const QStringList &want)
{
    const bool ok = got == want;
    std::printf("  %-36s %s\n", name, ok ? "PASS" : "FAIL");
    if (ok) return;
    ++g_failures;
    std::printf("    got:  %s\n    want: %s\n", qUtf8Printable(got.join(QStringLiteral(" | "))),
                qUtf8Printable(want.join(QStringLiteral(" | "))));
}

namespace {

struct State {
    QStringList calls;
    bool zeroBeatMarkers = true;
    std::function<void()> zeroBeatWatch;
    int zeroBeatWatches = 0;
    bool hasBandMemory = true;
    int recallResult = 7040000;
    int cwEngine = 1;
    quint32 rx1 = 7030000, rx2 = 14070000;
};

class FakePort : public RxControls::Port {
public:
    explicit FakePort(State *s) : s_(s) {}
    void log(const QString &c) { s_->calls << c; }
    static QString b(bool v) { return v ? QStringLiteral("1") : QStringLiteral("0"); }

    void prefsSetSampleRate(int hz) override { log(QStringLiteral("prefs.sampleRate=%1").arg(hz)); }
    bool prefsZeroBeatMarkers() const override { return s_->zeroBeatMarkers; }
    void watchZeroBeatMarkers(std::function<void()> fn) override
    {
        ++s_->zeroBeatWatches;
        s_->zeroBeatWatch = std::move(fn);
    }
    int prefsCwDecodeBandwidth() const override { return 250; }
    int prefsCwDecodeSpeed() const override { return 22; }
    bool prefsCwDecodeTracking() const override { return true; }
    bool prefsCwDecodeMatchedFilter() const override { return false; }
    bool prefsCwDecodeSquelchOn() const override { return true; }
    double prefsCwDecodeSquelchValue() const override { return 0.5; }
    double prefsCwBlankPenalty() const override { return 1.25; }
    int prefsCwDecodeEngine() const override { return s_->cwEngine; }

    void streamSetSampleRate(int hz) override { log(QStringLiteral("stream.sampleRate=%1").arg(hz)); }
    quint32 streamRx1FreqHz() const override { return s_->rx1; }
    quint32 streamRx2FreqHz() const override { return s_->rx2; }
    void streamSetRx1FreqHz(quint32 hz) override { log(QStringLiteral("stream.rx1=%1").arg(hz)); }
    void streamSetRx2FreqHz(quint32 hz) override { log(QStringLiteral("stream.rx2=%1").arg(hz)); }
    void streamSetSubEnabled(bool on) override { log(QStringLiteral("stream.sub=") + b(on)); }

    void engineSetSampleRate(int hz) override { log(QStringLiteral("engine.sampleRate=%1").arg(hz)); }
    void engineSetZeroBeatEnabled(bool on) override { log(QStringLiteral("engine.zeroBeat=") + b(on)); }
    void engineSetCwDecodeBandwidthHz(int hz) override { log(QStringLiteral("engine.cwBw=%1").arg(hz)); }
    void engineSetCwDecodeSpeedWpm(int wpm) override { log(QStringLiteral("engine.cwWpm=%1").arg(wpm)); }
    void engineSetCwDecodeTracking(bool on) override { log(QStringLiteral("engine.cwTracking=") + b(on)); }
    void engineSetCwDecodeMatchedFilter(bool on) override { log(QStringLiteral("engine.cwMatched=") + b(on)); }
    void engineSetCwDecodeSquelch(bool on, double v) override
    {
        log(QStringLiteral("engine.cwSquelch=%1,%2").arg(b(on)).arg(v));
    }
    void engineSetCwBlankPenalty(double p) override { log(QStringLiteral("engine.cwBlank=%1").arg(p)); }
    void engineSetCwDecodeEngine(int e) override { log(QStringLiteral("engine.cwEngine=%1").arg(e)); }

    void genDeactivate() override { log(QStringLiteral("gen.deactivate")); }
    bool hasBandMemory() const override { return s_->hasBandMemory; }
    int bandRecallFreq(const QString &band, int cur, int def, bool rx2) override
    {
        log(QStringLiteral("band.recall=%1,%2,%3,%4").arg(band).arg(cur).arg(def).arg(b(rx2)));
        return s_->recallResult;
    }
    void bandApplyRx2Band(const QString &band) override { log(QStringLiteral("band.applyRx2=") + band); }

private:
    State *s_;
};

RxControls make(State &s) { return RxControls(std::make_unique<FakePort>(&s)); }

} // namespace

int main()
{
    std::printf("rx_controls\n");

    // ModeFilterPanel.qml applyRate: Prefs, then Stream, then WdspEngine.
    {
        State s;
        auto rc = make(s);
        rc.applySampleRate(384000);
        check("applySampleRate order", s.calls,
              {"prefs.sampleRate=384000", "stream.sampleRate=384000", "engine.sampleRate=384000"});
    }

    // BandPanel.qml tuneRx1: Gen.deactivate, recallFreq(rx1, rx2=false), setRx1FreqHz.
    {
        State s;
        auto rc = make(s);
        rc.recallBandRx1(QStringLiteral("40m"), 7074000);
        check("recallBandRx1 releases GEN first", s.calls,
              {"gen.deactivate", "band.recall=40m,7030000,7074000,0", "stream.rx1=7040000"});
    }
    // f > 0 ? f : defaultHz
    {
        State s;
        s.recallResult = 0;
        auto rc = make(s);
        rc.recallBandRx1(QStringLiteral("40m"), 7074000);
        check("recallBandRx1 empty slot -> default", s.calls,
              {"gen.deactivate", "band.recall=40m,7030000,7074000,0", "stream.rx1=7074000"});
    }
    // No band memory yet (until 1a.3b): the default, still after the GEN release.
    {
        State s;
        s.hasBandMemory = false;
        auto rc = make(s);
        rc.recallBandRx1(QStringLiteral("20m"), 14074000);
        check("recallBandRx1 without band memory", s.calls, {"gen.deactivate", "stream.rx1=14074000"});
    }

    // BandPanel.qml tuneSub: recallFreq(rx2=true), setRx2FreqHz, setSubEnabled(true),
    // applyRx2Band; no Gen.deactivate.
    {
        State s;
        auto rc = make(s);
        rc.recallBandSub(QStringLiteral("20m"), 14074000);
        check("recallBandSub order, GEN untouched", s.calls,
              {"band.recall=20m,14070000,14074000,1", "stream.rx2=7040000", "stream.sub=1",
               "band.applyRx2=20m"});
    }

    // TuningPanel.qml zbStrip: setZeroBeatEnabled(Prefs.zeroBeatMarkers) on load and on change.
    {
        State s;
        auto rc = make(s);
        rc.bindZeroBeatMarkers();
        s.zeroBeatMarkers = false;
        if (s.zeroBeatWatch) s.zeroBeatWatch();
        rc.bindZeroBeatMarkers();   // a second bind pushes, but adds no second watch
        check("bindZeroBeatMarkers follows Prefs", s.calls,
              {"engine.zeroBeat=1", "engine.zeroBeat=0", "engine.zeroBeat=0"});
        check("bindZeroBeatMarkers watches once", {QString::number(s.zeroBeatWatches)}, {"1"});
    }

    // CwDecoderPanel.qml Component.onCompleted: the seven pushes in order;
    // the engine only for 1 (Deep CW).
    {
        State s;
        auto rc = make(s);
        rc.applyCwDecoderConfig();
        check("applyCwDecoderConfig order", s.calls,
              {"engine.cwBw=250", "engine.cwWpm=22", "engine.cwTracking=1", "engine.cwMatched=0",
               "engine.cwSquelch=1,0.5", "engine.cwBlank=1.25", "engine.cwEngine=1"});
    }
    {
        State s;
        s.cwEngine = 0;
        auto rc = make(s);
        rc.applyCwDecoderConfig();
        check("applyCwDecoderConfig Classic", s.calls,
              {"engine.cwBw=250", "engine.cwWpm=22", "engine.cwTracking=1", "engine.cwMatched=0",
               "engine.cwSquelch=1,0.5", "engine.cwBlank=1.25"});
    }
    {
        State s;
        s.cwEngine = 5;
        auto rc = make(s);
        rc.applyCwDecoderConfig();
        check("applyCwDecoderConfig engine out of range", QStringList(s.calls.mid(6)), {});
    }

    std::printf(g_failures ? "rx_controls: %d FAILED\n" : "rx_controls: all passed\n", g_failures);
    return g_failures ? 1 : 0;
}

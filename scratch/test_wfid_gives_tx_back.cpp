// Offline test for what a Waterfall ID leaves behind (src/WaterfallIdController,
// the real one, on stand-ins for the radio): TX hears whoever had it before the
// burst, the operator's mic or a browser voice session, with that one's rack and
// leveler.  No radio.
//   run: ctest -R '^wfid_gives_tx_back$'
#include "WaterfallIdController.h"

#include "audio/MacMicInput.h"
#include "audio/TxAudioRoute.h"
#include "hl2_stream.h"
#include "prefs.h"
#include "tci/TciTxBridge.h"
#include "wdsp_engine.h"

#include <QCoreApplication>

#include <cstdio>

static int g_pushes = 0;   // client audio that reached the bridge
static int g_failures = 0, g_seam = -1, g_bypass = -1;
static int g_clears = 0;   // the bridge's queue, the ID's burst included, thrown away
static char g_heard = '-';

static void check(const char *name, bool ok)
{
    std::printf("  %-66s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

namespace lyra::audio {
MacMicInput::MacMicInput() {}
MacMicInput &MacMicInput::instance() { static MacMicInput m; return m; }
bool MacMicInput::start() { return true; }
void MacMicInput::stop() {}
void MacMicInput::drainInto(int, double *) { g_heard = 'm'; }
}
namespace lyra::tci {
TciTxBridge &TciTxBridge::instance() { alignas(TciTxBridge) static char b[sizeof(TciTxBridge)]; return *reinterpret_cast<TciTxBridge *>(b); }
void TciTxBridge::clear() { ++g_clears; }
void TciTxBridge::pushMono(const std::vector<float> &) { ++g_pushes; }
void TciTxBridge::inboundCb(int, double *) { g_heard = 'b'; }
}
namespace lyra::wire {
void SetTXTCIAudio(int, int active) { g_seam = active; }
void SetTxRackBypass(int bypass) { g_bypass = bypass; }
}
namespace lyra::ui { bool amateurBandContains(const QString &, const QString &, double) { return true; } }

// 'r' the radio's own jack, 'm' the Mac mic, 'b' the bridge (a browser or TCI app).
static char heard()
{
    double b[2] = {};
    if (g_seam != 1) return 'r';
    lyra::audio::txInboundCb(1, b);
    return g_heard;
}

namespace {
struct Shack {
    lyra::ui::Prefs prefs;
    lyra::ipc::HL2Stream stream;
    lyra::dsp::WdspEngine engine;
    WaterfallIdController id{&prefs, &stream, &engine};

    explicit Shack(const char *mic = "mic1")
    {
        prefs.mic = QString::fromLatin1(mic);
        lyra::audio::holdTxForVoice(false, prefs.mic, engine.uiMode);
    }
    // As TciServer::applyVoiceLive / restoreVoiceLive.
    void startVoice()
    {
        lyra::audio::holdTxForVoice(true, prefs.mic, engine.uiMode);
        stream.pushLevelerRun(false);
    }
    void endVoice()
    {
        lyra::audio::holdTxForVoice(false, prefs.mic, engine.uiMode);
        stream.pushLevelerRun(true);
    }
    void burst() { prefs.arm(); }
    void unkey() { stream.requestMox(false); prefs.disarm(); }
};
}  // namespace

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);

    {
        Shack s("micpc");
        s.burst();
        check("the burst is on the air, flat", s.stream.mox && s.stream.bursts == 1 && heard() == 'b' && g_bypass == 1 && !s.stream.levelerRuns());
        s.unkey();
        check("the operator's mic, rack and leveler are back", heard() == 'm' && g_bypass == 0 && s.stream.levelerRuns() && s.stream.txMode == 1);
    }
    {
        Shack s;
        s.startVoice();
        s.burst();
        check("a voice session does not stop the ID", s.stream.mox && s.stream.bursts == 1);
        s.unkey();
        check("TX hears the browser again after the ID", heard() == 'b');
        check("the shack rack stays aside for the browser", g_bypass == 1);
        check("the leveler stays parked for the browser", !s.stream.levelerRuns() && s.stream.leveler);
        s.endVoice();
        check("the desk is back when the browser leaves", heard() == 'r' && g_bypass == 0 && s.stream.levelerRuns());
    }
    {
        Shack s;
        s.burst();
        s.startVoice();
        s.unkey();
        check("a browser that joins mid-ID has TX after it", heard() == 'b' && g_bypass == 1 && !s.stream.levelerRuns());
        s.burst();
        const int clears = g_clears;
        s.endVoice();
        check("the ID keeps TX when the browser leaves mid-ID", heard() == 'b' && g_bypass == 1 && g_clears == clears);
        s.unkey();
        check("a browser that leaves mid-ID hands the desk back", heard() == 'r' && g_bypass == 0 && s.stream.levelerRuns());
    }
    {
        Shack s;
        s.burst();
        s.engine.uiMode = QStringLiteral("FM");
        s.unkey();
        check("the rack stays aside when the ID ends in FM", g_bypass == 1);
    }

    {
        Shack s;
        s.burst();
        const int clears = g_clears;
        bool ours = true;
        for (const char *mic : {"micpc", "tci", "mic1"}) {
            s.prefs.mic = QString::fromLatin1(mic);
            lyra::audio::applyTxMicSource(s.prefs.mic);
            ours = ours && heard() == 'b';
        }
        lyra::audio::holdTxForTci(true, s.prefs.mic);
        lyra::audio::holdTxForTci(false, s.prefs.mic);
        lyra::audio::applyTxRackBypass(QStringLiteral("USB"));
        check("no mic change or TCI app takes TX from the ID", ours && heard() == 'b' && g_bypass == 1);
        check("nor cuts the ID short", g_clears == clears);
        lyra::audio::pushClientTxAudio({0.5f});
        check("a client's audio stays out of the ID", g_pushes == 0);
        s.unkey();
        lyra::audio::pushClientTxAudio({0.5f});
        check("and is taken again afterwards", g_pushes == 1);
        check("the mic chosen meanwhile has TX afterwards", heard() == 'r' && g_bypass == 0);
    }
    {
        Shack s("tci");
        s.burst();
        const int clears = g_clears;
        s.unkey();
        check("nothing of a cut-short ID is left for a TCI app", g_clears > clears && heard() == 'b');
    }
    {
        Shack s;
        s.burst();
        check("an ID writes nothing to the leveler setting", s.stream.leveler && s.stream.levelerSaves == 0 && !s.stream.levelerRuns());
        s.stream.setLevelerOn(false);
        s.unkey();
        check("a leveler switched off during an ID stays off", !s.stream.leveler && !s.stream.levelerRuns() && s.stream.levelerSaves == 1);
        s.burst();
        s.stream.setLevelerOn(true);
        check("one switched on during an ID waits for its end", !s.stream.levelerRuns());
        s.unkey();
        check("and then runs", s.stream.levelerRuns() && s.stream.levelerSaves == 2);
        s.startVoice();
        s.stream.setLevelerOn(false);
        s.stream.setLevelerOn(true);
        check("one switched during a browser session stays parked", !s.stream.levelerRuns());
        s.endVoice();
        check("and runs when the session ends", s.stream.levelerRuns());
    }

    std::printf("%s (%d failures)\n", g_failures ? "FAILED" : "OK", g_failures);
    return g_failures != 0;
}

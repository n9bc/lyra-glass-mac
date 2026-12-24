// Offline test for where TX audio comes from (src/audio/TxAudioRoute): a
// digital-modes app is heard only while it is keyed, and the operator's mic
// comes back afterwards.  The mic, the TCI bridge and the TX pump are stubs.
//   run: ctest -R '^tx_audio_route$'
#include "audio/MacMicInput.h"
#include "audio/TxAudioRoute.h"
#include "tci/TciTxBridge.h"

#include <QString>

#include <cstdio>

static int g_pushes = 0;   // client audio that reached the bridge
static int g_failures = 0;
static int g_starts = 0, g_stops = 0, g_seam = -1, g_bypass = -1;
static char g_heard = '-';

static void check(const char *name, bool ok)
{
    std::printf("  %-62s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

namespace lyra::audio {
MacMicInput::MacMicInput() {}
MacMicInput &MacMicInput::instance() { static MacMicInput m; return m; }
bool MacMicInput::start() { ++g_starts; return true; }
void MacMicInput::stop() { ++g_stops; }
void MacMicInput::drainInto(int, double *) { g_heard = 'm'; }
}
namespace lyra::tci {
TciTxBridge &TciTxBridge::instance() { alignas(TciTxBridge) static char b[sizeof(TciTxBridge)]; return *reinterpret_cast<TciTxBridge *>(b); }
void TciTxBridge::clear() {}
void TciTxBridge::pushMono(const std::vector<float> &) { ++g_pushes; }
void TciTxBridge::inboundCb(int, double *) { g_heard = 't'; }
}
namespace lyra::wire {
void SetTXTCIAudio(int, int active) { g_seam = active; }
void SetTxRackBypass(int bypass) { g_bypass = bypass; }
}

static char heard()
{
    double b[2] = {};
    if (g_seam != 1) return 'r';   // the radio's own jack
    lyra::audio::txInboundCb(1, b);
    return g_heard;
}

int main()
{
    using namespace lyra::audio;
    const QString mac = QStringLiteral("micpc"), jack = QStringLiteral("mic1"), tci = QStringLiteral("tci");

    applyTxMicSource(mac);
    check("the Mac mic feeds TX", heard() == 'm' && txFromMacMic());

    const int stops = g_stops;
    holdTxForTci(true, mac);
    check("a keyed app is heard instead of the Mac mic", heard() == 't' && !txFromMacMic());
    check("the Mac mic stays open meanwhile", g_stops == stops);
    applyTxMicSource(mac);
    check("nothing puts the mic back mid-transmission", heard() == 't' && txHeldForTci());
    holdTxForTci(false, mac);
    check("the Mac mic is back once unkeyed", heard() == 'm' && txFromMacMic());

    applyTxMicSource(jack);
    holdTxForTci(true, jack);
    check("a keyed app is heard instead of the radio's jack", heard() == 't');
    holdTxForTci(false, jack);
    check("the radio's jack is back once unkeyed", heard() == 'r');

    applyTxMicSource(tci);
    holdTxForTci(true, tci);
    holdTxForTci(false, tci);
    check("an operator who chose TCI keeps it", heard() == 't');

    const QString usb = QStringLiteral("USB");
    applyTxMicSource(mac);
    holdTxForVoice(true, mac, usb);
    check("a browser voice session has TX, with the rack aside", heard() == 't' && !txFromMacMic() && g_bypass == 1);
    applyTxMicSource(jack);
    applyTxMicSource(mac);
    check("another mic source does not take TX from the browser", heard() == 't');
    holdTxForTci(true, mac);
    holdTxForTci(false, mac);
    check("nor does a TCI app that lets go", heard() == 't');
    applyTxRackBypass(QStringLiteral("LSB"));
    check("a mode change keeps the rack aside for the browser", g_bypass == 1);
    holdTxForVoice(false, mac, usb);
    check("the Mac mic and the rack are back when it ends", heard() == 'm' && txFromMacMic() && g_bypass == 0);

    bool aside = true, used = true;
    for (const char *m : {"DIGU", "DIGL", "DRM", "FM", "digu"}) aside = aside && txModeBypassesRack(QLatin1String(m));
    for (const char *m : {"USB", "LSB", "DSB", "AM", "SAM", "CWU", "CWL"}) used = used && !txModeBypassesRack(QLatin1String(m));
    check("digital modes and FM bypass the rack, voice and CW do not", aside && used);

    std::printf("%s (%d failures)\n", g_failures ? "FAILED" : "OK", g_failures);
    return g_failures != 0;
}

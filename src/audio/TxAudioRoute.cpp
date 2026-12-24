// Lyra — where the transmitter's audio comes from.  See TxAudioRoute.h.

#include "audio/TxAudioRoute.h"

#include "audio/MacMicInput.h"
#include "tci/TciTxBridge.h"
#include "wire/CMaster.h"

#include <atomic>

namespace lyra::audio {

namespace {
std::atomic<bool> g_fromMacMic{false};
bool g_tciHold = false;     // main thread only
bool g_voiceHold = false;   // main thread only
bool g_idHold = false;      // main thread only

void routeTxToBridge() {
    g_fromMacMic.store(false, std::memory_order_relaxed);
    lyra::wire::SetTXTCIAudio(0, 1);
}
}

void applyTxMicSource(const QString &micSource) {
    const bool tci = g_tciHold || micSource == QLatin1String("tci");
    const bool bridge = tci || g_voiceHold || g_idHold;
    const bool mac = micSource == QLatin1String("micpc");
    auto &mic = MacMicInput::instance();
    // The Mac mic stays open under a TCI hold: reopening it on every FT8
    // cycle would stall the main thread.
    if (mac) mic.start();
    g_fromMacMic.store(mac && !bridge, std::memory_order_relaxed);
    lyra::wire::SetTXTCIAudio(0, (bridge || mac) ? 1 : 0);
    if (!mac) mic.stop();
    if (!tci && !g_idHold) lyra::tci::TciTxBridge::instance().clear();
}

void holdTxForTci(bool on, const QString &micSource) {
    if (on == g_tciHold) return;
    g_tciHold = on;
    applyTxMicSource(micSource);
}

bool txHeldForTci() { return g_tciHold; }

void holdTxForVoice(bool on, const QString &micSource, const QString &uiMode) {
    g_voiceHold = on;
    if (on) routeTxToBridge();
    else applyTxMicSource(micSource);
    applyTxRackBypass(uiMode);
}

void holdTxForId(bool on, const QString &micSource, const QString &uiMode) {
    g_idHold = on;
    if (on) {
        routeTxToBridge();
    } else {
        lyra::tci::TciTxBridge::instance().clear();
        applyTxMicSource(micSource);
    }
    applyTxRackBypass(uiMode);
}

void pushClientTxAudio(const std::vector<float> &mono) {
    if (!g_idHold) lyra::tci::TciTxBridge::instance().pushMono(mono);
}

bool txModeBypassesRack(const QString &uiMode) {
    const QString m = uiMode.toUpper();
    return m == QLatin1String("DIGU") || m == QLatin1String("DIGL")
        || m == QLatin1String("DRM") || m == QLatin1String("FM");
}

void applyTxRackBypass(const QString &uiMode) {
    lyra::wire::SetTxRackBypass(
        g_voiceHold || g_idHold || txModeBypassesRack(uiMode) ? 1 : 0);
}

bool txFromMacMic() {
    return g_fromMacMic.load(std::memory_order_relaxed);
}

void txInboundCb(int nsamples, double *buff) {
    if (g_fromMacMic.load(std::memory_order_relaxed))
        MacMicInput::instance().drainInto(nsamples, buff);
    else
        lyra::tci::TciTxBridge::inboundCb(nsamples, buff);
}

} // namespace lyra::audio

#pragma once
// Lyra — where the transmitter's audio comes from.
//
// The cm_main TX pump reads one seam (InboundTCITxAudio, gated by
// use_tci_audio).  Behind it sit two producers: the TciTxBridge (TCI client
// audio, the Waterfall ID burst, the browser voice page) and the Mac
// microphone (mic source "micpc").  With the seam off, the radio's codec
// mic (EP6) is used.  Every caller that changes the route goes through here,
// so a temporary override (Waterfall ID, browser voice) restores the Mac
// mic as well as TCI and the codec mic.  The native TX rack steps aside by
// the same two facts, the mode and who holds TX, so its bypass is set here
// too.  Main thread only, except txInboundCb, which the TX pump calls.

#include <QString>

#include <vector>

namespace lyra::audio {

// The operator's mic source ("mic1" | "tci" | "micpc"): opens or closes the
// Mac mic, routes the seam, and drops a stale TCI backlog when leaving TCI.
// While a TCI app, a browser voice session or a Waterfall ID holds TX, the seam
// stays theirs.
void applyTxMicSource(const QString &micSource);

// A Waterfall ID is on the air: TX hears its burst alone, with the rack aside,
// whoever else lets go or whichever mic is chosen meanwhile.  Let go only once
// the radio has unkeyed: that drops what is left of the burst and gives TX to
// whoever should have it then.
void holdTxForId(bool on, const QString &micSource, const QString &uiMode);

// Audio from a TCI app or the browser, for the TciTxBridge.  Dropped during a
// Waterfall ID, whose burst is in the same queue.
void pushClientTxAudio(const std::vector<float> &mono);

// A digital-modes app is keyed over TCI: TX hears that app whatever the mic
// source, which stays as the operator set it.  applyTxMicSource() keeps the
// hold, so nothing else can put the mic back mid-transmission.  Let go only
// once the radio has unkeyed, or the mic would go out on the tail.
void holdTxForTci(bool on, const QString &micSource);
bool txHeldForTci();

// A browser voice session has TX: its audio, with the rack aside, keyed or not.
// Ending the hold puts the operator's mic source and the mode's rack back.
void holdTxForVoice(bool on, const QString &micSource, const QString &uiMode);

// Modes that never use the native mic rack: the digital data modes (FT8 and
// the like must not be voice-shaped) and FM (a compressor or reverb ahead of
// the modulator's pre-emphasis over-drives it).
bool txModeBypassesRack(const QString &uiMode);

// The rack for `uiMode`: aside when the mode, a browser voice session or a
// Waterfall ID says so.
void applyTxRackBypass(const QString &uiMode);

// True while the Mac mic feeds the seam (VOX listens to it then).
bool txFromMacMic();

// Registered with SendpInboundTCITxAudio.  TX pump thread.
void txInboundCb(int nsamples, double *buff);

} // namespace lyra::audio

// Lyra — engine host wiring: MOX edges, TX mic source, tune drive, the
// TxControl on the WDSP TXA channel and hardware PTT.  Moved from main.cpp
// unchanged (ticket 07); see engine/EngineHostWiring.h.

#include "engine/EngineHostWiring.h"
#include "engine/CalVoice.h"

#include "hl2_stream.h"
#include "prefs.h"
#include "wdsp_engine.h"
#include "audio/MacMicInput.h"
#include "audio/TxAudioRoute.h"
#include "wire/CMaster.h"
#include "wire/cmsetup.h"
#include "wire/Ep6RecvThread.h"
#include "wire/P2TxCmaster.h"
#include "wire/wdspcalls.h"

#include <QObject>

#include <algorithm>
#include <cmath>
#include <memory>

namespace lyra::engine::wiring {

void streamToEngine(lyra::ipc::HL2Stream *stream, lyra::dsp::WdspEngine *wdspEngine)
{
        // Task #26 — auto-mute RX1 audio while the wire MOX bit is live so
        // the operator doesn't self-deafen off their own TX coupling.
        // moxActiveChanged fires on the TR-settled edges only (post-mox_delay
        // + rf_delay on keydown; post-ptt_out_delay on keyup), so the mute
        // tracks the actual on-air window, not the operator's click.  The
        // WdspEngine side honours an operator-toggleable autoMuteOnTx
        // setting (default ON; persisted), so this signal can be ignored
        // by the gain calc when ESSB self-monitoring or similar is wanted.
        // AutoConnection: signal emitted from the Qt main thread (via the
        // FSM QTimers in HL2Stream), slot also lives on the main thread.
        QObject::connect(stream, &lyra::ipc::HL2Stream::moxActiveChanged,
                         wdspEngine, &lyra::dsp::WdspEngine::setTxMuted);
        QObject::connect(stream, &lyra::ipc::HL2Stream::subEnabledChanged,
                         wdspEngine, [stream, wdspEngine]() {
                             wdspEngine->setSubEnabled(stream->subEnabled());
                         });
        QObject::connect(stream, &lyra::ipc::HL2Stream::dualAdcChanged,
                         wdspEngine, [stream, wdspEngine]() {
                             wdspEngine->setRx2SpectrumWanted(stream->dualAdc());
                         });
        wdspEngine->setRx2SpectrumWanted(stream->dualAdc());

        // Task #44 Phase 2 — analyzer source swap on the MOX edge.
        // Same moxActiveChanged signal as setTxMuted (above); connection
        // ORDER matters: setTxMuted MUST run before setTxOwnsAnalyzer on
        // the keydown edge so audio mutes BEFORE the analyzer flips
        // sources (operator hears silence, not a brief blip).  Qt
        // guarantees connection-order DirectConnection slot dispatch
        // for same-thread emitter+receiver — leave THIS connect AFTER
        // the setTxMuted connect above.  Reordering them is a §15.26
        // PART B integrity hazard (amendment A.7 in the reconciled
        // doc).  If a future maintainer needs to reorder for any
        // reason, route both through a single combined slot instead.
        QObject::connect(stream, &lyra::ipc::HL2Stream::moxActiveChanged,
                         wdspEngine, &lyra::dsp::WdspEngine::setTxOwnsAnalyzer);
        // #105 — the analyzer source swap stays on wire MOX ONLY, NOT the CW
        // keyed state.  Gateware QSK CW generates the carrier from the cwx bits
        // and NEVER feeds the WDSP TX analyzer, so swapping to the TX-owned
        // analyzer during CW shows an EMPTY panadapter/waterfall.  Leaving the
        // panadapter RX-owned during CW keeps the actual keyed carrier visible
        // (the RX path receives it) — what the operator wants to see on the air.
        // (Red-on-air + the meter still follow CW via txDisplayActive / the
        // meter's keyed OR; only the spectrum SOURCE stays RX.)


        // P4.b TUN display-honesty — feed the panadapter the TX-analyzer
        // NCO−dial offset so its TX-state crop renders the TUN carrier at its
        // true RF (the dial, on the SSB marker) instead of NCO-relative.  The
        // TX analyzer's DC sits at the TX NCO (dial ∓ cw_pitch during TUN)
        // while the panadapter axis is centred on the RX DDS (= dial); this
        // closes that gap.  0 in RX and voice TX.  Same-thread AutoConnection.
        QObject::connect(stream, &lyra::ipc::HL2Stream::txAnalyzerOffsetChanged,
                         wdspEngine, &lyra::dsp::WdspEngine::setTxAnalyzerOffsetHz);

        // #174 CTUNE — when CTUNE locks the DDC centre, the freq path emits the
        // RX demod shift (dial − centre); drive the WDSP RXA receiver oscillator
        // with it.  0 when CTUNE is off (non-CTUNE tuning path unaffected).
        QObject::connect(stream, &lyra::ipc::HL2Stream::rxShiftHzChanged,
                         wdspEngine, &lyra::dsp::WdspEngine::setRxShiftHz);

        // Hover to listen never plays on transmit.  It ends on the press, before the wire
        // keys, and on CW, which leaves MOX alone; the audio thread looks for itself too.
        QObject::connect(stream, &lyra::ipc::HL2Stream::moxIntentPulse,
                         wdspEngine, &lyra::dsp::WdspEngine::stopHoverListen);
        QObject::connect(stream, &lyra::ipc::HL2Stream::txDisplayActiveChanged,
                         wdspEngine, [wdspEngine](bool on) { if (on) wdspEngine->stopHoverListen(); });
        QObject::connect(stream, &lyra::ipc::HL2Stream::runningChanged,
                         wdspEngine, &lyra::dsp::WdspEngine::stopHoverListen);
        wdspEngine->setHoverTxGuards([stream] { return !stream->keyedOrAbout(); },
                                     [stream] { return stream->keyedNow(); });

        // #105 CW-2 — one CW pitch.  WdspEngine::cwPitchHz (the RX pitch / marker,
        // edited from the Tuning panel + the CW tab) is the single source; feed it
        // to the stream so the keyed CW carrier offset lands on the marker and the
        // HW sidetone runs at the CW pitch.  Seeded once, then tracks live.
        QObject::connect(wdspEngine, &lyra::dsp::WdspEngine::cwPitchChanged,
                         stream, [stream, wdspEngine] {
                             stream->setCwPitchHz(wdspEngine->cwPitchHz());
                         });
        stream->setCwPitchHz(wdspEngine->cwPitchHz());   // seed from persisted RX pitch

        // #91 VOX anti-VOX — feed the stream's VOX gate the live "what the
        // operator hears" RX-audio RMS from the engine.  Pulled on the Qt
        // main thread inside HL2Stream::onVoxPoll (50 ms), so it never runs
        // after the stream closes → dangle-proof (wdspEngine is an app child,
        // outlives the stream's poll timer).  VOX itself is default-OFF.
        stream->setVoxRxRmsProvider(
            [wdspEngine]() { return wdspEngine->voxRxAudioRmsLin(); });
}

void moxToPrefs(lyra::ipc::HL2Stream *stream, lyra::ui::Prefs *prefs)
{
        // Task #44 Phase 1 — wire MOX edges into Prefs so dbMin/dbMax
        // swap to the TX persistence pair on the air, and back to the RX
        // pair on un-key.  QML's `dbMin: Prefs.dbMin` binding picks up
        // the swap via the dbMin/MaxChanged signals Prefs emits in
        // setMoxActive — no panadapter wiring needed.
        QObject::connect(stream, &lyra::ipc::HL2Stream::moxActiveChanged,
                         prefs,  &lyra::ui::Prefs::setMoxActive);
        // #105 — dB-range swap stays on wire MOX ONLY (NOT CW), for the same
        // reason as the analyzer swap above: during CW the panadapter stays
        // RX-owned showing the received keyed carrier, so it must keep the RX
        // dB range to render that signal correctly.  Red-on-air + meter still
        // follow CW; only the spectrum source + scale stay RX.
        prefs->setMoxActive(stream->moxActive());   // seed initial state
}

void txMicSource(lyra::ipc::HL2Stream *stream, lyra::ui::Prefs *prefs)
{
        // TX mic-source gate: exactly one of {codec mic, TCI, Mac mic}
        // drives TX.
        //   "tci"   → use_tci_audio (TciTxBridge) — TCI CAT + TCI TX audio
        //             (MSHV / JTDX / WSJT-X TCI); a client `trx:0,true,tci`
        //             still flips here.
        //   "micpc" → the Mac microphone (MacMicInput, a PortAudio input
        //             on a USB mic or any Mac input), through the same
        //             use_tci_audio seam (audio/TxAudioRoute).
        //   anything else → the radio's codec mic.
        // VOX hears whichever mic feeds TX.  Main thread only.
        stream->setVoxMicRmsProvider([]() -> double {
            if (lyra::audio::txFromMacMic())
                return lyra::audio::MacMicInput::instance().rmsLin();
            return lyra::wire::ep6_mic_rms_lin();
        });
        auto applyTxAudioSource = [prefs]() {
            lyra::audio::applyTxMicSource(prefs->micSource());
        };
        QObject::connect(prefs, &lyra::ui::Prefs::micSourceChanged,
                         prefs, applyTxAudioSource);
        applyTxAudioSource();   // seed initial state
}

    // Task #74 / #77 / #78 / #95 — TUN drive-mode orchestrator.  On a
    // TUN-arm edge, if the active tuneDriveMode wants a drive other than
    // the operator's live slider (TuneDriveTune → tuneDrivePct;
    // TuneDriveFixed → fixedTuneDrivePct), stash the current wire drive
    // and push that % (0..100 → 0..255 wire DAC); on TUN-off restore the
    // stashed value.  In TuneDriveSlider mode this is a no-op — TUN keys
    // at the operator's TX Drive % (byte-identical to pre-#74).
    //
    // #77 fix: use std::optional<int> on the heap (shared_ptr-wrapped
    // for lifetime) so we track whether a real TUN-arm edge has
    // stashed a value in this session.  HL2Stream emits a defensive
    // `tuneEnabledChanged(false)` at every stream START and STOP
    // (hl2_stream.cpp, the auto-clear at lines ~586/685) — without
    // the optional guard those spurious off-edges would call
    // `setTxDriveLevel(*savedDrive)` with the default-constructed
    // 0, blanking the operator's TX Drive on every stream restart.
    // Only an actual arm→release pair restores; spurious offs no-op.
    //
    // #78 / #95 fix: connections on Prefs::tuneDrivePctChanged and
    // ::fixedTuneDrivePctChanged route live control movement to the
    // stream during an active tune (when stream->tuneEnabled() and the
    // active mode wants a non-slider drive).  Critically do NOT touch
    // `savedDrive` — the stashed pre-tune value must stay frozen so the
    // tune-release restore is correct.
    //
    // Lambdas run on the emitter thread (DirectConnection by default;
    // HL2Stream + prefs both live on the main thread) so a TUN arm's
    // drive push completes BEFORE the QML's subsequent
    // Stream.requestMox(true) — first TX frame post-MOX-rise
    // carries the tune-drive level.
void tuneDrive(lyra::ipc::HL2Stream *stream, lyra::ui::Prefs *prefs)
{
        // The tune-drive % the active mode wants, or -1 = "no swap"
        // (TuneDriveSlider — TUN keys at the operator's live TX Drive).
        auto tunePctFor = [prefs]() -> int {
            switch (prefs->tuneDriveMode()) {
                case lyra::ui::Prefs::TuneDriveTune:
                    return prefs->tuneDrivePct();
                case lyra::ui::Prefs::TuneDriveFixed:
                    return prefs->fixedTuneDrivePct();
                default:
                    return -1;   // TuneDriveSlider
            }
        };
        QObject::connect(stream, &lyra::ipc::HL2Stream::tuneEnabledChanged,
                         prefs, [stream, tunePctFor](bool on) {
            if (!on) {
                stream->setTuneDriveOverride(-1);
                return;
            }
            const int pct = tunePctFor();
            if (pct < 0) {
                stream->setTuneDriveOverride(-1);
                return;
            }
            stream->setTuneDriveOverride(std::clamp(int(std::lround(
                pct * 255.0 / 100.0)), 0, 255));
        });

        // Live-follow the Tune slider or the fixed value while TUN is
        // armed. The Drive slider is left where the operator set it.
        auto liveFollow = [stream, tunePctFor]() {
            if (!stream->tuneEnabled()) return;
            const int pct = tunePctFor();
            if (pct < 0) return;
            stream->setTuneDriveOverride(std::clamp(int(std::lround(
                pct * 255.0 / 100.0)), 0, 255));
        };
        QObject::connect(prefs, &lyra::ui::Prefs::tuneDrivePctChanged,
                         prefs, liveFollow);
        QObject::connect(prefs, &lyra::ui::Prefs::fixedTuneDrivePctChanged,
                         prefs, liveFollow);
}

// P4.b §4 — the TxControl surface on the wire-live WDSP TXA channel
// chid(1,0); the full history is at the call site in startRadioLayer().
void txControl(lyra::ipc::HL2Stream *stream)
{
        const int txch = lyra::wire::chid(1, 0);   // stream 1, subrx 0 = TXA channel (=1)

        // §15.23-class TX sideband fix (2026-06-13, operator
        // 9100 bench: USB transmitted LSB).  WDSP derives the SSB
        // sideband PURELY from the SIGN of the bandpass edges:
        // TXASetupBPFilters (TXA.c:840) does
        // CalcBandpassFilter(bp0, f_low, f_high) using f_low/f_high
        // AS-IS for every SSB mode — SetTXAMode does NOT re-sign.
        // So a mode change MUST re-push the sign-coded bandpass.
        // Faithful restore of the old TxChannel::pushBandpassLocked
        // (origin/main tx_channel.cpp:82-114): sign per the SSB
        // convention (USB = +low/+high positive baseband; LSB =
        // -high/-low negative baseband — the TX mirror of RX
        // §14.2), SetTXABandpassFreqs FIRST then SetTXAMode.  My
        // earlier wire-seam port wired setMode=SetTXAMode-only +
        // setBandpass=raw, dropping both — that was the bug.
        // Shared state so setMode + setBandpass re-push coherently.
        struct TxFilter { int mode = 1; double low = 200.0; double high = 3100.0; };
        auto txf = std::make_shared<TxFilter>();
        // FM band-limiting (two distinct stages — do not conflate):
        //
        //  1) bp0 (this primary bandpass) runs on the AUDIO, ahead of
        //     the FM modulator.  For clean NBFM it must brick-wall the
        //     audio to the comms voice band (~300-3000 Hz) so nothing
        //     above the high-cut ever reaches the modulator — that is
        //     what prevents over-deviation / splatter at the source.
        //     So bp0's edges are the AUDIO band (±high-cut), NOT a
        //     function of deviation, and NOT the operator's SSB/ESSB TX
        //     width (up to 10 kHz, which would splatter on FM).
        //  2) The modulator's OWN internal output bandpass clamps the
        //     occupied RF channel to ±(deviation + high-cut) — Carson's
        //     rule.  That is maintained by the WDSP FM stage itself
        //     (tracks deviation); we pin its high-cut explicitly via
        //     SetTXAFMAFFreqs below so it isn't left at a create default.
        //
        // (Earlier this branch set bp0 to ±(deviation+high), i.e. ~8 kHz
        //  of audio, and relied on the modulator's RF bandpass to trim
        //  the over-deviated result after the fact — dirtier than simply
        //  band-limiting the audio first.)
        constexpr double kFmAfLowcutHz  = 300.0;
        constexpr double kFmAfHighcutHz = 3000.0;
        auto pushTxFilter = [txch, txf, stream]() {
            // Per-mode sign-coded bandpass (TX mirror of RX §14.2):
            //   USB-side (USB/CWU/DIGU)         → +low..+high   (positive baseband)
            //   LSB-side (LSB/CWL/DIGL)         → -high..-low   (negative baseband)
            //   double-sideband (DSB/FM/AM/SAM) → -high/2..+high/2 (symmetric)
            // The symmetric edges are what make AM/DSB/FM occupy BOTH
            // sidebands — the SSB-only sign-coding was why keying AM put a
            // one-sided USB signal on the air.  txf->high carries the set
            // TX BW (Prefs.txBandwidth, e.g. 6000 for "6k").  For SSB that
            // value IS the one-sided edge (low..high ≈ the BW wide).  For a
            // double-sideband mode the occupied width is the FULL ±edge span,
            // so the symmetric edge must be high/2 to make the occupied BW
            // equal the set TX BW — mirroring the RX convention exactly
            // (WdspEngine::computePassband: half = bw/2, ±half).  Using ±high
            // doubled the occupied bandwidth (operator bench: AM at 6k filled
            // ±6k = 12k instead of ±3k = 6k).
            double lo, hi;
            switch (txf->mode) {
                case 0: case 3: case 9:               // LSB / CWL / DIGL
                    lo = -txf->high; hi = -txf->low;  break;
                case 5: {                             // FM
                    // Brick-wall the AUDIO to the comms voice band
                    // before the modulator: symmetric ±high-cut (a real
                    // ~3 kHz low-pass on the real-valued mic audio).
                    // The occupied-RF (Carson) clamp is the modulator's
                    // own internal bandpass, pinned via SetTXAFMAFFreqs
                    // below — it is NOT bp0's job.
                    lo = -kFmAfHighcutHz;    hi =  kFmAfHighcutHz;    break;
                }
                case 2: case 6: case 10: {            // DSB / AM / SAM
                    const double half = txf->high / 2.0;
                    lo = -half;      hi =  half;      break;
                }
                default:                              // USB / CWU / DIGU
                    lo =  txf->low;  hi =  txf->high; break;
            }
            lyra::wire::SetTXABandpassFreqs(txch, lo, hi);  // sign-coded edges FIRST
            lyra::wire::SetTXAMode(txch, txf->mode);        // then mode (re-runs TXASetupBPFilters)
            if (txf->mode == 5 && lyra::wire::SetTXAFMAFFreqs)
                // Pin the FM modulator's audio high-cut so its internal
                // occupied-RF bandpass is ±(deviation + 3000) from a
                // known edge, not a create-time default.  Deviation
                // changes re-track it (HL2Stream::setFmDeviation drives
                // SetTXAFMDeviation + re-runs this).
                lyra::wire::SetTXAFMAFFreqs(txch, kFmAfLowcutHz, kFmAfHighcutHz);
            if (txf->mode == 5 && lyra::wire::SetTXAFMEmphPosition)
                // Pre-emphasis: FM force-runs the emphasis block, so
                // the chain POSITION is the on/off.  1 = the native
                // 6 dB/oct (300–3000 Hz) comms curve runs (Comm);
                // off-position 2 = both call sites pass through =
                // a true bypass (Off — flat for digital/data).
                lyra::wire::SetTXAFMEmphPosition(
                    txch, stream->fmEmphasisMode() == 1 ? 1 : 2);
            // #107 — CTCSS run/freq is now operator-driven + FM-gated:
            // HL2Stream::setTxMode → applyCtcssRun forwards the effective
            // run (ctcssEnabled && FM) on every mode edge, so basic FM is
            // silent unless the operator enables the sub-tone.  (Was a
            // hardcoded SetTXACTCSSRun(txch,0) force here.)
        };

        stream->registerTxControl(lyra::ipc::HL2Stream::TxControl{
            .start = [txch]() {
                // P2 already keeps this channel running so the DUC
                // stream stays primed. A second start on the first
                // key is a no-op, and the matching key-up stop
                // starves that stream and latches a fault.
                if (lyra::wire::p2TxCmasterProducerActive())
                    return;
                lyra::wire::SetChannelState(txch, 1, 0);   // arm — non-blocking cos² up-ramp
            },
            .stop = [txch]() {
                if (lyra::wire::p2TxCmasterProducerActive())
                    return;
                lyra::wire::SetChannelState(txch, 0, 1);   // stop — BLOCKING down-ramp flush
            },
            .setInjectTxIq = [](bool) {
                // Wire-live: the cm pump feeds OutBound(1) every
                // cycle and the EP2 writer's `!XmitBit ⇒
                // memset(outIQbufp)` gate decides zero-vs-pass —
                // there is no separate inject branch (that was the
                // retired legacy EP2 packer).  Channel arm/stop +
                // XmitBit do the gating; this is now vestigial,
                // but the FSM still calls it so keep it a no-op.
            },
            .setMode = [txf, pushTxFilter](int wdspMode) {
                // §15.23 fix: re-push the sign-coded bandpass for the
                // new mode, not just SetTXAMode (which alone can't flip
                // the sideband — see pushTxFilter).  Full WDSP TXA mode
                // passthrough (was clamped to LSB/USB) so AM/DSB/FM/SAM
                // modulate double-sideband.
                txf->mode = wdspMode;
                pushTxFilter();
            },
            .setMicGainDb = [txch](double db) {
                lyra::wire::SetTXAPanelGain1(txch, std::pow(10.0, db / 20.0));  // dB → linear
            },
            .setAlcMaxGainLinear = [txch](double lin) {
                lyra::wire::SetTXAALCMaxGain(txch, lin);    // un-trap the ALC ceiling
            },
            .setAlcDecayMs = [txch](int ms) {
                lyra::wire::SetTXAALCDecay(txch, ms);
            },
            .setLevelerOn = [txch](bool on, double top) {
                lyra::wire::SetTXALevelerSt(txch, on ? 1 : 0);
                lyra::wire::SetTXALevelerTop(txch, top);
            },
            .setLevelerDecayMs = [txch](int ms) {
                lyra::wire::SetTXALevelerDecay(txch, ms);
            },
            .setAmCarrierLevel = [txch](double c) {   // #93/#106 AM/SAM carrier (0..1)
                if (lyra::wire::SetTXAAMCarrierLevel)
                    lyra::wire::SetTXAAMCarrierLevel(txch, c);
            },
            .setBandpass = [txf, pushTxFilter](double lo, double hi) {
                // Operator passes POSITIVE magnitudes; pushTxFilter
                // signs them per the current mode (§15.23).
                txf->low  = lo;
                txf->high = hi;
                pushTxFilter();
            },
            .setTune = [txch, txf](bool on) {
                // P4.b TUN — WDSP TXA output-side tone generator
                // (postgen/gen1), the Thetis TUN mechanism
                // (console.cs:30787-30801): single tone (mode 0)
                // at ±cw_pitch, mag MAX_TONE_MAG.  Sign per mode
                // (USB +cw_pitch, LSB -cw_pitch).  This pairs with
                // the ∓cw_pitch TX-DDS offset (HL2Stream::
                // txDdsHzForTune) — they CANCEL so the on-air
                // carrier is zero-beat at the dial (a co-channel
                // SSB listener hears nothing).  MUST use the same
                // kTuneCwPitchHz as the DDS offset.  The MOX
                // keydown (TUN button) arms the TXA channel that
                // processes this tone.
                if (on) {
                    constexpr double kMaxToneMag = 0.99999;   // Thetis MAX_TONE_MAG
                    const double freq = static_cast<double>(
                        lyra::ipc::HL2Stream::postGenTuneToneHz(txf->mode));
                    lyra::wire::SetTXAPostGenMode(txch, 0);            // 0 = single tone
                    lyra::wire::SetTXAPostGenToneFreq(txch, freq);
                    lyra::wire::SetTXAPostGenToneMag(txch, kMaxToneMag);
                    lyra::wire::SetTXAPostGenRun(txch, 1);
                    qInfo("[tx] TUN postgen: run=1 mode=0(single) freq=%.0f mag=%.5f "
                          "(txf->mode=%d USB=1; pairs with the TX-DDS offset → dial)",
                          freq, kMaxToneMag, txf->mode);
                } else {
                    lyra::wire::SetTXAPostGenRun(txch, 0);
                    qInfo("[tx] TUN postgen: run=0 (stopped)");
                }
            },
            .setCwCarrier = [txch, txf](int state) {
                // Same single tone as TUN. In CW the frequency is
                // 0 Hz because the TX NCO is already the carrier.
                // state 0 keeps the generator up at zero magnitude
                // so a live microphone does not pass between
                // elements. state -1 returns the chain to the mic.
                if (!lyra::wire::SetTXAPostGenRun) return;
                if (state < 0) {
                    lyra::wire::SetTXAPostGenRun(txch, 0);
                    if (lyra::wire::SetTXAPostGenToneMag)
                        lyra::wire::SetTXAPostGenToneMag(txch, 0.99999);
                    return;
                }
                if (state > 0) {
                    constexpr double kMaxToneMag = 0.99999;
                    const double freq = static_cast<double>(
                        lyra::ipc::HL2Stream::postGenTuneToneHz(txf->mode));
                    if (lyra::wire::SetTXAPostGenMode)
                        lyra::wire::SetTXAPostGenMode(txch, 0);
                    if (lyra::wire::SetTXAPostGenToneFreq)
                        lyra::wire::SetTXAPostGenToneFreq(txch, freq);
                    if (lyra::wire::SetTXAPostGenToneMag)
                        lyra::wire::SetTXAPostGenToneMag(txch, kMaxToneMag);
                    lyra::wire::SetTXAPostGenRun(txch, 1);
                    return;
                }
                if (lyra::wire::SetTXAPostGenToneMag)
                    lyra::wire::SetTXAPostGenToneMag(txch, 0.0);
                lyra::wire::SetTXAPostGenRun(txch, 1);
            },
            .setTwoTone = [txch, txf](bool on) {
                if (on) {
                    // The two-tone must follow the selected sideband
                    // exactly as the TUN tone (line ~1700) and the
                    // bandpass (per-mode switch ~1588) do: USB-side
                    // modes (USB/CWU/DIGU) place both tones on the
                    // positive (upper) baseband, LSB-side modes
                    // (LSB/CWL/DIGL) on the negative (lower).  Without
                    // this sign the postgen two-tone sat on the upper
                    // side in EVERY mode and never flipped with USB/LSB
                    // (operator bench 2026-09-06).
                    const double s =
                        lyra::ipc::HL2Stream::postGenUsbSideSign(txf->mode);
                    const double f1 = s * static_cast<double>(
                        lyra::ipc::HL2Stream::kTwoToneFreq1Hz);
                    const double f2 = s * static_cast<double>(
                        lyra::ipc::HL2Stream::kTwoToneFreq2Hz);
                    lyra::wire::SetTXAPostGenMode(txch, 1);
                    lyra::wire::SetTXAPostGenTTFreq(txch, f1, f2);
                    lyra::wire::SetTXAPostGenTTMag(txch, 0.49999, 0.49999);
                    lyra::wire::SetTXAPostGenRun(txch, 1);
                    qInfo("[tx] two-tone postgen: mode=%d f1=%.0f f2=%.0f "
                          "(USB-side +, LSB-side -)", txf->mode, f1, f2);
                } else {
                    lyra::wire::SetTXAPostGenRun(txch, 0);
                }
            },
            // Male-voice shaped noise, injected on the mic buffer.
            // Magnitude is already linear (−12..+3 dB).  The
            // pre-generator stays off so it cannot replace the
            // shaped samples with flat noise.
            .setCalNoise = [txch](bool on, double mag) {
                lyra::engine::calvoice::setCalNoise(on, mag);
                if (lyra::wire::SetTXAPreGenRun)
                    lyra::wire::SetTXAPreGenRun(txch, 0);
                if (on && lyra::wire::SetTXAPostGenRun)
                    lyra::wire::SetTXAPostGenRun(txch, 0);
                qInfo("[tx] cal-noise voice: %s mag=%.4f",
                      on ? "on" : "off", mag);
            },
            .setPhrotRun = [txch](bool on) {   // #109 phase rotator
                if (lyra::wire::SetTXAPHROTRun)
                    lyra::wire::SetTXAPHROTRun(txch, on ? 1 : 0);
            },
            .setFmEmphasis = [txch](int mode) {   // FM pre-emphasis: 0=Off, 1=Comm
                if (lyra::wire::SetTXAFMEmphPosition)
                    // 1 = run the native 6 dB/oct comms curve; 2 = bypass
                    lyra::wire::SetTXAFMEmphPosition(txch, mode == 1 ? 1 : 2);
            },
            .setFmDeviation = [txch, pushTxFilter](double hz) {   // #107 FM deviation
                if (lyra::wire::SetTXAFMDeviation)
                    lyra::wire::SetTXAFMDeviation(txch, hz);
                // Re-clamp the FM output bandpass to the new Carson
                // width.  No-op for non-FM modes (pushTxFilter reads
                // the live mode and only mode 5 uses the deviation).
                pushTxFilter();
            },
            .setCtcssFreq = [txch](double hz) {     // #107 CTCSS tone
                if (lyra::wire::SetTXACTCSSFreq)
                    lyra::wire::SetTXACTCSSFreq(txch, hz);
            },
            .setCtcssRun = [txch](bool on) {        // #107 CTCSS run (FM-gated)
                if (lyra::wire::SetTXACTCSSRun)
                    lyra::wire::SetTXACTCSSRun(txch, on ? 1 : 0);
            },
        });
        // registerTxControl() pushes the persisted mic gain / ALC
        // max-gain / ALC decay / leveler ONCE here, so the freshly
        // armed channel is off the create-time ALC trap.
        qInfo("[tx] P4.b §4: TxControl re-homed to WDSP TXA "
              "chid(1,0)=%d (arm/stop + mode/mic/ALC/leveler/"
              "bandpass via the wdspcalls seam)", txch);
}

void hwPtt(lyra::ui::Prefs *prefs, lyra::ipc::HL2Stream *stream)
{
        // Task #36 — Hardware PTT input forwarder.  Mirror the
        // operator-facing Prefs.hwPttEnabled into HL2Stream's
        // gating atomic so the EP6 RX worker sees the live
        // intent without any stream restart.  Initial push:
        // honour the persisted opt-in (default false per §10
        // Q#1 phantom-TX safety).
        QObject::connect(prefs, &lyra::ui::Prefs::hwPttEnabledChanged,
                         stream, [stream, prefs]() {
            stream->setHwPttEnabled(prefs->hwPttEnabled());
        });
        stream->setHwPttEnabled(prefs->hwPttEnabled());
}

} // namespace lyra::engine::wiring

// Lyra — EngineHost::startRadioLayer(): the radio layer, moved from main.cpp's
// zero-delay start (ticket 07, qt-free-engine) with its contents in order:
// the WDSP load and call table, FFTW wisdom, RX1/RX2 priming and openRx1,
// create_xmtr, create_rnet, PortAudio, the EP6 mic source, the TxControl on
// the WDSP TXA channel and the mode / filter / drive wiring that needs it,
// then the session restore.  The TxControl and that wiring are in the
// engine/EngineHostWiring*.cpp files, called here in the same order.
// start() schedules it for the first event-loop
// turn; it records the xmtr and mic-source quit order steps, and raises
// radioLayerAttempted() at the end, also when the load fails.

#include "engine/EngineHost.h"
#include "engine/EngineHostWiring.h"
#include "engine/CalVoice.h"

#include "hl2_stream.h"
#include "mic_source.h"
#include "prefs.h"
#include "statusbus.h"
#include "wdsp_engine.h"
#include "wdsp_native.h"
#include "WaterfallIdController.h"
#include "audio/PortAudioSession.h"
#include "profile/CompanionLauncher.h"
#include "wire/CMaster.h"
#include "wire/ILV.h"
#include "wire/P2TxCmaster.h"
#include "wire/wdspcalls.h"

#include <QCoreApplication>
#include <QSettings>
#include <QTimer>

#include <cmath>
#include <memory>

// P0.d — consumer-side declarations for the PORT-exported ChannelMaster
// functions called here (definitions: wire/CMaster.cpp, cmaster.c:112-271).
// The reference exports them with no header declaration.
namespace lyra::wire {
void create_xmtr();
void destroy_xmtr();
void create_rnet();   // P3 — once-per-process, AFTER create_xmtr
}  // namespace lyra::wire

namespace lyra::engine {

void EngineHost::startRadioLayer()
{
    // stop() cancels a radio layer that has not started yet (the operator
    // quit before the first event-loop turn).
    if (lifecycle_.stopping())
        return;

    // Local names as main.cpp's deferred start had them, so the moved code
    // reads unchanged.
    auto *wdsp       = wdsp_;
    auto *wdspEngine = engine_;
    auto *stream     = stream_;
    auto *prefs      = prefs_;
    auto *host       = this;

    if (wdsp->load()) {
        // P0.a (2026-06-09) — resolve the ChannelMaster-port WDSP
        // call table from the now-loaded wdsp.dll.  MUST run after
        // load() and BEFORE any ported ChannelMaster code calls
        // OpenChannel/fexchange0/xresample/pscc/etc through the
        // table.  Includes the full PureSignal entry-point family
        // (operator-committed feature; all exports verified present
        // in the bundled DLL via dumpbin 2026-06-09).
        {
            const int missing = lyra::wire::resolve_wdsp_calls();
            if (missing == 0) {
                qInfo("[wdspcalls] ChannelMaster + PureSignal call "
                      "table fully resolved from wdsp.dll");
            } else {
                qWarning("[wdspcalls] %d UNRESOLVED entry points — "
                         "ported ChannelMaster paths touching them "
                         "would crash; see preceding log lines",
                         missing);
            }
        }

        // Step 3c-i: ensure FFTW wisdom is loaded BEFORE the first
        // OpenChannel anywhere.  Without it, WDSP's PATIENT
        // planning runs in-process on first channel-open and
        // freezes the UI for several minutes.  ensureWisdom()
        // either imports a cached file (fast) or spawns a
        // subprocess to build one (slow but the work is in the
        // child process, so the parent doesn't run FFTW_PATIENT
        // in-process).
        wdsp->ensureWisdom();

        // The one-time wisdom build (if any) is done -- reveal the
        // main window we deferred so the user never saw a ready-
        // looking Lyra behind the 'please wait' modal.  No-op when
        // wisdom already existed (window shown at construction).

        // Step 3c-ii: with the DLL loaded + wisdom in place, open
        // RX1 as a live WDSP channel.  Channel-lifecycle proof
        // only — no IQ flows through it yet (Step 3d wires the RX
        // worker -> fexchange0).  The engine's destructor closes
        // the channel at app exit.
        // RX2 demod/filter must be primed before openRx2() (setSubEnabled
        // → openRx2 uses the engine's current modeRx2 / bandwidthRx2).
        wdspEngine->setModeRx2(prefs->modeRx2());
        wdspEngine->setBandwidthRx2(prefs->rx2Bandwidth());
        // RX1 mode too: the QML Binding that once pushed Prefs.mode never
        // loads in the hybrid console build, and the engine would open in
        // its default USB while the console shows the saved mode.
        // While the channel is closed setMode() pushes nothing to WDSP
        // (openRx1() applies the mode).  setMode() still emits
        // modeChanged.  The QML Binding (classic build) then no-ops on
        // the unchanged value.
        wdspEngine->setMode(prefs->mode());
        wdspEngine->openRx1();
        if (stream->subEnabled())
            wdspEngine->setSubEnabled(true);

        // P0.d (2026-06-12) — create_xmtr(), the verbatim
        // reference body (cmaster.c:112-253).
        //
        // Reference: create_cmaster() calls create_xmtr() inline
        // (cmaster.c:288, AFTER create_rcvr).  Lyra's DEFERRED-
        // CALLSITE accommodation (see wire/CMaster.cpp preamble)
        // invokes it HERE — after resolve_wdsp_calls() so the
        // verbatim body's OpenChannel / XCreateAnalyzer calls
        // resolve through the wire/wdspcalls.h seam, and after
        // wdspEngine->openRx1() (= the reference's create_rcvr
        // equivalent in the approved hybrid) so RX init precedes
        // TX init exactly as the reference orders it.
        //
        // The verbatim body per xmtr: malloc0's xmtr[i].out[0..2]
        // (cmaster.c:126-127), OpenChannel(chid(inid(1,0),0)=1,
        // 64, 4096, 48000, 96000, 48000, type=1, state=0,
        // 0.000, 0.010, 0.000, 0.010, block=1) (cmaster.c:
        // 177-190 — state=0 == OPEN-but-NOT-STARTED, the
        // reference's create-time posture; keydown keys it
        // later), XCreateAnalyzer(inid(1,0)=1, ...) (cmaster.c:
        // 192-198 — TX analyzer disp 1; WdspEngine's panadapter
        // analyzer is disp 0, no collision), create_ilv(0, 1,
        // ch_outsize=64, 2, 3, pcm->OutboundTx) (cmaster.c:
        // 226-232).  The dexp/anti-vox/txgain/eer/sidetone lines
        // stay DEFERRED with their subsystems (reference text
        // carried in place in wire/CMaster.cpp).
        //
        // pcm->OutboundTx is still null here — P3 wires
        // SendpOutboundTx -> SetILVOutputPointer AFTER this call,
        // per the reference's netInterface registration ordering
        // (the verbatim setters carry NO null guards).  Until P3
        // + an Inbound() producer land, the TX stream stays
        // wire-quiescent: nothing releases stream 1's
        // Sem_BuffReady, so xcmaster(1) never fires.
        lyra::wire::create_xmtr();
        // Quit order step xmtr: after destroy_cmaster has trapped every
        // cm thread, so no xcmaster() is in flight on pcm->xmtr.  Only
        // started here, so a failed load never tears down through
        // unresolved seam pointers.
        lifecycle_.started("xmtr", [wdspEngine]() {
            wdspEngine->setTxaChannelOpen(false);   // #159 — txa[1] gone
            lyra::wire::destroy_xmtr();
        });
        // #159 — txa[1] now exists; let the DSP engine apply the
        // TX filter type (TXASetMP would AV before this point).
        wdspEngine->setTxaChannelOpen(true);
        qInfo("[tx] P0.d direct port: create_xmtr() — WDSP TXA "
              "channel chid(1,0)=1 opened (64, 4096, 48000, "
              "96000, 48000, type=1, state=0), TX analyzer "
              "disp 1 created, xmtr[0].out[0..2] allocated, "
              "pcm->xmtr[0].pilv=%p (run=0 bypass, obid=1, "
              "insize=64, ninputs=2, what=3)",
              static_cast<void*>(lyra::wire::pcm->xmtr[0].pilv));

        // P3 (2026-06-12) — create_rnet() ONCE per process, HERE,
        // matching the reference's init order (create_cmaster ->
        // create_xmtr -> create_rnet -> StartAudio).  The ordering
        // is LOAD-BEARING: create_rnet's tail registration
        // SendpOutboundTx(OutBound) derefs pcm->xmtr[0].pilv with
        // NO null guard (the verbatim SetILVOutputPointer), so it
        // must follow create_xmtr above.  Previously called from
        // HL2Stream::open() on EVERY stop/start — re-allocating
        // prn each cycle (leak + wire-state reset).  open() now
        // asserts the prn-non-null contract (netInterface.c:40)
        // instead; if wdsp.dll failed to load this block never
        // runs and open() refuses with a clear qCritical (no
        // WDSP = no radio, the reference posture).
        lyra::wire::create_rnet();
        qInfo("[wire] P3: create_rnet() — prn allocated, "
              "SendpOutboundTx(OutBound) registered "
              "(pcm->OutboundTx -> xmtr[0].pilv)");
        host->markRadioLayerReady();

        // #158 DL-1 — PortAudio process init, once per process,
        // adjacent to create_rnet (the reference brings PortAudio up
        // in netInterface alongside the radio).  WdspEngine's PC
        // speaker stream also initializes it on demand (idempotent).
        // The matching Pa_Terminate is quit order step pc-audio.
        {
            int paErr = lyra::audio::initPortAudio();
            if (paErr == 0)
                qInfo("[wire] DL-1: PortAudio initialized");
            else
                qWarning("[wire] DL-1: Pa_Initialize failed (err=%d) — "
                         "PC audio unavailable", paErr);
        }

        // TX-1 Path A: construct micSource NOW that the WDSP DLL
        // is loaded.  Mic-source construction order RELATIVE to
        // create_xmtr: micSource AFTER the xmtr because the
        // eventual Stage 7.5 mic-consumer-lambda (which calls
        // lyra::wire::Inbound(1, n, mic_iq) -> CMB ring ->
        // cm_main pump -> xcmaster(1) -> fexchange0 + xilv via
        // pcm->xmtr[0]) requires the TX channel + ILV to be live
        // when the first Inbound fires.
        //
        micSource_ = new lyra::dsp::Hl2Ep6MicSource(*stream);
        // Quit order step mic-source: after the stream closes, so the
        // dtor's ep6Thread().set_mic_sink({}) lands with the EP6 thread
        // stopped (Stage 2b2c, the F1 set-once-before-start contract).
        lifecycle_.started("mic-source", [this]() {
            qWarning("[shutdown] handler-3 ENTRY (delete micSource - ~Hl2Ep6MicSource runs now)");
            delete micSource_; micSource_ = nullptr;
            qWarning("[shutdown] handler-3 EXIT");
        });

        // P4.b §4 — FSM re-home: re-wire the TxControl surface to
        // the WIRE-LIVE WDSP TXA channel chid(1,0).  The TX-rip
        // Phase 1 removal left txControl_ UNREGISTERED, so
        // create_xmtr opened the TXA channel but the FSM never armed
        // it (SetChannelState) and never pushed its mode / ALC /
        // bandpass — it sat at create-time defaults, incl. the ALC
        // max-gain trap that pins the TXA output chain to silence.
        // Result: keyed TX (voice AND tune) emitted nothing on the
        // wire (operator bench 2026-06-13).  The old provider drove
        // a now-deleted TxDspWorker/TxChannel (origin/main:src/
        // main.cpp:673); re-pointed here to the wdspcalls seam on
        // chid(1,0), the wire-live owner of the TXA channel.  This
        // is the Lyra-native FSM control seam; the SetChannelState /
        // SetTXA* calls + values are reference-faithful (the
        // reference's MOX handler calls them directly — console.cs:
        // 30345 SetChannelState(id(1,0),1,0) keydown / :30357
        // (id(1,0),0,1) keyup; SetTXA* at channel setup).
        lyra::engine::wiring::txControl(stream);
        lyra::engine::wiring::txModeFollow(stream, wdspEngine, prefs, host);

        // #175 — waterfall-ID arm/cadence orchestrator.  Owns the
        // chip-armed "send once + every N min" behaviour: per burst it
        // flattens TX (TCI source + whole-rack bypass + DIGU/DIGL +
        // leveler-off) and restores the operator's TX state on the
        // un-key edge.  All transient/non-persisted (no Prefs/QSettings
        // touched) so a crash mid-burst can't strand source/mode.
        // Parented to the stream (session lifetime).
        new WaterfallIdController(prefs, stream, wdspEngine, stream);

        lyra::engine::wiring::ctuneAndTxBandpass(stream, prefs, wdspEngine);
        lyra::engine::wiring::rxFilterLow(prefs, wdspEngine);
        lyra::engine::wiring::hwPtt(prefs, stream);

        // ── Session restore: NR-C + CTUN (tester request 2026-07-03) ──
        // Both RX-only, so — unlike WF-ID, which we force OFF each launch
        // for TX safety — there's no reason not to remember them.
        //
        // Sample rate MUST land on the engine before loadNoiseProfile.
        // Profiles are rate-tagged; a mismatch loads nothing.  Since
        // v0.24.4, ModeFilterPanel's applyRate() runs only after deferred
        // QML docks — AFTER this block — so autoload was always racing
        // the default 192 kHz.  Push Prefs here (idempotent with QML).
        {
            const int rate = prefs->sampleRate();
            stream->setSampleRate(rate);
            wdspEngine->setSampleRate(rate);
        }
        //  • Auto-load: Settings → Noise combo, else last saved/loaded
        //    profile.  NR-C on/off follows dsp/noiseApplyEnabled (off
        //    at exit stays off).  Rate-guarded.
        //  • Re-apply after docksReady: deferred AudioPanel ComboBoxes
        //    used to fire onActivated at bind and wipe apply/FFT.
        //  • Re-engage CTUN if it was on — the stream restored
        //    rx1FreqHz in its ctor, so it locks at the real dial.
        {
            wdspEngine->restoreLastNoiseProfile();
            // Qt build only: the AudioPanel ComboBoxes fire onActivated
            // at bind and again shortly after the dock is live; re-apply
            // after that, or NR-C is blank on every restart.  The console
            // build has no QML docks (docksReady never fired there).
            if (QSettings().value(QStringLiteral("ui/ctunEnabled"), false)
                    .toBool())
                stream->setCtuneEnabled(true);
        }
    }

    // Qt build only.  The console connects on launch itself
    // (connectOnLaunchIfEnabled), and this block waited on the QML
    // docks, which the console build never builds.



    // Startup companions (SDRLogger+, generic slots, Apps auto-start).
    // Arm ONLY after ensureWisdom() + create_rnet() (or a failed DLL
    // load). A 2.5 s timer from process start used to fire inside
    // wisdom's nested event loop; Logger's TCI then raced FFTW.
    QTimer::singleShot(1500, qApp, [skip = skipCompanionAutostart_]() {
        lyra::profile::CompanionLauncher::autostartAll(skip);
    });

    emit radioLayerAttempted();
}

} // namespace lyra::engine

// Lyra — EngineHost::buildCore(): the engine's core services, moved from
// main.cpp (ticket 07, qt-free-engine) in their order and unchanged: the
// discovery, the CMaster radio structure and create_cmaster, the TX hooks,
// the stream, the WDSP library and engine, the IQ routing, Prefs, the
// profiles and the weather service.  The connects that sat between them are
// in the engine/EngineHostWiring*.cpp files now, called from the place each
// group sat (connect order on one signal matters).  Each is a
// child of the application object, as before, so the app deletes them in
// creation order.  The quit order's start steps are recorded where each
// service starts.

#include "engine/EngineHost.h"
#include "engine/EngineHostWiring.h"
#include "engine/CalVoice.h"

#include "hl2_discovery.h"
#include "hl2_stream.h"
#include "wdsp_engine.h"
#include "wdsp_native.h"
#include "wire/CMaster.h"
#include "wire/cmsetup.h"
#include "wire/Ep6RecvThread.h"
#include "audio/MacMicInput.h"
#include "audio/PortAudioSession.h"
#include "audio/TxAudioRoute.h"
#include "eqmodel.h"
#include "speechmodel.h"
#include "combinatormodel.h"
#include "platemodel.h"
#include "recorder/BandReplay.h"
#include "recorder/IqTap.h"
#include "logbuffer.h"
#include "prefs.h"
#include "profile/ProfileManager.h"
#include "profile/ProfileBindings.h"
#include "profile/ProfileStore.h"
#include "wxservice.h"

#include <QCoreApplication>
#include <QSettings>

#include <algorithm>
#include <cmath>
#include <memory>
#include <optional>

// P0.d — consumer-side declarations for the PORT-exported ChannelMaster
// functions called here (definitions: wire/cmsetup.cpp, cmsetup.c:29-86).
// The reference exports them with no header declaration.
namespace lyra::wire {
void SetRadioStructure (int cmSTREAM, int cmRCVR, int cmXMTR,
	int cmSubRCVR, int cmNspc, int* cmSPC, int* cmMAXInbound,
	int cmMAXInRate, int cmMAXAudioRate, int cmMAXTxOutRate);
void set_cmdefault_rates (int* xcm_inrates, int aud_outrate,
	int* rcvr_ch_outrates, int* xmtr_ch_outrates);
}  // namespace lyra::wire

namespace lyra::engine {

void EngineHost::buildCore()
{
    // Discovery lives on the Qt main thread.  This is FINE: its UdpSocket
    // is fully async / event-loop-driven on Qt (no blocking recvfrom,
    // no GIL, no Python).  The "wire path on its OWN OS thread"
    // requirement applies to the real-time EP2 writer (380 Hz
    // cadence) and the RX loop (~5000 datagrams/s) — those land in
    // dedicated threads in later commits.  Discovery is one-shot
    // bursty UDP — it does not need its own thread, and putting it
    // on one breaks QML's main-thread Connections requirement
    // (QQmlEngine refuses cross-thread connect from QML).
    auto *discovery = new lyra::ipc::HL2Discovery(qApp);

    // P0.d — radio-structure configuration, the reference's locked
    // pre-create contract: "set radio structure, call this first"
    // (SetRadioStructure, cmsetup.c:29) then "set default sample
    // rates, call this before 'create'" (set_cmdefault_rates,
    // cmsetup.c:58).  The reference's C# console drives these via
    // DllImport before CreateRadio(); Lyra's operating-point VALUES
    // are configuration (not ported code):
    //
    //   cmSTREAM   = 2  — stream 0 = RX1 (stream exists per the
    //                     reference layout; its pump idles because
    //                     Lyra's RX dispatch is router->WdspEngine,
    //                     the operator-approved hybrid — no Inbound()
    //                     producer feeds it), stream 1 = TX.
    //   cmRCVR     = 1, cmXMTR = 1, cmSubRCVR = 1, cmNspc = 0.
    //                     Derived ids then match the live channel
    //                     layout exactly: chid(0,0)=0 (WdspEngine RX1
    //                     channel), chid(1,0)=1 (TX channel),
    //                     inid(1,0)=1, txid(1)=0.
    //   cmMAXInbound  = 256/stream (max samples per Inbound() call —
    //                     comfortably above the EP6 mic batch).
    //   cmMAXInRate   = 384000 (HL2 max IQ rate).
    //   cmMAXAudioRate = 48000 (AK4951 codec rate, CLAUDE.md §3.5).
    //   cmMAXTxOutRate = 192000: the TX channel out[] buffers are
    //                     pre-allocated at getbuffsize(cmMAXTxOutRate)
    //                     so the shared TXA channel can be raised to the
    //                     192 kHz P2 DUC rate at runtime (SetXmtrDucOutrate)
    //                     without a realloc.  P1/HL2 still OPENS the channel
    //                     at 48 kHz out (ch_outrate unchanged) — this only
    //                     enlarges the allocation ceiling, so P1 behaviour
    //                     is byte-identical.
    //   xcm_inrates   = 48000 per stream (TX mic-in rate; stream 0
    //                     unused by the pump), audio out 48000,
    //                     rcvr/xmtr ch_outrates 48000 -> every
    //                     derived size = getbuffsize(48000) = 64.
    {
        int cmSPC[cmMAXspc]   = {0, 0};
        int cmMAXInbound[2]   = {256, 256};
        lyra::wire::SetRadioStructure(2, 1, 1, 1, 0, cmSPC,
                                      cmMAXInbound, 384000, 48000, 192000);
        int xcm_inrates[2]    = {48000, 48000};
        int rcvr_outrates[1]  = {48000};
        int xmtr_outrates[1]  = {48000};
        lyra::wire::set_cmdefault_rates(xcm_inrates, 48000,
                                        rcvr_outrates, xmtr_outrates);
    }

    // Reference cmaster.c:273-320 — `create_cmaster()` is the central
    // process-wide CMaster lifecycle init (P0.d verbatim port; every
    // deferred subsystem is enumerated inline in src/wire/CMaster.cpp
    // with the reference text carried in place).  The router create at
    // cmaster.c:316 is inside this call; the per-stream CMB rings +
    // pump threads + in[] buffers + update[] critical sections are
    // created here per the reference per-stream loop.  create_xmtr()
    // is the one DEFERRED-CALLSITE accommodation — it runs in the
    // QTimer block below AFTER wdsp->load() + resolve_wdsp_calls()
    // (its OpenChannel/XCreateAnalyzer calls need the resolved seam).
    //
    // Must be called BEFORE HL2Stream construction (which wires the
    // EP6 thread to router_instance(0) on open) AND BEFORE the
    // `register_sink(...)` call below.  Process-lifetime; the matching
    // `destroy_cmaster()` runs in quit order step cmaster AFTER all
    // consumers (the HL2Stream itself) have been torn down — matches
    // the reference's destroy_cmaster reverse-order discipline.
    lyra::wire::create_cmaster();
    lifecycle_.started("cmaster", []() {
        // Reference cmaster.c:322-337, the reverse of create_cmaster (incl.
        // destroy_router(0,0)).  The stream is closed, so no xrouter()
        // dispatch is in flight through &router_instance(0).
        qWarning("[shutdown] handler-4 ENTRY (destroy_cmaster)");
        lyra::wire::destroy_cmaster();
    });

    // TCI TX-audio re-home: register the TciTxBridge (or, for the "micpc"
    // source, the Mac microphone; see audio/TxAudioRoute) as the
    // InboundTCITxAudio source so the verbatim cm_main TX pump can pull
    // it (CMaster.cpp xcmaster case 1, gated on use_tci_audio).  Process-lifetime; safe immediately after
    // create_cmaster (pcm now exists).  The use_tci_audio gate itself is
    // wired to the operator mic-source selector below (after prefs).
    lyra::wire::SendpInboundTCITxAudio(&lyra::audio::txInboundCb);

    // #50 native parametric-EQ rack stage: register EqModel's static bridge
    // as the pre-fexchange0 mic-EQ processor.  No-op until the EqModel is
    // constructed (MainWindow) — its ctor publishes the live engine, its
    // dtor clears it; the cb null-checks, so registration order is safe.
    lyra::wire::SendpTxEqProcessor(&lyra::ui::EqModel::txProcessCb);
    lyra::wire::SendpTxCalNoise(&lyra::engine::calvoice::fillCalVoice);

    // #88 native speech rack (Auto-AGC + De-esser): register before the EQ
    // in the mic chain.  Same no-op-until-constructed safety as the EQ hook.
    lyra::wire::SendpTxSpeechProcessor(&lyra::ui::SpeechModel::txProcessCb);

    // #51 native 5-band combinator: register AFTER the EQ in the mic chain
    // (Speech -> EQ -> Combinator).  Same no-op-until-constructed safety, and
    // the model defaults the stage OFF so it's inert until the operator
    // enables it.
    lyra::wire::SendpTxCombinatorProcessor(&lyra::ui::CombinatorModel::txProcessCb);

    // #52 native Plate reverb: register AFTER the combinator in the mic chain
    // (Speech -> EQ -> Combinator -> Plate).  Same no-op-until-constructed
    // safety; the model defaults the stage OFF so it's inert until enabled.
    lyra::wire::SendpTxPlateProcessor(&lyra::ui::PlateModel::txProcessCb);

    lyra::wire::SendpTxBurstProcessor(&lyra::ipc::HL2Stream::mixFm1750Tx);

    // Step 2a: the stream object opens the EP6 RX path to a
    // selected radio on its OWN dedicated OS thread (std::jthread
    // inside HL2Stream — see hl2_stream.h for the locked
    // architecture rationale).  Exposed to QML as `Stream`.
    auto *stream = new lyra::ipc::HL2Stream(qApp);
    lifecycle_.started("stream", [stream]() {
        // Joins the RX loop and EP6 threads, so no feedIq() runs into a
        // half-torn-down engine / freed audio ring (WdspEngine::stopAudio).
        qWarning("[shutdown] handler-2 ENTRY (stream->close)");
        if (stream) stream->close();
        qWarning("[shutdown] handler-2 EXIT");
    });

    // Step 3a: bundle the WDSP DSP engine.  Created here so the
    // QML context-property is available when Main.qml loads, but
    // load() itself is DEFERRED until AFTER engine.loadFromModule
    // — otherwise the logLine signal we emit on success/failure
    // arrives before the QML Connections are wired and the
    // operator never sees the result.  Step 3a's scope is
    // load-or-fail only — no symbols resolved yet (Step 3b), no
    // DSP yet (Step 3c+).
    auto *wdsp = new lyra::dsp::WdspNative(qApp);

    // Step 3c-ii: the WDSP RX channel engine.  Owns the lifecycle of
    // a single WDSP receiver channel (OpenChannel + config + start /
    // stop + close).  Created here so the QML context-property exists
    // when Main.qml loads; openRx1() is DEFERRED until after the DLL
    // loads + wisdom is ensured (below) so the channel-open is fast.
    auto *wdspEngine = new lyra::dsp::WdspEngine(wdsp, qApp);
    lifecycle_.started("wdsp-engine", [wdspEngine]() {
        // Closes RX1/RX2 and destroys the id-0 audio mixer.  After the cm
        // threads stop (xcmaster mixes TX monitor audio into that mixer),
        // before PortAudio goes, and here rather than from ~WdspEngine:
        // WdspNative is an earlier child of the app, so it unloads libwdsp
        // before ~WdspEngine runs.
        wdspEngine->shutdown();
        qWarning("[shutdown] handler-4 EXIT");
    });

    // Stage 2b2-fix-v3 — Step 3d: route DDC0 baseband IQ from the
    // EP6 thread into the DSP engine.  Registers directly on
    // router_instance(0) port=0/call_idx=0/ctrl_word=0 — the
    // reference's `LoadRouterAll(prouter[0], …)` posture
    // (router.c) flattened to the single-sink case Lyra needs.
    // Signature is the reference's (n_samples, iq_pairs) order;
    // we adapt to WdspEngine::feedIq(iq, n) inside the lambda.
    // Routes BEFORE HL2Stream::open() spawns the EP6 thread, so
    // the very first datagram dispatched lands in the sink.  No
    // HL2Stream shim involved — the previous `setIqSink(…)`
    // member was a Lyra-native arg-reorder wrapper; retiring it
    // matches the reference's "register at the router directly"
    // shape (Rule 26 cleanup).
    lyra::wire::register_sink(
        lyra::wire::router_instance(0),
        /*port=*/0, /*call_idx=*/0, /*ctrl_word=*/0,
        [wdspEngine](int n, const double* iq) {
            // Raw IQ capture taps DDC0 first; while an IQ file plays into
            // RX1 the radio's DDC0 IQ is dropped (recorder/IqTap.h).
            auto &iqTap = lyra::recorder::IqTap::instance();
            iqTap.feedRadio(n, iq);
            lyra::recorder::BandReplay::feedRadio(n, iq);
            if (iqTap.radioHeld())
                return;
            wdspEngine->feedIq(iq, n);
        });
    lyra::wire::register_sink(
        lyra::wire::router_instance(0),
        /*port=*/2, /*call_idx=*/0, /*ctrl_word=*/0,
        [wdspEngine](int n, const double* iq) {
            // A band replay feeds RX2 itself, in step.
            if (!lyra::recorder::IqTap::instance().radioHeld())
                wdspEngine->feedIqRx2(iq, n);
        });

    // Step 5: RX audio → HL2 onboard-codec (AK4951) jack is handled
    // inside WdspEngine now — dispatchAudioFrame → OutBound(0) → the
    // verbatim EP2 writer (sendProtocol1Samples).  The old
    // setHl2AudioSink/pushAudio EP2-ring path retired in §7.

    lyra::engine::wiring::streamToEngine(stream, wdspEngine);

    // Operator preferences, shared by the engine services and the console.
    auto *prefs = new lyra::ui::Prefs(qApp);
    lyra::engine::wiring::logVerbosityFollow(prefs);
    lyra::engine::wiring::moxToPrefs(stream, prefs);

    // TCI TX-audio source gate (re-home): when the operator selects "tci"
    // as the mic source, set use_tci_audio so the verbatim xcmaster TX
    // pump pulls from the TciTxBridge instead of the AK4951 EP6 mic;
    // "mic1" (or anything else) → hardware mic.  Single transmitter → txid 0.
    // Drop any stale TCI backlog when switching away from TCI.  Seed now +
    // track operator changes.
    lyra::engine::wiring::txMicSource(stream, prefs);
    // PC audio is in play from here (a Mac-mic TX source opens a
    // PortAudio input), so the quit order's pc-audio step starts here.
    lifecycle_.started("pc-audio", []() {
        // #158 DL-1: Pa_Terminate, after every radio/audio step.  A no-op
        // if Pa_Initialize never ran.
        qWarning("[shutdown] handler-PA ENTRY (Pa_Terminate)");
        lyra::audio::MacMicInput::instance().stop();
        lyra::audio::terminatePortAudio();
        qWarning("[shutdown] handler-PA EXIT");
    });

    // ---- TX/RX Profiles (Stage 0b — live wiring) ----------------------
    // Named profile bundles recalled as a unit (Thetis TX-Profile idiom,
    // Lyra-native; docs/architecture/PROFILE_MODEL_STAGE0_DESIGN.md).
    // ProfileManager is decoupled from prefs/stream/wdspEngine via the
    // capture/apply ProfileBindings built here (the only place all three
    // are in scope).  Stage-0 = the EXISTING fields (the profile's vac*
    // fields are no longer applied: VAC was deleted 2026-12-06).  PA-enable + PTT-input stay GLOBAL.
    // The Settings→Profiles tab (#49) + front ProfilePanel dock (#55)
    // wire to `profiles` in Stage 0c; dirty-refresh signal fan-out lands
    // there too (no consumer of modifiedChanged exists until the dock).
    auto *profileSettings = new QSettings(qApp);  // app org/app name (set at startup)
    lyra::profile::ProfileBindings pb =
        lyra::engine::wiring::profileBindings(stream, prefs, wdspEngine);
    auto *profiles = new lyra::profile::ProfileManager(
        std::move(pb), lyra::profile::ProfileStore(profileSettings), qApp);
    lyra::engine::wiring::profilesFollow(stream, prefs, wdspEngine, profiles);

    // applyDefaultAtStartup() is deferred to AFTER MainWindow is built (see
    // below) — the #49 rack models (EqModel/.../PlateModel) are MainWindow
    // members, so the default profile's rack blobs only have somewhere to
    // land once the window exists.  The non-rack fields apply identically
    // either way (it behaves like loading the default profile at launch).

    lyra::engine::wiring::tuneDrive(stream, prefs);
    // Weather-alert service — polls the operator's enabled sources and
    // feeds the header badges + toasts.  Reads its location from Prefs,
    // so a station-location change re-arms it.
    auto *wx = new lyra::wx::WxService(prefs, qApp);
    lyra::engine::wiring::wxFollow(prefs, wx);

    discovery_ = discovery;
    stream_    = stream;
    wdsp_      = wdsp;
    engine_    = wdspEngine;
    prefs_     = prefs;
    wx_        = wx;
    profiles_  = profiles;
}

} // namespace lyra::engine

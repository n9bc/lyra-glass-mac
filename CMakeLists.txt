# Lyra — Hermes Lite 2 / 2+ SDR transceiver, native C++ rebuild.
#
# Architecture (operator-locked 2026-05-20):
#   * C++23 (no Python, no GIL, anywhere)
#   * Qt 6 for the engine (the UI is the native SwiftUI console)
#   * Native UDP + OS threads for the wire path
#   * WDSP linked directly (lands in a later commit; Step 1 = window + discovery only)
#   * GPL v3+ (matches the existing Python Lyra tree + WDSP)
#
# Step 1 scope (this skeleton):
#   * Opens a window
#   * C++ UDP discovery thread broadcasts HPSDR Protocol 1 discovery
#     packets on every local NIC and surfaces any HL2 / HL2+ replies
#     in the window — proving the wire path can talk to the radio
#     from C++ with NO Python / NO GIL in the loop.

cmake_minimum_required(VERSION 3.21)

project(Lyra
    VERSION 0.25.46
    DESCRIPTION "Lyra Jugum — Hermes Lite 2/2+ SDR transceiver (C++23 / Qt6 rebuild)"
    LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_AUTOMOC ON)

# macOS: src/platform/app_activity_mac.mm talks to NSProcessInfo.
if(APPLE)
    enable_language(OBJCXX)
endif()

# Qt 6 for the engine only: the UI is the SwiftUI console, so no Qt Quick,
# QML, ShaderTools (swift-only step 1b) or Widgets (Phase 4).
find_package(Qt6 6.11 REQUIRED COMPONENTS Core Gui)

# Vulkan SDK -- optional at compile time (Qt RHI dynamically loads
# the Vulkan runtime via the loader at app launch), but having the
# headers installed silences the Qt-side WrapVulkanHeaders warning
# every configure pass.  Operator-side install steps:
#   1. https://vulkan.lunarg.com/sdk/home#windows -> SDK Installer
#   2. Default install location; restart shell so VULKAN_SDK env
#      var is set.
# If the SDK is absent we silently skip -- Lyra still runs (Qt RHI
# falls back to D3D12 -> OpenGL transparently per FEATURES.md §0).
find_package(Vulkan QUIET)

# --- PortAudio (#158 device-layer rebuild, DL-0) ----------------------
# Vendored PortAudio 19.7.0 SOURCE (third_party/portaudio) — the SAME
# version the reference bundles — static-linked into lyra.exe.  This is
# the full-duplex host-audio engine for the IVAC device layer: ONE
# duplex stream + one callback doing both directions on one clock
# (replacing the two independent Qt streams).  Static (PA_BUILD_SHARED_LIBS
# OFF) so there is no extra DLL to ship; tests/examples off.  MIT-licensed
# (third_party/portaudio/LICENSE.txt; notice retained in NOTICE.md/
# CREDITS.md — distinct from the WDSP no-attribution posture).
set(PA_BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(PA_BUILD_TESTS       OFF CACHE BOOL "" FORCE)
set(PA_BUILD_EXAMPLES    OFF CACHE BOOL "" FORCE)
# Lyra Mac Edition is the native SwiftUI console, macOS only (swift-only step 1b): the
# Qt MainWindow build is gone.  LYRA_OBSERVATORY stays defined for the code
# that still names it.
if(NOT APPLE)
    message(FATAL_ERROR "Lyra Mac Edition builds only on macOS (the SwiftUI console)")
endif()
set(LYRA_OBSERVATORY ON)
# ASIO is a Windows-only host API; Lyra Mac Edition is macOS-only.
set(PA_USE_ASIO OFF CACHE BOOL "" FORCE)
add_subdirectory(third_party/portaudio EXCLUDE_FROM_ALL)

# --- ONNX Runtime (Deep CW neural CW decoder) ------------------------
# Prebuilt CPU ONNX Runtime (MIT, Microsoft).  Only the API headers +
# license are committed under third_party/onnxruntime; the runtime library
# comes from the system (see third_party/onnxruntime/README.md).  Imported
# as a SHARED lib.  Used by src/dsp/deepcw/ to run the Deep CW model
# (e04, AGPL-3.0-only; the model is in third_party/deepcw and is bundled
# at build time, see LYRA_DEEPCW_MODEL_DIR below).
set(ORT_DIR ${CMAKE_CURRENT_SOURCE_DIR}/third_party/onnxruntime)
add_library(onnxruntime SHARED IMPORTED)
# The runtime library comes from the system (macOS: `brew install onnxruntime`).
#
# The vendored headers are kept on the include path rather than the
# system ones, so every platform compiles src/dsp/deepcw/ against the
# same API.  That is safe in this direction and only this direction: the
# ORT C API is versioned, a client asks for its own ORT_API_VERSION at
# runtime, and a newer runtime still serves an older request.  Headers
# NEWER than the runtime would fail at OrtGetApiBase()->GetApi() instead,
# which is why this does not simply prefer whatever Homebrew ships.
find_library(ORT_LIBRARY
    NAMES onnxruntime
    HINTS "$ENV{ONNXRUNTIME_ROOT}/lib" /opt/homebrew/opt/onnxruntime/lib
          /usr/local/opt/onnxruntime/lib
    DOC "ONNX Runtime shared library for the Deep CW decoder")
if(NOT ORT_LIBRARY)
    message(FATAL_ERROR
        "ONNX Runtime not found — the Deep CW neural CW decoder needs it.\n"
        "  macOS: brew install onnxruntime\n"
        "  or set ONNXRUNTIME_ROOT to a directory containing lib/.")
endif()
set_target_properties(onnxruntime PROPERTIES
    IMPORTED_LOCATION             "${ORT_LIBRARY}"
    INTERFACE_INCLUDE_DIRECTORIES ${ORT_DIR}/include)
message(STATUS "ONNX Runtime (Deep CW): ${ORT_LIBRARY}")

qt_standard_project_setup(REQUIRES 6.5)

qt_add_executable(lyra
    src/main.cpp
    src/hl2_discovery.h
    src/hl2_discovery.cpp
    src/hl2_stream.h
    src/hl2_stream.cpp
    src/wdsp_native.h
    src/wdsp_native.cpp
    src/wdsp_engine.h
    src/wdsp_engine.cpp
    src/wdsp_engine_rx2.cpp
    src/wdsp_engine_hover.cpp
    src/mic_source.h
    src/mic_source.cpp
    src/win_perf.cpp
    # Platform layer — Win32/POSIX seams.  On Windows these delegate to
    # the same APIs the code used before, so the Windows build is
    # unchanged; on macOS/Linux they supply the POSIX equivalents.
    # See src/platform/win32_compat.h for the design rationale.
    src/platform/win32_compat.h
    src/platform/socket_compat.h
    src/platform/dynamic_library.h
    src/platform/dynamic_library.cpp
    src/platform/thread_priority.h
    src/platform/thread_priority.cpp
    src/platform/app_activity.h
    # Multi-rig Stage 1 — per-family capability descriptor (inert
    # scaffolding; see docs/architecture/multi_rig_design.md).
    src/rig/RadioCapabilities.h
    src/rig/RadioCapabilities.cpp
    # Multi-rig Stage 2 — rig registry + identity (inert; seeded/routed
    # in Stage 3).
    src/rig/RigRegistry.h
    src/rig/RigRegistry.cpp
    # Multi-rig Stage 3 — active-rig key routing + snapshot-gated migration.
    src/rig/RigScope.h
    src/rig/RigScope.cpp
    # TX-rip Phase 1 step 1c-a — wire/ empty skeletons.  Populated
    # in Phase 2 per docs/TX_ARCHITECTURAL_MAPPING.md §3 / §5.4 / §8.
    src/wire/RadioNet.h
    src/wire/RadioNet.cpp
    src/wire/CMaster.h
    src/wire/CMaster.cpp
    # P0.d — cmbuffs.{h,c} DIRECT PORT (verbatim: `cmb, *CMB` twin
    # typedef, malloc0/_aligned_free, the CMB ring + cm_main pump
    # thread at the central producer/consumer hand-off between the
    # Inbound() producer and the cmdata consumer → xcmaster →
    # fexchange0 + xilv → wire).  Supersedes the Phase-C retrofit
    # and its operator-rejected deviations.
    src/wire/CmBuffs.h
    src/wire/CmBuffs.cpp
    # P1 — obbuffs.{h,c} DIRECT PORT (verbatim: `obb, *OBB` twin
    # typedef, file-scope obp four-alias bank, calloc/free 2014-era
    # idioms kept as the reference ships them).  The TX-OUT seam:
    # OutBound producer → ring → ob_main pump → sendOutbound
    # (DEFERRED to P2).  Dormant until P3 registers OutBound and a
    # caller creates the rings.
    src/wire/ObBuffs.h
    src/wire/ObBuffs.cpp
    # P2.c — network.c PARTIAL DIRECT PORT (sendOutbound verbatim,
    # network.c:1237-1341): the consumer-side hand-off ob_main calls
    # — P1-branch outLRbufp/outIQbufp memcpy + semaphore handshake
    # LIVE; ETH branch DEFERRED (Protocol 2/ANAN = v0.4).  Dormant
    # until P3/P4.
    src/wire/Network.cpp
    # P4.a — networkproto1.c PARTIAL DIRECT PORT
    # (sendProtocol1Samples verbatim, networkproto1.c:1204-1267):
    # the EP2 writer thread.  DORMANT until P4.b starts it.
    src/wire/NetworkProto1.cpp
    # P0.d — cmsetup.{h,c} DIRECT PORT (verbatim: the five cmMAX*
    # sizing macros, the stream/channel-id helpers rxid/txid/sp0id/
    # stype/chid/inid/mixinid/getbuffsize, SetRadioStructure +
    # set_cmdefault_rates configuration surface).
    src/wire/cmsetup.h
    src/wire/cmsetup.cpp
    # P0.a — WDSP call table: the single operator-approved linkage
    # seam for the ChannelMaster direct port (function pointers
    # carrying the WDSP exports' exact names, resolved once from the
    # loaded wdsp.dll; includes the full PureSignal entry-point
    # family).  See src/wire/wdspcalls.h preamble for the seam
    # rationale + per-entry signature citations.
    src/wire/wdspcalls.h
    src/wire/wdspcalls.cpp
    # P0.b — ChannelMaster family common header (reference cmcomm.h
    # surface: complex typedef + PORT + malloc0 ported verbatim from
    # wdsp/utilities.c:37-43, which is NOT a DLL export).  Grows to
    # the full reference cmcomm.h umbrella in P0.d.
    src/wire/cmcomm.h
    src/wire/cmcomm.cpp
    # P0.b — ilv.{h,c} DIRECT PORT (verbatim: `ilv, *ILV` twin
    # typedef, raw Outbound fn ptr, pcm->xmtr[].pilv setters,
    # malloc0/_aligned_free).  Supersedes the retired src/wdsp/ILV
    # retrofit and its operator-rejected deviations.
    src/wire/ILV.h
    src/wire/ILV.cpp
    # txgain.{h,c} DIRECT PORT (NR0V/ChannelMaster) — the TX-output
    # fixed-gain + amp-protect block for PS-safe HL2 power control.
    src/wire/TxGain.cpp
    # P0.c — aamix.{h,c} DIRECT PORT (verbatim: `aamix, *AAMIX` twin
    # typedef, raw Outbound fn ptr, paamix[] bank private to the .cpp,
    # RESAMPLE public-ABI typedef at wire/resample.h).  Supersedes the
    # retired src/wdsp/AAMix retrofit + src/wdsp/Resample.h.
    src/wire/resample.h
    src/wire/AAMix.h
    src/wire/AAMix.cpp
    # PortAudio process init/terminate (moved out of the deleted VAC layer).
    src/audio/PortAudioSession.h
    src/audio/PortAudioSession.cpp
    src/audio/MacMicInput.h
    src/audio/MacMicInput.cpp
    src/audio/MicPermission.h
    src/audio/MicPermission.mm
    src/audio/TxAudioRoute.h
    src/audio/TxAudioRoute.cpp
    src/wire/RbpFilter.h
    src/wire/RbpFilter.cpp
    src/wire/FrameComposer.h
    src/wire/FrameComposer.cpp
    src/wire/Hl2IoBoard.h
    src/wire/Hl2IoBoard.cpp
    src/wire/Ep6RecvThread.h
    src/wire/Ep6RecvThread.cpp
    src/wire/Router.h
    src/wire/Router.cpp
    src/wire/MetisFrame.h
    src/wire/MetisFrame.cpp
    src/wire/ForceCandC.h
    src/wire/ForceCandC.cpp
    # P2 TX: fail-closed safety, packet encoders, native DUC-IQ writer,
    # 48 kHz CMaster pump, and bounded CMaster-to-writer IQ FIFO.
    src/wire/P2TxSafety.h
    src/wire/P2TxSafety.cpp
    src/wire/P2TxPackets.h
    src/wire/P2TxPackets.cpp
    src/wire/P2TxFifo.h
    src/wire/P2TxFifo.cpp
    src/wire/P2TxCmaster.h
    src/wire/P2TxCmaster.cpp
    src/wire/P2TxPump.h
    src/wire/P2TxPump.cpp
    src/wire/P2TxWriter.h
    src/wire/P2TxWriter.cpp
    src/wire/P2NativeUdp.h
    src/wire/P2NativeUdp.cpp
    # Protocol 2 (Saturn / ANAN G2) Phase B — control-plane session
    # (general packet + HP run-bit keepalive + status stream parse).
    # WIRE-INERT in the app today: compiled so it tracks the tree, but
    # nothing in lyra.exe opens a P2 session yet.  Bench-driven via the
    # test_p2_session console tool below.  References: KD4YAL Saturn
    # p2app (radio side) + Thetis network.c (client side) — see
    # P2Session.h preamble.
    src/wire/P2Session.h
    src/wire/P2Session.cpp
    # P2 Phase D — app-side bridge: P2Session on its own thread feeding
    # DDC0 IQ into router 0 (the same sink the EP6 path uses → WdspEngine
    # feedIq → full RX chain + panadapter + audio out).  HL2Stream stays
    # the tuning authority; the bridge follows rx1FreqChanged.  RX-only.
    src/wire/P2RxBridge.h
    src/wire/P2RxBridge.cpp
    # Hardware model catalog (Layer 1 of the radio-profile stack) —
    # Thetis clsHardwareSpecific.cs as a data table: per-marketed-model
    # ADC/BPF/telemetry/calibration/PA-gain capability rows, keyed by
    # the Thetis model strings.  See docs/P2_HARDWARE_PROFILES_PLAN.md.
    src/hardware/HardwareCatalog.h
    src/hardware/HardwareCatalog.cpp
    src/hardware/ActiveFrontEndModel.h
    src/hardware/ActiveFrontEndModel.cpp
    # (src/radioprofile/{RadioProfile.h,RadioProfileStore.{h,cpp}}
    # RETIRED 2026-07-20 — the identity-layer fold agreed with N8SDR:
    # hardwareModelKey/trxAntenna/audioRoute/firstSeen/lastSeen moved
    # onto rig::RigProfile (src/rig/RigRegistry.h), the shared multi-
    # rig identity store, retiring this JSON-backed parallel one.
    # See docs/architecture/p2_identity_reconciliation.md Part 1.
    # TX-rip Phase 1 step 1c-b — wdsp/ empty skeletons.  Populated
    # in Phase 2 per docs/TX_ARCHITECTURAL_MAPPING.md §6.
    # (src/wdsp/TxChannel.{h,cpp} RETIRED 2026-06-12 — the P0.d
    # verbatim create_xmtr in src/wire/CMaster.cpp opens the WDSP
    # TXA channel itself through the wire/wdspcalls.h seam; the
    # runtime-DLL RAII carve-out the class existed for is gone.)
    src/wdsp/ChannelLifecycle.h
    # (Stage B src/wdsp/AAMix.{h,cpp} + src/wdsp/Resample.h RETIRED
    # 2026-06-11 — replaced by the P0.c verbatim direct port at
    # src/wire/AAMix.{h,cpp} + src/wire/resample.h above.)
    # (Stage C src/wdsp/ILV.{h,cpp} RETIRED 2026-06-11 — replaced by
    # the P0.b verbatim direct port at src/wire/ILV.{h,cpp} above.)
    # TX-rip Phase 1 step 1c-c — dsp/ empty skeletons.  Populated
    # in Phase 2 per docs/TX_ARCHITECTURAL_MAPPING.md §3.
    src/dsp/StreamThread.h
    src/dsp/StreamThread.cpp
    src/dsp/StreamRing.h
    src/dsp/StreamRegistry.h
    src/dsp/StreamRegistry.cpp
    # #50 / #59 — native parametric EQ (RBJ biquad cascade; Lyra-native,
    # not a WDSP port).  Pre-WDSP-TXA mic rack stage (TX) + post-RXA (RX).
    src/dsp/ParamEq.h
    src/dsp/ParamEq.cpp
    # #50 Stage-2b — live mic-spectrum analyzer behind the EQ curve.
    src/dsp/EqAnalyzer.h
    src/dsp/EqAnalyzer.cpp
    # #88 — native TX speech pre-processor (Auto-AGC leveller + De-esser),
    # a pre-EQ rack stage.
    src/dsp/SpeechProcessor.h
    src/dsp/SpeechProcessor.cpp
    # #51 — native 5-band Combinator (multiband comp + SBC).  Wire-inert
    # until the model/panel/wire stages land.
    src/dsp/Combinator.h
    src/dsp/Combinator.cpp
    # #52 — native Plate reverb (Schroeder-Moorer).  Wire-inert until the
    # model/panel/wire stages land.
    src/dsp/Plate.h
    src/dsp/Plate.cpp
    # #175 — TX Waterfall callsign Auto-ID raster generator (increment 1).
    # Pure text→audio; wire-inert until the keyed-burst orchestration lands.
    src/dsp/WaterfallId.h
    src/dsp/WaterfallId.cpp
    src/dsp/WaterfallIdRaster.mm
    # #173 CW-5a — native real-time CW decoder (IQ + AFC + matched filter +
    # adaptive floor + Bayesian dit/dah/Farnsworth classifier).  CW-mode-gated
    # RX tap; Lyra-native DSP, no Qt in the core.
    src/dsp/CwDecoder.h
    src/dsp/CwDecoder.cpp
    src/dsp/cw_fldigi/gfft.h
    src/dsp/cw_fldigi/fldigi_cw.h
    src/dsp/cw_fldigi/fldigi_cw.cpp
    src/dsp/FreqCalMeasure.h
    src/dsp/FreqCalMeasure.cpp
    # Deep CW neural CW decoder (second, selectable CW engine)
    src/dsp/deepcw/DeepCwResampler.h
    src/dsp/deepcw/DeepCwResampler.cpp
    src/dsp/deepcw/DeepCwSpectrogram.h
    src/dsp/deepcw/DeepCwSpectrogram.cpp
    src/dsp/deepcw/CwToneTracker.h
    src/dsp/deepcw/CwToneTracker.cpp
    src/dsp/deepcw/DeepCwCtc.h
    src/dsp/deepcw/DeepCwCtc.cpp
    src/dsp/deepcw/DeepCwCommit.h
    src/dsp/deepcw/DeepCwCommit.cpp
    src/dsp/deepcw/DeepCwModel.h
    src/dsp/deepcw/DeepCwModel.cpp
    src/dsp/deepcw/DeepCwDecoder.h
    src/dsp/deepcw/DeepCwDecoder.cpp
    # CW Skim: Lyra's built-in skimmer (see CONTEXT.md, .scratch/cw-skim/)
    src/dsp/skim/SkimFft.h
    src/dsp/skim/SkimFftMixed.h
    src/dsp/skim/SkimSpan.h
    src/dsp/skim/SkimSignalFinder.h
    src/dsp/skim/SkimSignalFinder.cpp
    src/dsp/skim/SkimChannelizer.h
    src/dsp/skim/SkimChannelizer.cpp
    src/dsp/skim/SkimCopy.h
    src/dsp/skim/SkimCopy.cpp
    src/dsp/skim/SkimDecoderPool.h
    src/dsp/skim/SkimDecoderPool.cpp
    src/dsp/skim/SkimSpotRules.h
    src/dsp/skim/SkimSpotRules.cpp
    src/dsp/skim/SkimWaterfall.h
    src/dsp/skim/SkimWaterfall.cpp
    src/dsp/skim/SkimEngine.h
    src/dsp/skim/SkimEngine.cpp
    src/dsp/skim/SkimWorker.h
    src/dsp/skim/SkimWorker.cpp
    # RBN-confirmed local callsign list (WdspEngine::ensureCwScpLocal /
    # cwNoteConfirmedCall).
    src/dsp/ScpLocal.h
    src/dsp/ScpLocal.cpp
    src/dsp/ZeroBeat.h
    src/dsp/ZeroBeat.cpp
    # (Stage 7.1 TxIqRing RETIRED 2026-06-09 — wrong-architecture
    # post-TXA placement per audit Agent F; replaced by the Thetis-
    # faithful pre-TXA CMB ring + cm_main pump thread at src/wire/
    # CmBuffs.{h,cpp} — see Phase C commit message.  Files deleted
    # from tree.)
    # TX-rip Phase 1 step 1c-d — tx/ empty skeletons.  Populated
    # in Phase 2 per docs/TX_ARCHITECTURAL_MAPPING.md §5.
    src/tx/PttFsm.h
    src/tx/PttFsm.cpp
    src/tx/KeydownSequence.h
    src/tx/KeydownSequence.cpp
    src/tx/KeyupSequence.h
    src/tx/KeyupSequence.cpp
    src/tx/AttOnTxPolicy.h
    src/tx/AttOnTxPolicy.cpp
    src/tx/TrSequencing.h
    src/tx/MoxEdgeFade.h
    src/tx/MoxEdgeFade.cpp
    # #105 CW-3a — host CW morse engine + keyer pump (FSM wiring follows).
    src/tx/CwMorse.h
    src/tx/CwMorse.cpp
    src/tx/CwKeyer.h
    src/tx/CwKeyer.cpp
    # #91 VOX — pure voice-operated-TX decision gate (threshold + open-
    # delay + hang + anti-VOX); HL2Stream owns the taps + PttSource::Vox.
    src/tx/VoxDetector.h
    src/tx/VoxDetector.cpp
    src/tx/ClipRecorderPlayer.h
    src/tx/ClipRecorderPlayer.cpp
    src/tx/WavIo.h
    src/tx/WavIo.cpp
    src/tx/ClipBank.h
    src/tx/ClipBank.cpp
    src/tx/VoiceKeyer.h
    src/tx/VoiceKeyer.cpp
    src/tx/LocalClipPlayer.h
    src/tx/LocalClipPlayer.cpp
    src/tx/ClipRecorder.h
    src/tx/ClipRecorder.cpp
    # Session Recorder (#201) — RX/TX audio + timed pan/waterfall snapshots.
    # Headless engine (RT-safe ring + writer thread) + streaming WAV writer;
    # UI panel/status-chip + Settings tab + offline MP4 export land on top.
    src/recorder/WavStreamWriter.h
    src/recorder/WavStreamWriter.cpp
    src/recorder/RecorderEngine.h
    src/recorder/RecorderEngine.cpp
    src/recorder/IqTap.h
    src/recorder/IqTap.cpp
    # Band rewind: RX1 IQ of the last three minutes, saved and replayed.
    src/core/Json.cpp
    src/core/Json.h
    src/recorder/IqSource.h
    src/recorder/BandHistory.cpp
    src/recorder/BandHistory.h
    src/recorder/BandSource.cpp
    src/recorder/BandSource.h
    src/recorder/BandFiles.cpp
    src/recorder/BandReplay.h
    src/recorder/BandReplay.cpp
    src/recorder/BandFiles.h
    src/recorder/IqSession.h
    src/recorder/IqSession.cpp
    src/recorder/SessionConverter.h
    src/recorder/SessionConverter.cpp
    # TX-rip Phase 1 step 1c-e — tci/ empty skeletons (4 NEW
    # components; TciServer.{h,cpp} stays at top level and is
    # rewritten in-place in Phase 2 per §10.2 / §7).  Populated
    # in Phase 2 per docs/TX_ARCHITECTURAL_MAPPING.md §7.
    src/tci/TciListener.h
    src/tci/TciListener.cpp
    src/tci/TciTxSupervisorThread.h
    src/tci/TciTxSupervisorThread.cpp
    src/tci/TciTxBridge.h
    src/tci/TciTxBridge.cpp
    src/tci/TciTxStereoMode.h
    # COM-port features (#171-adjacent) — serial PTT input + Kenwood CAT
    # serial server.  See docs/architecture/com_port_design.md.
    # MCP server — Lyra's tools for an MCP client (Claude Code and others) on
    # 127.0.0.1, off by default; transmit only behind the MCP transmit guard.
    # See docs/architecture/mcp_server.md.
    src/mcp/McpTool.h
    src/mcp/McpTool.cpp
    src/mcp/McpHttp.h
    src/mcp/McpHttp.cpp
    src/mcp/McpProtocol.h
    src/mcp/McpProtocol.cpp
    src/mcp/McpTxGuard.h
    src/mcp/McpTxGuard.cpp
    src/mcp/McpServer.h
    src/mcp/McpServer.cpp
    src/mcp/McpCwTranscript.h
    src/mcp/McpCwTranscript.cpp
    src/mcp/McpEngine.h
    src/mcp/McpEngineCommon.cpp
    src/mcp/McpEngineInstall.cpp
    src/mcp/McpToolsRead.cpp
    src/mcp/McpToolsTuning.cpp
    src/mcp/McpToolsDsp.cpp
    src/mcp/McpToolsTransmit.cpp
    # TX/RX operator Profiles (Stage 0 — model/store/manager; UI wires
    # in next).  See docs/architecture/PROFILE_MODEL_STAGE0_DESIGN.md.
    src/profile/Profile.h
    src/profile/Profile.cpp
    src/profile/ProfileBindings.h
    src/profile/ProfileStore.h
    src/profile/ProfileStore.cpp
    src/profile/ProfileManager.h
    src/profile/ProfileManager.cpp
    src/profile/CompanionLauncher.h
    src/profile/CompanionLauncher.cpp
    src/appsstore.h
    src/appsstore.cpp
    # TX-rip Phase 1 step 1c-f — ps/ empty skeletons (Rule 10:
    # present from v0.2 but empty/inert; v0.3 PureSignal fills).
    # Populated in Phase 2 per docs/TX_ARCHITECTURAL_MAPPING.md §9.
    src/ps/CalcCffi.h
    src/ps/PsCalcThread.h
    src/ps/PsCalcThread.cpp
    src/ps/PsFsm.h
    src/ps/PsFsm.cpp
    src/ps/DdcMap.h
    src/ps/DdcMap.cpp
    src/iqstft.h
    src/iqstft.cpp
    src/capturedprofile.h
    src/capturedprofile.cpp
    src/noisereducer.h
    src/noisereducer.cpp
    src/panadapter_peakmath.h
    src/panadapter_peakmath.cpp
    src/wheel_steps.h
    src/vfo_style_migrate.h
    src/autoscale.h
    src/engine/TxRules.h
    src/engine/TxRules.cpp
    src/engine/TxController.h
    src/engine/TxController.cpp
    src/engine/EngineHost.h
    src/engine/EngineHost.cpp
    src/engine/EngineHostCore.cpp
    src/engine/EngineHostRadioLayer.cpp
    src/engine/EngineHostWiring.h
    src/engine/EngineHostWiringTx.cpp
    src/engine/EngineHostWiringModeFilter.cpp
    src/engine/EngineHostWiringProfiles.cpp
    src/engine/EngineHostWiringServices.cpp
    src/core/Signal.h
    src/core/Setting.h
    src/core/Setting.cpp
    src/core/SettingsStore.h
    src/core/SettingsStore.cpp
    src/core/QSettingsStore.h
    src/core/QSettingsStore.cpp
    src/engine/CalVoice.h
    src/engine/CalVoice.cpp
    src/engine/Lifecycle.h
    src/engine/Lifecycle.cpp
    src/engine/QuitOrder.h
    src/engine/CwSkim.h
    src/engine/CwSkim.cpp
    src/engine/SkimDxcc.h
    src/engine/SkimDxcc.cpp
    src/engine/ConnectionController.h
    src/engine/ConnectionController.cpp
    src/engine/RxControls.h
    src/engine/RxControls.cpp
    src/engine/RxControlsPort.h
    src/engine/RxControlsPort.cpp
    src/prefs.h
    src/prefs.cpp
    src/WaterfallIdController.h
    src/WaterfallIdController.cpp
    src/CwMacroModel.h
    src/CwMacroModel.cpp
    src/QsoTracker.h
    src/QsoTracker.cpp
    src/palettes.h
    src/palettes.cpp
    src/bands.h
    src/bands.cpp
    src/oc/OcControl.h
    src/oc/OcControl.cpp
    src/bandplan.h
    src/bandplan.cpp
    src/statusbus.h
    src/timesync.h
    src/timesync.cpp
    src/bandmemory.h
    src/bandmemory.cpp
    src/backup.h
    src/backup.cpp
    src/genslots.h
    src/genslots.cpp
    src/genslots_settings.h
    src/genslots_settings.cpp
    src/xvtr_math.h
    src/xvtrslots.h
    src/xvtrslots.cpp
    src/time_stations.h
    src/time_stations.cpp
    src/memorystore.h
    src/memorystore.cpp
    src/tci_server.h
    src/tci_server.cpp
    src/spotstore.h
    src/spotstore.cpp
    src/spothole_feeder.h
    src/spothole_feeder.cpp
    src/dxcluster_feeder.h
    src/dxcluster_feeder.cpp
    src/dxcc.h
    src/dxcc.cpp
    src/metermodel.h
    src/meter_styles.h
    src/metermodel.cpp
    # Tuner panel — native manual-ATU tuning memory (Tuner Reminder, built in).
    src/tunermemory.h
    src/tunermemory.cpp
    # #50 / #59 — parametric-EQ model (bridges dsp/ParamEq to EqPanel.qml).
    src/eqmodel.h
    src/eqmodel.cpp
    # #88 — speech-rack model (bridges dsp/SpeechProcessor to SpeechPanel.qml).
    src/speechmodel.h
    src/speechmodel.cpp
    # #51 — combinator model (bridges dsp/Combinator to CombinatorPanel.qml).
    src/combinatormodel.h
    src/combinatormodel.cpp
    # #52 — plate model (bridges dsp/Plate to PlatePanel.qml).
    src/platemodel.h
    src/platemodel.cpp
    src/usb_bcd.h
    src/usb_bcd.cpp
    src/help.h
    src/help.cpp
    src/helphint.h
    src/helphint.cpp
    src/logbuffer.h
    src/logbuffer.cpp
    src/engine/StartupSnapshot.h
    src/engine/StartupSnapshot.cpp
    src/grid.h
    src/grid.cpp
    src/wxmetar.h
    src/wxservice.h
    src/wxservice.cpp
    src/solarservice.h
    src/solarservice.cpp
    src/ncdxffollow.h
    src/ncdxffollow.cpp
    src/qrv/QrvProtocol.h
    src/qrv/QrvProtocol.cpp
    src/qrv/QrvClient.h
    src/qrv/QrvClient.cpp
)

# DXCC prefix→ISO table (pre-baked from cty.dat) for labelling TCI spots
# with their country, e.g. "US WE7CAT".  Loaded at ":/data/dxcc_prefix.csv".
qt_add_resources(lyra "lyra_data"
    PREFIX "/data"
    BASE "${CMAKE_CURRENT_SOURCE_DIR}/data"
    FILES
        data/dxcc_prefix.csv
)

target_link_libraries(lyra PRIVATE
    Qt6::Core
    Qt6::Gui
    # #158 DL-0 — vendored static PortAudio (full-duplex IVAC device
    # layer).  Carries its own PUBLIC include dir (portaudio.h) + the
    # Windows host-API system libs (winmm/ole32/uuid/setupapi) as
    # transitive static-link deps.
    portaudio
    # Deep CW neural CW decoder — ONNX Runtime (prebuilt CPU, MIT).
    onnxruntime
)

# TX-rip Phase 1 step 1c — put `src/` on the include path so the
# new namespace subdirs (src/wire/, src/wdsp/, src/dsp/, src/tx/,
# src/tci/, src/ps/) are reachable as `#include "wire/X.h"` etc.
# from anywhere in the tree.  Same-dir relative includes inside
# each subdir continue to work because CMake auto-adds the
# current source file's directory.
target_include_directories(lyra PRIVATE src)

# Single source of truth for the app version + release repo: the
# project(... VERSION ...) above flows to code as LYRA_VERSION, and the
# GitHub repo coordinates as LYRA_REPO_OWNER/LYRA_REPO_NAME.  The About
# dialog and the update checker both read these (no hardcoded strings).
# Settings / app-data identity.  A side-by-side test build can set
# -DLYRA_APP_NAME=<name> so it reads and writes its own settings domain
# and app-data folders and never touches the normal Lyra settings.
set(LYRA_APP_NAME "Lyra-cpp" CACHE STRING "Settings / app-data name")
target_compile_definitions(lyra PRIVATE
    LYRA_VERSION="${PROJECT_VERSION}"
    LYRA_VERSION_NAME="Jugum"
    LYRA_REPO_OWNER="N8SDR1"
    LYRA_REPO_NAME="Lyra-SDR-cpp"
    LYRA_APP_NAME="${LYRA_APP_NAME}"
)

# macOS wire-path and platform notes.
#   * BSD sockets and dlopen live in libSystem — nothing to link.
#   * The Win32 synchronisation primitives the ported ChannelMaster code
#     calls are mapped onto GCD dispatch semaphores (CoreFoundation) by
#     src/platform/win32_compat.h.
#   * MMCSS has no equivalent; the win32_compat.h and WDSP-shim stand-ins
#     raise the calling thread to QOS_CLASS_USER_INTERACTIVE instead
#     (libSystem — nothing to link).  src/platform/thread_priority.cpp's
#     Mach time-constraint helper is only for the software CW keyer.
#   * App Nap / idle sleep are held off while a radio streams by
#     src/platform/app_activity_mac.mm (NSProcessInfo, Foundation).
#   * src/platform/open_folder_mac.mm shows a folder in Finder (NSWorkspace,
#     AppKit).
#   * PortAudio's macOS host API is CoreAudio.
if(APPLE)
    # The verbatim-ported ChannelMaster sources carry MSVC's
    # `__declspec(align(16))` on their AAMix state (src/wire/AAMix.cpp).  Rewriting those to `alignas` would break the
    # line-for-line parity with upstream Thetis that the port depends on,
    # so enable clang's __declspec support instead.
    target_compile_options(lyra PRIVATE -fdeclspec)

    target_sources(lyra PRIVATE src/platform/app_activity_mac.mm
                                src/platform/open_folder.h
                                src/platform/open_folder_mac.mm)
    # HTTP client on NSURLSession (qt-free-engine 03), ARC.
    target_sources(lyra PRIVATE src/net/HttpClient.h src/net/HttpClient.mm
                                src/net/Ipv4.h src/net/Ipv4.cpp
                                src/net/UdpSocket.h src/net/UdpSocket.cpp
                                src/net/Resolve.h src/net/Resolve.mm
                                src/net/TcpSocket.h src/net/TcpSocket.cpp
                                src/net/WebSocket.h src/net/WebSocket.cpp)
    set_source_files_properties(src/net/HttpClient.mm
        PROPERTIES SKIP_AUTOMOC ON COMPILE_OPTIONS -fobjc-arc)

    # Obj-C++ facade that exposes HL2Stream / WdspEngine / MeterModel to the
    # SwiftUI Observatory UI.  Qt-signal lambdas capture self weakly, so it
    # builds with ARC (the app_activity_mac.mm above is manual retain/release).
    # LyraEngineFacadeConsole.mm is its Console category (native console reads
    # and calls) and LyraEngineFacadeControls.mm its Controls category (front
    # end, propagation, profiles, rack, NR-C, TX levels), built the same way.
    # LyraEngineFacadeSettings.mm is its Settings category (the native
    # Settings window); settings_relay.cpp is plain moc'd C++ it owns.
    # LyraEngineFacadeBandPlan.mm is its BandPlan category (band and class
    # edges, the transmit out-of-band advisory).
    # LyraEngineFacadePanels.mm is its Panels category (the native tool panels).
    target_sources(lyra PRIVATE
        src/bridge/LyraEngineFacade.mm
        src/bridge/LyraEngineFacadeConsole.mm
        src/bridge/LyraEngineFacadeControls.mm
        src/bridge/LyraEngineFacadeSettings.mm
        src/bridge/LyraEngineFacadeBandPlan.mm
        src/bridge/LyraEngineFacadeBandReplay.mm
        src/bridge/LyraEngineFacadePanels.mm
        src/bridge/panel_objects.cpp
        src/bridge/settings_relay.cpp
        src/bridge/settings_pages.cpp
        src/bridge/settings_page_utility.cpp
        src/bridge/settings_page_audio.cpp
        src/bridge/settings_page_recording.cpp
        src/bridge/settings_page_profiles.cpp
        src/bridge/settings_page_backup.cpp
        src/bridge/settings_page_mcp.cpp
        src/bridge/settings_page_network.cpp
        src/bridge/settings_page_tx.cpp
        src/bridge/settings_page_pagain.cpp
        src/bridge/settings_page_filters.cpp
        src/bridge/settings_page_hardware.cpp
        src/bridge/settings_page_glass.cpp)
    set_source_files_properties(
        src/bridge/LyraEngineFacade.mm
        src/bridge/LyraEngineFacadeConsole.mm
        src/bridge/LyraEngineFacadeControls.mm
        src/bridge/LyraEngineFacadeSettings.mm
        src/bridge/LyraEngineFacadeBandPlan.mm
        src/bridge/LyraEngineFacadeBandReplay.mm
        src/bridge/LyraEngineFacadePanels.mm
        PROPERTIES SKIP_AUTOMOC ON COMPILE_OPTIONS -fobjc-arc
    )

    # Observatory SwiftUI UI: the app's only UI (swift-only step 1b).
    # ARC for the same reason as the facade.
    target_sources(lyra PRIVATE src/bridge/ObservatoryWindow.mm)
    set_source_files_properties(
        src/bridge/ObservatoryWindow.mm
        PROPERTIES SKIP_AUTOMOC ON
            COMPILE_OPTIONS "-fobjc-arc"
            INCLUDE_DIRECTORIES "${CMAKE_BINARY_DIR}"
    )
    target_compile_definitions(lyra PRIVATE LYRA_OBSERVATORY=1)

    # --- Swift compilation (Observatory module) --------------------------
    # CMake's native Swift support cannot mix C++/Obj-C++ and Swift in one
    # target, so we shell out to swiftc and link the resulting object file.

    # Discover the macOS SDK for swiftc -sdk.
    execute_process(
        COMMAND xcrun --show-sdk-path
        OUTPUT_VARIABLE OBSERVATORY_SDK_PATH
        OUTPUT_STRIP_TRAILING_WHITESPACE
    )

    # Collect every Observatory Swift source (excluding Tests and Package.swift).
    # Adding new .swift files requires re-running cmake configure (not just build).
    file(GLOB OBSERVATORY_SWIFT_BRIDGE   Observatory/Bridge/*.swift)
    file(GLOB OBSERVATORY_SWIFT_THEME    Observatory/Theme/*.swift)
    file(GLOB OBSERVATORY_SWIFT_CONTROLS Observatory/Controls/*.swift)
    file(GLOB OBSERVATORY_SWIFT_VISUALIZATION Observatory/Visualization/*.swift)
    file(GLOB OBSERVATORY_SWIFT_METAL    Observatory/Visualization/Metal/*.swift)
    file(GLOB OBSERVATORY_SWIFT_BACKEND  Observatory/Backend/*.swift)
    file(GLOB OBSERVATORY_SWIFT_CONSOLE  Observatory/Console/*.swift)
    file(GLOB OBSERVATORY_SWIFT_SETTINGS Observatory/Settings/*.swift)
    file(GLOB OBSERVATORY_SWIFT_PANELS   Observatory/Panels/*.swift)
    # The logbook: LoggerCore is pure Swift, LoggerUI its panels and Lyra adapters.
    file(GLOB_RECURSE OBSERVATORY_SWIFT_LOGGER
        Observatory/LoggerCore/*.swift Observatory/LoggerUI/*.swift)
    set(OBSERVATORY_SWIFT_SOURCES
        ${OBSERVATORY_SWIFT_BRIDGE}
        ${OBSERVATORY_SWIFT_THEME}
        ${OBSERVATORY_SWIFT_CONTROLS}
        ${OBSERVATORY_SWIFT_VISUALIZATION}
        ${OBSERVATORY_SWIFT_METAL}
        ${OBSERVATORY_SWIFT_BACKEND}
        ${OBSERVATORY_SWIFT_CONSOLE}
        ${OBSERVATORY_SWIFT_SETTINGS}
        ${OBSERVATORY_SWIFT_PANELS}
        ${OBSERVATORY_SWIFT_LOGGER}
        Observatory/ObservatoryApp.swift
        src/bridge/ObservatoryHost.swift
    )

    add_custom_command(
        OUTPUT ${CMAKE_BINARY_DIR}/libObservatory.a
               ${CMAKE_BINARY_DIR}/Observatory.swiftmodule
               ${CMAKE_BINARY_DIR}/Observatory-Swift.h
        COMMAND swiftc
            ${OBSERVATORY_SWIFT_SOURCES}
            -module-name Observatory
            -emit-module -emit-module-path ${CMAKE_BINARY_DIR}/Observatory.swiftmodule
            -emit-objc-header -emit-objc-header-path ${CMAKE_BINARY_DIR}/Observatory-Swift.h
            -import-objc-header ${CMAKE_SOURCE_DIR}/src/bridge/Observatory-Bridging-Header.h
            -target arm64-apple-macos14.0
            -sdk ${OBSERVATORY_SDK_PATH}
            -D LYRA_BRIDGE
            -swift-version 6
            # Optimised (swiftc defaults to -Onone): the console's per-frame Metal and
            # terrain work runs on the main thread and was ~70x slower unoptimised.
            -O -wmo
            -emit-library -static
            -o ${CMAKE_BINARY_DIR}/libObservatory.a
            -Xcc -I${CMAKE_SOURCE_DIR}/src/bridge
        DEPENDS ${OBSERVATORY_SWIFT_SOURCES}
            ${CMAKE_SOURCE_DIR}/src/bridge/Observatory-Bridging-Header.h
            ${CMAKE_SOURCE_DIR}/src/bridge/LyraEngineFacade.h
            ${CMAKE_SOURCE_DIR}/src/bridge/LyraEngineFacadeSettings.h
            ${CMAKE_SOURCE_DIR}/src/bridge/LyraEngineFacadeBandPlan.h
            ${CMAKE_SOURCE_DIR}/src/bridge/LyraEngineFacadeBandReplay.h
        WORKING_DIRECTORY ${CMAKE_SOURCE_DIR}
        COMMENT "Compiling Observatory Swift module"
    )
    add_custom_target(observatory_swift DEPENDS ${CMAKE_BINARY_DIR}/libObservatory.a)
    add_dependencies(lyra observatory_swift)

    # Link the Swift static library and required frameworks.
    # Observation is a Swift runtime library, not a standalone framework.
    # We must add the SDK's usr/lib/swift to the library search path so the
    # linker resolves libswiftObservation, libswiftCore, etc.
    target_link_libraries(lyra PRIVATE
        ${CMAKE_BINARY_DIR}/libObservatory.a
        "-framework SwiftUI"
        "-framework Metal"
        "-framework MetalKit"
        "-L${OBSERVATORY_SDK_PATH}/usr/lib/swift"
        "-lswiftObservation"
        "-L/usr/lib/swift"
        "-lswiftCore"
    )
    # Ensure ObservatoryWindow.mm can find the generated Observatory-Swift.h.
    target_include_directories(lyra PRIVATE ${CMAKE_BINARY_DIR})

    find_library(FOUNDATION_LIBRARY      Foundation     REQUIRED)
    find_library(CORE_FOUNDATION_LIBRARY CoreFoundation REQUIRED)
    find_library(CORE_AUDIO_LIBRARY      CoreAudio      REQUIRED)
    find_library(AUDIO_TOOLBOX_LIBRARY   AudioToolbox   REQUIRED)
    find_library(AUDIO_UNIT_LIBRARY      AudioUnit      REQUIRED)
    find_library(APPKIT_LIBRARY          AppKit         REQUIRED)   # NSWorkspace (open_folder)
    find_library(CORE_TEXT_LIBRARY       CoreText       REQUIRED)   # Waterfall ID raster
    find_library(CORE_GRAPHICS_LIBRARY   CoreGraphics   REQUIRED)
    find_library(AVFOUNDATION_LIBRARY    AVFoundation   REQUIRED)   # microphone permission
    target_link_libraries(lyra PRIVATE
        ${FOUNDATION_LIBRARY}
        ${CORE_FOUNDATION_LIBRARY}
        ${CORE_AUDIO_LIBRARY}
        ${AUDIO_TOOLBOX_LIBRARY}
        ${AUDIO_UNIT_LIBRARY}
        ${APPKIT_LIBRARY}
        ${CORE_TEXT_LIBRARY}
        ${CORE_GRAPHICS_LIBRARY}
        ${AVFOUNDATION_LIBRARY}
    )
endif()

# macOS: stage libwdsp.dylib next to the executable in the same _native/
# layout WdspNative::load() expects.  The dylib is produced out-of-band by
# tools/build_wdsp_macos.sh (it fetches and builds upstream WDSP); this
# only copies it, and warns rather than failing the build if it is absent
# so the app still links and can report the problem at runtime.
if(APPLE)
    set(LYRA_WDSP_DYLIB "${CMAKE_CURRENT_BINARY_DIR}/_native/libwdsp.dylib")
    set(LYRA_WDSP_STAMP "${CMAKE_CURRENT_BINARY_DIR}/wdsp_staged.stamp")

    # A POST_BUILD step on `lyra` would only re-run when lyra itself
    # relinks — so rebuilding ONLY the engine (tools/build_wdsp_macos.sh)
    # would leave a stale copy inside the bundle, and the app would keep
    # loading the old DSP.  Depending on the dylib explicitly makes the
    # staging re-run whenever the engine changes.
    add_custom_command(
        OUTPUT "${LYRA_WDSP_STAMP}"
        COMMAND ${CMAKE_COMMAND} -E make_directory
            "$<TARGET_FILE_DIR:lyra>/_native"
        COMMAND ${CMAKE_COMMAND}
            -DSOURCE_DYLIB=${LYRA_WDSP_DYLIB}
            -DDEST_DIR=$<TARGET_FILE_DIR:lyra>/_native
            -P "${CMAKE_CURRENT_SOURCE_DIR}/cmake/StageWdspDylib.cmake"
        COMMAND ${CMAKE_COMMAND} -E touch "${LYRA_WDSP_STAMP}"
        # DEPENDS on the dylib is what makes this correct.  The file may
        # not exist yet (engine not built); CMake tolerates a missing
        # dependency here and StageWdspDylib.cmake warns rather than fails.
        DEPENDS "${LYRA_WDSP_DYLIB}" lyra
        COMMENT "Staging libwdsp.dylib into _native/"
        VERBATIM)

    add_custom_target(lyra_stage_wdsp ALL DEPENDS "${LYRA_WDSP_STAMP}")

    # Optional stable code signature.  The linker ad-hoc signs the bundle,
    # and macOS keys the microphone (and local-network) permission of an
    # ad-hoc app to its exact code hash, so every rebuild is a "new" app:
    # the next launch blocks opening a mic VAC input until the operator
    # clicks Allow on a fresh prompt.  Signing with a certificate gives a
    # designated requirement that survives rebuilds, so the grant sticks.
    # Set e.g. -DLYRA_CODESIGN_IDENTITY="Apple Development: Name (TEAMID)".
    # Runs after lyra_stage_wdsp, which writes into the bundle after link.
    set(LYRA_CODESIGN_IDENTITY "" CACHE STRING
        "codesign identity for lyra.app (empty = keep the linker's ad-hoc signature)")
    if(LYRA_CODESIGN_IDENTITY)
        add_custom_target(lyra_codesign ALL
            COMMAND codesign --force --deep --sign "${LYRA_CODESIGN_IDENTITY}"
                "$<TARGET_BUNDLE_DIR:lyra>"
            COMMENT "Signing lyra.app with ${LYRA_CODESIGN_IDENTITY}"
            VERBATIM)
        add_dependencies(lyra_codesign lyra lyra_stage_wdsp)
    endif()
endif()

# Deep CW neural CW decoder — copy the model into the build's models/
# folder.  The model (e04, AGPL-3.0-only) is in third_party/deepcw.  To use
# another one, point LYRA_DEEPCW_MODEL_DIR at a deepcw-engine checkout
# (model.onnx + model.onnx.json) or any folder holding deepcw.onnx +
# deepcw.onnx.json.  Either way it lands as deepcw.onnx/.json, with the
# folder's LICENSE beside it.  Set it to "" and the copy is skipped
# and Deep CW looks in the per-user models folder at runtime instead
# (classic decoder unaffected).
#
# macOS: the model goes in Contents/Resources/models, NOT beside the exe —
# codesign treats every file under Contents/MacOS as nested code and refuses
# to sign the bundle around a data file there ("code object is not signed at
# all").  WdspEngine looks in Resources/models first on macOS.
set(LYRA_DEEPCW_MODEL_DIR "${CMAKE_CURRENT_SOURCE_DIR}/third_party/deepcw" CACHE PATH
    "Folder with the Deep CW model (model.onnx or deepcw.onnx, plus its .json)")
if(APPLE)
    set(LYRA_MODELS_DIR "$<TARGET_BUNDLE_CONTENT_DIR:lyra>/Resources/models")
else()
    set(LYRA_MODELS_DIR "$<TARGET_FILE_DIR:lyra>/models")
endif()
set(LYRA_DEEPCW_ONNX "")
if(LYRA_DEEPCW_MODEL_DIR)
    foreach(stem deepcw model)
        if(NOT LYRA_DEEPCW_ONNX
           AND EXISTS "${LYRA_DEEPCW_MODEL_DIR}/${stem}.onnx"
           AND EXISTS "${LYRA_DEEPCW_MODEL_DIR}/${stem}.onnx.json")
            set(LYRA_DEEPCW_ONNX "${LYRA_DEEPCW_MODEL_DIR}/${stem}.onnx")
        endif()
    endforeach()
    if(NOT LYRA_DEEPCW_ONNX)
        message(FATAL_ERROR "LYRA_DEEPCW_MODEL_DIR=${LYRA_DEEPCW_MODEL_DIR} holds "
                            "neither model.onnx(.json) nor deepcw.onnx(.json).")
    endif()
endif()
# The model's license travels with it into the app.
set(LYRA_DEEPCW_LICENSE "")
if(LYRA_DEEPCW_ONNX AND EXISTS "${LYRA_DEEPCW_MODEL_DIR}/LICENSE")
    set(LYRA_DEEPCW_LICENSE "${LYRA_DEEPCW_MODEL_DIR}/LICENSE")
endif()
if(LYRA_DEEPCW_ONNX)
    message(STATUS "Deep CW model: ${LYRA_DEEPCW_ONNX}")
    add_custom_command(TARGET lyra POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E make_directory "${LYRA_MODELS_DIR}"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "${LYRA_DEEPCW_ONNX}" "${LYRA_MODELS_DIR}/deepcw.onnx"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "${LYRA_DEEPCW_ONNX}.json" "${LYRA_MODELS_DIR}/deepcw.onnx.json"
        COMMENT "Bundling Deep CW model into models/"
        VERBATIM)
    if(LYRA_DEEPCW_LICENSE)
        add_custom_command(TARGET lyra POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E copy_if_different
                "${LYRA_DEEPCW_LICENSE}" "${LYRA_MODELS_DIR}/deepcw-LICENSE.txt"
            VERBATIM)
    endif()
else()
    message(STATUS "Deep CW model not bundled (LYRA_DEEPCW_MODEL_DIR is empty); "
                   "Lyra will look in the per-user models folder at runtime.")
endif()

# macOS: build a real .app bundle rather than a bare executable.
#
# Beyond being the platform convention (Dock icon, Info.plist, Finder
# double-click, codesigning surface), this is also REQUIRED here: the QML
# module URI is "Lyra", so qt_add_qml_module creates a `Lyra/` directory
# in the build tree.  macOS filesystems are case-insensitive by default,
# so a bare executable named `lyra` collides with that directory and the
# link fails with "Is a directory".  A bundle puts the binary at
# lyra.app/Contents/MacOS/lyra, out of the collision.
if(APPLE)
    set_target_properties(lyra PROPERTIES
        MACOSX_BUNDLE TRUE
        MACOSX_BUNDLE_BUNDLE_NAME        "Lyra Mac Edition"
        MACOSX_BUNDLE_BUNDLE_VERSION     "${PROJECT_VERSION}"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
        MACOSX_BUNDLE_GUI_IDENTIFIER     "com.n8sdr1.lyra"
        MACOSX_BUNDLE_COPYRIGHT          "Copyright © 2026 Rick Langford (N8SDR) and Lyra contributors. GPL v3 or later."
        MACOSX_BUNDLE_ICON_FILE          "lyra.icns"
        # The HL2 is reached over the LAN; declaring this keeps the
        # local-network permission prompt attributable to Lyra.
        MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/cmake/MacOSXBundleInfo.plist.in"

        # Resolve inside the bundle FIRST.  Without this the only rpath is the
        # Qt prefix CMake links against (/opt/homebrew/opt/qt/lib), and after
        # macdeployqt stages Qt into Contents/Frameworks the bundled plugins
        # and QML modules — which reference Qt as @rpath/QtCore.framework/... —
        # still resolve to the Homebrew copy.  Qt then loads TWICE, registering
        # duplicate Objective-C classes ("may cause spurious casting failures
        # and mysterious crashes"), and the app dies on launch.
        #
        # A shipping reference for the target state: deskHPSDR.app carries
        # exactly one LC_RPATH, @executable_path/../Frameworks/, and zero
        # absolute Homebrew references.  tools/package_macos.sh asserts both.
        BUILD_RPATH   "@executable_path/../Frameworks"
        INSTALL_RPATH "@executable_path/../Frameworks"
    )

    # Copy the .icns into the bundle's Resources so Finder/Dock show it.
    set(LYRA_ICNS "${CMAKE_CURRENT_SOURCE_DIR}/src/assets/logo/lyra.icns")
    set_source_files_properties(${LYRA_ICNS} PROPERTIES
        MACOSX_PACKAGE_LOCATION "Resources")
    target_sources(lyra PRIVATE ${LYRA_ICNS})

    # The logger's reference data (country file, counties, FFMA grids, known
    # calls), read at runtime from Contents/Resources/Logger.
    file(GLOB LYRA_LOGGER_DATA CONFIGURE_DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/Observatory/LoggerCore/Resources/*")
    set_source_files_properties(${LYRA_LOGGER_DATA} PROPERTIES
        HEADER_FILE_ONLY TRUE
        MACOSX_PACKAGE_LOCATION "Resources/Logger")
    target_sources(lyra PRIVATE ${LYRA_LOGGER_DATA})
endif()

# Install / deploy hint (used later by windeployqt to bundle Qt DLLs
# next to the .exe so the binary runs outside Qt Creator / VS).
install(TARGETS lyra
    BUNDLE  DESTINATION .
    RUNTIME DESTINATION .
)

# Lyra Glass: a second app on the same engine, with glass cards instead of the console window.
option(LYRA_GLASS "Also build Lyra Glass.app (needs macOS 26 or later)" OFF)
if(APPLE AND LYRA_GLASS)
    include(cmake/LyraGlass.cmake)
endif()

# --- Unit tests -----------------------------------------------------
# Behavioural test for the Stage-0 profile engine (Profile / ProfileStore
# / ProfileManager).  EXCLUDE_FROM_ALL so the normal `lyra` build is
# untouched; built+run on demand via _build_test_profile.bat (which does
# `cmake --build build --target test_profile`).  Qt Core only — the
# profile units need QObject/QSettings/QJson + moc, so the Qt-free
# scratch-bat pattern won't fit; CMAKE_AUTOMOC (set above) handles the
# ProfileManager Q_OBJECT.
add_executable(test_profile EXCLUDE_FROM_ALL
    scratch/test_profile.cpp
    src/profile/Profile.h
    src/profile/Profile.cpp
    src/profile/ProfileBindings.h
    src/profile/ProfileStore.h
    src/profile/ProfileStore.cpp
    src/profile/ProfileManager.h
    src/profile/ProfileManager.cpp
)
target_include_directories(test_profile PRIVATE src)
target_link_libraries(test_profile PRIVATE Qt6::Core)

# P1 byte+fixed-gain vs P2 byte-only (unity IQ) TX drive split.
add_executable(test_tx_drive_split EXCLUDE_FROM_ALL
    scratch/test_tx_drive_split.cpp
)
target_include_directories(test_tx_drive_split PRIVATE src)

add_executable(test_ps_att_hunt EXCLUDE_FROM_ALL
    scratch/test_ps_att_hunt.cpp
)
target_include_directories(test_ps_att_hunt PRIVATE src)

add_executable(test_puresignal_ddc_map EXCLUDE_FROM_ALL
    scratch/test_puresignal_ddc_map.cpp
    src/ps/DdcMap.cpp
)
target_include_directories(test_puresignal_ddc_map PRIVATE src)
target_link_libraries(test_puresignal_ddc_map PRIVATE Qt6::Core)

add_executable(test_p2_ctune EXCLUDE_FROM_ALL
    scratch/test_p2_ctune.cpp
)
target_include_directories(test_p2_ctune PRIVATE src)
target_link_libraries(test_p2_ctune PRIVATE Qt6::Core)

# P2 Phase B — Saturn / ANAN G2 control-plane session bench test.
# EXCLUDE_FROM_ALL; `cmake --build build --target test_p2_session`.
# Console tool: opens a P2 session (general + HP run=1), prints the
# radio's 60-byte status stream, tears down with run=0.  Needs a live
# Saturn on the LAN — this is the operator bench gate for Phase B.
add_executable(test_p2_session EXCLUDE_FROM_ALL
    scratch/test_p2_session.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp
    src/net/UdpSocket.h src/net/UdpSocket.cpp
    src/wire/P2Session.h
    src/wire/P2Session.cpp
    src/wire/P2TxSafety.h
    src/wire/P2TxSafety.cpp
    src/wire/P2TxPackets.h
    src/wire/P2TxPackets.cpp
    src/wire/P2TxFifo.h
    src/wire/P2TxFifo.cpp
    src/wire/P2TxPump.h
    src/wire/P2TxPump.cpp
    src/wire/P2TxWriter.h
    src/wire/P2TxWriter.cpp
    src/wire/P2NativeUdp.h
    src/wire/P2NativeUdp.cpp
)
target_include_directories(test_p2_session PRIVATE src)
target_link_libraries(test_p2_session PRIVATE Qt6::Core)

# G2 hardware-profile golden packets: model selection, Alex input/filter/
# antenna words, DDC ADC source and HP ADC attenuation bytes.
add_executable(test_p2_g2_profile EXCLUDE_FROM_ALL
    scratch/test_p2_g2_profile.cpp
    src/wire/P2Session.h
    src/wire/P2Session.cpp
    src/wire/P2TxSafety.h
    src/wire/P2TxSafety.cpp
    src/wire/P2TxPackets.h
    src/wire/P2TxPackets.cpp
    src/wire/P2TxFifo.h
    src/wire/P2TxFifo.cpp
    src/wire/P2TxPump.h
    src/wire/P2TxPump.cpp
    src/wire/P2TxWriter.h
    src/wire/P2TxWriter.cpp
    src/wire/P2NativeUdp.h
    src/wire/P2NativeUdp.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp
    src/net/UdpSocket.h src/net/UdpSocket.cpp
    scratch/p2_tx_cmaster_test_stubs.cpp
)
target_include_directories(test_p2_g2_profile PRIVATE src)
target_link_libraries(test_p2_g2_profile PRIVATE Qt6::Core)

# P2 TX Phase A: safety prerequisites plus byte-for-byte DUC-specific and
# 240-sample TX-IQ packet encoders. Pure/inert: no UDP send or radio keying.
add_executable(test_p2_tx_packets EXCLUDE_FROM_ALL
    scratch/test_p2_tx_packets.cpp
    src/wire/P2Session.h
    src/wire/P2Session.cpp
    src/wire/P2TxSafety.h
    src/wire/P2TxSafety.cpp
    src/wire/P2TxPackets.h
    src/wire/P2TxPackets.cpp
    src/wire/P2TxFifo.h
    src/wire/P2TxFifo.cpp
    src/wire/P2TxPump.h
    src/wire/P2TxPump.cpp
    src/wire/P2TxWriter.h
    src/wire/P2TxWriter.cpp
    src/wire/P2NativeUdp.h
    src/wire/P2NativeUdp.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp
    src/net/UdpSocket.h src/net/UdpSocket.cpp
    scratch/p2_tx_cmaster_test_stubs.cpp
)
target_include_directories(test_p2_tx_packets PRIVATE src)
target_link_libraries(test_p2_tx_packets PRIVATE Qt6::Core)

# Diversity D2+D3: packet overlay only. No WDSP, no UI, no socket.
add_executable(test_div_overlay EXCLUDE_FROM_ALL
    scratch/test_div_overlay.cpp
    src/wire/P2Session.h
    src/wire/P2Session.cpp
    src/wire/P2TxSafety.h
    src/wire/P2TxSafety.cpp
    src/wire/P2TxPackets.h
    src/wire/P2TxPackets.cpp
    src/wire/P2TxFifo.h
    src/wire/P2TxFifo.cpp
    src/wire/P2TxPump.h
    src/wire/P2TxPump.cpp
    src/wire/P2TxWriter.h
    src/wire/P2TxWriter.cpp
    src/wire/P2NativeUdp.h
    src/wire/P2NativeUdp.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp
    src/net/UdpSocket.h src/net/UdpSocket.cpp
    scratch/p2_tx_cmaster_test_stubs.cpp
)
target_include_directories(test_div_overlay PRIVATE src)
target_link_libraries(test_div_overlay PRIVATE Qt6::Core)

# #199 OC Control Stage 1 — pure compute() + change-gate unit test.
# EXCLUDE_FROM_ALL; `cmake --build build --target test_oc_control`.  Links
# OcControl (Q_OBJECT, AUTOMOC) + bands.cpp (amateurBands() band count) +
# Qt6::Core.  Wire-inert — no HL2Stream, no event loop.
add_executable(test_oc_control EXCLUDE_FROM_ALL
    scratch/test_oc_control.cpp
    src/oc/OcControl.h
    src/oc/OcControl.cpp
    src/bands.h
    src/bands.cpp
)
target_include_directories(test_oc_control PRIVATE src)
target_link_libraries(test_oc_control PRIVATE Qt6::Core)

# HL2 I/O board sequencer — frame-level harness (plan §5): module-level
# driver plus the real write_main_loop_hl2.  EXCLUDE_FROM_ALL.
add_executable(test_hl2_ioboard_frames EXCLUDE_FROM_ALL
    scratch/test_hl2_ioboard_frames.cpp
    scratch/hl2_ioboard_test_stubs.cpp
    src/wire/Hl2IoBoard.h
    src/wire/Hl2IoBoard.cpp
    src/wire/FrameComposer.h
    src/wire/FrameComposer.cpp
    src/wire/RbpFilter.h
    src/wire/RbpFilter.cpp
)
target_include_directories(test_hl2_ioboard_frames PRIVATE src)
target_link_libraries(test_hl2_ioboard_frames PRIVATE Qt6::Core)
set_target_properties(test_hl2_ioboard_frames PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)

# HL2 I/O board — every input-change path publishes the snapshot, and only
# HL2Stream::publishIoboardState writes it (plan §5 publish_paths_static).
#   ctest --test-dir build -R hl2_ioboard_publish_paths_static
enable_testing()
add_test(NAME hl2_ioboard_publish_paths_static
         COMMAND ${CMAKE_COMMAND} -DSRC=${CMAKE_SOURCE_DIR}/src
                 -P ${CMAKE_SOURCE_DIR}/scratch/hl2_ioboard_publish_paths.cmake)

# OC SWL rows — the broadcast J16 rows are stamped only by the explicit
# N2ADR accessory pick, never by the first-run / rig-switch default, and
# their TX seed is 0.  Static body scan of hl2_stream.cpp + OcControl.cpp.
#   ctest --test-dir build -R oc_swl_seed_paths_static
add_test(NAME oc_swl_seed_paths_static
         COMMAND ${CMAKE_COMMAND} -DSRC=${CMAKE_SOURCE_DIR}/src
                 -P ${CMAKE_SOURCE_DIR}/scratch/oc_swl_seed_paths.cmake)

# RX1 mode startup seed — the saved RX1 mode reaches WdspEngine before
# openRx1(), so the channel and the TX seed never start in the engine's
# default USB while the console shows another mode (the hybrid build never
# loads the QML Binding that used to do this).  Static body scan of
# engine/EngineHostRadioLayer.cpp.
#   ctest --test-dir build -R rx1_mode_startup_seed_static
add_test(NAME rx1_mode_startup_seed_static
         COMMAND ${CMAKE_COMMAND} -DSRC=${CMAKE_SOURCE_DIR}/src
                 -P ${CMAKE_SOURCE_DIR}/scratch/rx1_mode_startup_seed.cmake)

# RX1 channel-open log line — "[wdsp] channel 0 opened (...)" reports the
# live rates, mode, passband and AGC instead of the first-light literals it
# once hard-coded.  Static body scan of wdsp_engine.cpp.
#   ctest --test-dir build -R rx1_open_log_line_static
add_test(NAME rx1_open_log_line_static
         COMMAND ${CMAKE_COMMAND} -DSRC=${CMAKE_SOURCE_DIR}/src
                 -P ${CMAKE_SOURCE_DIR}/scratch/rx1_open_log_line.cmake)

# No raw MOX selector in the facade or Swift layer — keying goes through the
# TX safety path, so the names setMox, requestMox*, setTuneEnabled and
# setTwoToneEnabled (name bans, not call-syntax bans) must not appear under
# src/bridge or Observatory.  Static scan of those trees.
#   ctest --test-dir build -R tx_no_raw_mox_static
add_test(NAME tx_no_raw_mox_static
         COMMAND ${CMAKE_COMMAND} -DROOT=${CMAKE_SOURCE_DIR}
                 -P ${CMAKE_SOURCE_DIR}/scratch/tx_no_raw_mox.cmake)

# Stopping the stream mid-over — the wire unkeys before the mic gets TX back.
#   ctest --test-dir build -R close_unkeys_wire_first_static
add_test(NAME close_unkeys_wire_first_static
         COMMAND ${CMAKE_COMMAND} -DSRC=${CMAKE_SOURCE_DIR}/src
                 -P ${CMAKE_SOURCE_DIR}/scratch/close_unkeys_wire_first.cmake)

# With TX off the KEY jack is silent only because the PA is held off, so the hold
# goes out before the radio's CW keyer is armed.
#   ctest --test-dir build -R 'pa_hold_before_keying_static|first_control_frames'
add_test(NAME pa_hold_before_keying_static
         COMMAND ${CMAKE_COMMAND} -DSRC=${CMAKE_SOURCE_DIR}/src
                 -P ${CMAKE_SOURCE_DIR}/scratch/pa_hold_before_keying.cmake)
add_executable(test_first_control_frames
    scratch/test_first_control_frames.cpp
    scratch/hl2_ioboard_test_stubs.cpp
    src/wire/Hl2IoBoard.h
    src/wire/Hl2IoBoard.cpp
    src/wire/FrameComposer.h
    src/wire/FrameComposer.cpp
    src/wire/RbpFilter.h
    src/wire/RbpFilter.cpp
)
target_include_directories(test_first_control_frames PRIVATE src)
target_link_libraries(test_first_control_frames PRIVATE Qt6::Core)
set_target_properties(test_first_control_frames PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME first_control_frames COMMAND test_first_control_frames)

# Transmit-audio hooks — every SendpTx* seam in wire/CMaster.h is connected
# (an unconnected one is skipped silently: no MON, no transmit terrain).
#   ctest --test-dir build -R tx_audio_hooks_registered_static
add_test(NAME tx_audio_hooks_registered_static
         COMMAND ${CMAKE_COMMAND} -DSRC=${CMAKE_SOURCE_DIR}/src
                 -P ${CMAKE_SOURCE_DIR}/scratch/tx_audio_hooks_registered.cmake)

# Startup snapshot lines — "[txsafety]" and "[compose]" are built once in
# EngineHost::start after the profile apply, the formatter reads no settings
# and ignores the locale, and the keys keep their frozen order.  Static scan
# of main.cpp + engine/EngineHost.cpp + engine/StartupSnapshot.cpp.
#   ctest --test-dir build -R startup_snapshot_static
add_test(NAME startup_snapshot_static
         COMMAND ${CMAKE_COMMAND} -DSRC=${CMAKE_SOURCE_DIR}/src
                 -P ${CMAKE_SOURCE_DIR}/scratch/startup_snapshot.cmake)

# Composition parity — every class main.cpp, src/engine and (while it is
# built) the MainWindow constructor and its builders construct is listed in
# docs/architecture/composition_parity.txt as KEEP/DROP/UI/ALLOW, every KEEP
# class is still built, no dropped or UI class is built in src/engine, the TX
# anchors and counts hold, and the composition root and the TX rack exist
# before the startup profile apply.  Phase 1 edits the list on purpose.
#   ctest --test-dir build -R composition_parity_static
add_test(NAME composition_parity_static
         COMMAND ${CMAKE_COMMAND} -DROOT=${CMAKE_SOURCE_DIR}
                 -P ${CMAKE_SOURCE_DIR}/scratch/composition_parity.cmake)

# src/engine and src/mcp have no Qt Widgets and no QML (no QWidget, QDialog,
# QMessageBox, QFileDialog, QApplication, QSystemTrayIcon, QAction, QMenu,
# QQuick, QQml or <QtWidgets>), so EngineHost and the MCP server it builds can
# run with no Qt window.  Static scan of src/{engine,mcp}/**/*.{h,cpp,mm}.
#   ctest --test-dir build -R engine_no_widgets_static
add_test(NAME engine_no_widgets_static
         COMMAND ${CMAKE_COMMAND} -DROOT=${CMAKE_SOURCE_DIR}
                 -P ${CMAKE_SOURCE_DIR}/scratch/engine_no_widgets.cmake)

# Quit order — main.cpp connects aboutToQuit once, to EngineHost::stop(); the
# host-services step stops the services before clearing the TX callbacks; and
# src/engine never connects to aboutToQuit itself.  Static scan of main.cpp +
# src/engine.  The order itself is the lifecycle unit test's.
#   ctest --test-dir build -R quit_order_static
add_test(NAME quit_order_static
         COMMAND ${CMAKE_COMMAND} -DROOT=${CMAKE_SOURCE_DIR}
                 -P ${CMAKE_SOURCE_DIR}/scratch/quit_order.cmake)

# The Swift console build compiles no source that includes mainwindow.h
# (swift-only step 1a.5c; the Qt UI build still does until step 1b).  Static
# scan of the lyra target's own source list.
#   ctest --test-dir build -R mainwindow_include_static
add_test(NAME mainwindow_include_static
         COMMAND ${CMAKE_COMMAND} -DROOT=${CMAKE_SOURCE_DIR}
                 "-DSOURCES=$<JOIN:$<TARGET_PROPERTY:lyra,SOURCES>,|>"
                 -P ${CMAKE_SOURCE_DIR}/scratch/mainwindow_include.cmake)

# CMakeLists.txt brings in no Qt UI module (Widgets, Quick, QML, ShaderTools):
# swift-only Phase 4.  Static scan of the find_package and Qt6:: links.
#   ctest --test-dir build -R no_qt_ui_modules_static
add_test(NAME no_qt_ui_modules_static
         COMMAND ${CMAKE_COMMAND} -DROOT=${CMAKE_SOURCE_DIR}
                 -P ${CMAKE_SOURCE_DIR}/scratch/no_qt_ui_modules.cmake)

# The lyra target compiles no source that includes a Qt Quick or QML header
# (swift-only step 1b).  Static scan of the lyra target's own source list.
#   ctest --test-dir build -R no_qt_quick_static
add_test(NAME no_qt_quick_static
         COMMAND ${CMAKE_COMMAND} -DROOT=${CMAKE_SOURCE_DIR}
                 "-DSOURCES=$<JOIN:$<TARGET_PROPERTY:lyra,SOURCES>,|>"
                 -P ${CMAKE_SOURCE_DIR}/scratch/no_qt_quick.cmake)

# The lyra target compiles no source that includes a Qt Gui header, bar
# <QGuiApplication> in main.cpp (qt-free-engine ticket 02).  The banned names
# come from Qt Gui's own include dir.
#   ctest --test-dir build -R no_qt_gui_headers_static
add_test(NAME no_qt_gui_headers_static
         COMMAND ${CMAKE_COMMAND} -DROOT=${CMAKE_SOURCE_DIR}
                 "-DSOURCES=$<JOIN:$<TARGET_PROPERTY:lyra,SOURCES>,|>"
                 -DGUI_HEADERS=${Qt6Gui_DIR}/../../QtGui.framework/Headers
                 -P ${CMAKE_SOURCE_DIR}/scratch/no_qt_gui_headers.cmake)

# Startup snapshot formatter — golden "[txsafety]" / "[compose]" strings,
# including a German default locale.  Qt Core only; built with the app (not
# EXCLUDE_FROM_ALL) so ctest always has it.
#   ctest --test-dir build -R '^startup_snapshot$'
add_executable(test_startup_snapshot
    scratch/test_startup_snapshot.cpp
    src/engine/StartupSnapshot.cpp
)
target_include_directories(test_startup_snapshot PRIVATE src)
target_link_libraries(test_startup_snapshot PRIVATE Qt6::Core)
set_target_properties(test_startup_snapshot PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME startup_snapshot COMMAND test_startup_snapshot)

# RxControls (src/engine/RxControls.h) — the sample-rate, band-recall,
# zero-beat and CW-decoder logic re-hosted from QML makes the same engine
# calls, in the same order, as the QML it replaces.  Fake port; Qt Core only.
#   ctest --test-dir build -R '^rx_controls$'
add_executable(test_rx_controls
    scratch/test_rx_controls.cpp
    src/engine/RxControls.cpp
)
target_include_directories(test_rx_controls PRIVATE src)
target_link_libraries(test_rx_controls PRIVATE Qt6::Core)
set_target_properties(test_rx_controls PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME rx_controls COMMAND test_rx_controls)

# MCP server core (src/mcp): the HTTP parser and the request checks (Host,
# Origin, token, method, Content-Type), the JSON-RPC/MCP protocol, the tool
# registry and the argument checks.  Qt Core only.
#   ctest --test-dir build -R '^mcp_core$'
add_executable(test_mcp_core
    scratch/test_mcp_core.cpp
    src/mcp/McpTool.cpp
    src/mcp/McpHttp.cpp
    src/mcp/McpProtocol.cpp
)
target_include_directories(test_mcp_core PRIVATE src)
target_link_libraries(test_mcp_core PRIVATE Qt6::Core)
set_target_properties(test_mcp_core PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME mcp_core COMMAND test_mcp_core)

# MCP transmit guard (src/mcp/McpTxGuard.h): every refusal before key-down,
# the time limit, the drive cap, the band check, and the unkey-and-block
# cases while keyed, against a fake radio port and a fake clock.  Qt Core.
#   ctest --test-dir build -R '^mcp_tx_guard$'
add_executable(test_mcp_tx_guard
    scratch/test_mcp_tx_guard.cpp
    src/mcp/McpTxGuard.h
    src/mcp/McpTxGuard.cpp
    src/engine/TxRules.cpp
    src/tx/CwMorse.cpp
)
target_include_directories(test_mcp_tx_guard PRIVATE src)
target_link_libraries(test_mcp_tx_guard PRIVATE Qt6::Core)
set_target_properties(test_mcp_tx_guard PROPERTIES AUTOMOC ON AUTOUIC OFF AUTORCC OFF)
add_test(NAME mcp_tx_guard COMMAND test_mcp_tx_guard)

# The key-down gate (src/engine/TxRules): which sources may key, and why not.
# Pure, no radio.   ctest --test-dir build -R '^tx_rules$'
add_executable(test_tx_rules
    scratch/test_tx_rules.cpp
    src/engine/TxRules.h
    src/engine/TxRules.cpp
)
target_include_directories(test_tx_rules PRIVATE src)
add_test(NAME tx_rules COMMAND test_tx_rules)

# Where TX audio comes from (src/audio/TxAudioRoute): a digital-modes app only
# while it is keyed, then the operator's mic again.  Stub mic, no radio.
add_executable(test_tx_audio_route
    scratch/test_tx_audio_route.cpp
    src/audio/TxAudioRoute.h
    src/audio/TxAudioRoute.cpp
)
target_include_directories(test_tx_audio_route PRIVATE src)
target_link_libraries(test_tx_audio_route PRIVATE Qt6::Core)
add_test(NAME tx_audio_route COMMAND test_tx_audio_route)

# What a Waterfall ID leaves behind (src/WaterfallIdController): TX goes back to
# the operator's mic or to a browser voice session.  The controller is compiled
# from a copy, so that its #include "hl2_stream.h" etc. find the stand-ins in
# scratch/wfid_fakes and not the real headers beside it.  No radio.
#   ctest --test-dir build -R '^wfid_gives_tx_back$'
foreach(f WaterfallIdController.h WaterfallIdController.cpp)
    configure_file(src/${f} ${CMAKE_CURRENT_BINARY_DIR}/wfid_test/${f} COPYONLY)
endforeach()
add_executable(test_wfid_gives_tx_back
    scratch/test_wfid_gives_tx_back.cpp
    scratch/wfid_fakes/prefs.h
    scratch/wfid_fakes/hl2_stream.h
    scratch/wfid_fakes/wdsp_engine.h
    ${CMAKE_CURRENT_BINARY_DIR}/wfid_test/WaterfallIdController.h
    ${CMAKE_CURRENT_BINARY_DIR}/wfid_test/WaterfallIdController.cpp
    src/audio/TxAudioRoute.h
    src/audio/TxAudioRoute.cpp
)
target_include_directories(test_wfid_gives_tx_back PRIVATE
    scratch/wfid_fakes ${CMAKE_CURRENT_BINARY_DIR}/wfid_test src)
target_link_libraries(test_wfid_gives_tx_back PRIVATE Qt6::Core)
set_target_properties(test_wfid_gives_tx_back PROPERTIES AUTOMOC ON)
add_test(NAME wfid_gives_tx_back COMMAND test_wfid_gives_tx_back)

# The sets of CW macros (src/CwMacroModel): storage, what an older build finds, damaged
# data, and that a change of set never sends.  Compiled from a copy, as above, so that it
# finds the stand-ins in scratch/cw_macro_fakes.  Throwaway settings; no radio.
#   ctest --test-dir build -R '^cw_macro_sets$'
foreach(f CwMacroModel.h CwMacroModel.cpp)
    configure_file(src/${f} ${CMAKE_CURRENT_BINARY_DIR}/cw_macro_test/${f} COPYONLY)
endforeach()
add_executable(test_cw_macro_sets
    scratch/test_cw_macro_sets.cpp
    scratch/cw_macro_fakes/prefs.h
    scratch/cw_macro_fakes/hl2_stream.h
    ${CMAKE_CURRENT_BINARY_DIR}/cw_macro_test/CwMacroModel.h
    ${CMAKE_CURRENT_BINARY_DIR}/cw_macro_test/CwMacroModel.cpp
    src/backup.h
    src/backup.cpp
)
target_include_directories(test_cw_macro_sets PRIVATE
    scratch/cw_macro_fakes ${CMAKE_CURRENT_BINARY_DIR}/cw_macro_test src)
target_link_libraries(test_cw_macro_sets PRIVATE Qt6::Core)
set_target_properties(test_cw_macro_sets PROPERTIES AUTOMOC ON)
add_test(NAME cw_macro_sets COMMAND test_cw_macro_sets)

# Every way the TR sequencer keys the wire is inside the transmit time limit, and
# a TCI key-down that comes while an over is ending starts the next one.  Built
# from HL2Stream's and TciServer's own functions, cut out of their sources here,
# so the test needs no radio, socket or WDSP.
#   ctest --test-dir build -R '^tx_keying_limit$'
# lyra_cut_source(<output> <source> <from> <to> [<from> <to>]...)
function(lyra_cut_source _output _source)
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${_source})
    file(READ ${_source} _text)
    set(_out "")
    math(EXPR _last "${ARGC} - 1")
    foreach(_i RANGE 2 ${_last} 2)
        math(EXPR _j "${_i} + 1")
        set(_from "${ARGV${_i}}")
        set(_to "${ARGV${_j}}")
        string(FIND "${_text}" "${_from}" _at)
        if(_at EQUAL -1)
            message(FATAL_ERROR "tx_keying_limit: `${_from}` not found in ${_source}")
        endif()
        string(SUBSTRING "${_text}" ${_at} -1 _part)
        string(FIND "${_part}" "${_to}" _len)
        if(_len EQUAL -1)
            message(FATAL_ERROR "tx_keying_limit: end of `${_from}` not found in ${_source}")
        endif()
        string(SUBSTRING "${_part}" 0 ${_len} _part)
        if(_to MATCHES "^\n}")
            string(APPEND _part "\n}\n\n")
        endif()
        string(APPEND _out "${_part}\n")
    endforeach()
    file(CONFIGURE OUTPUT ${_output} CONTENT "${_out}" @ONLY)
endfunction()
lyra_cut_source(tx_keying_test/tx_keying_from_hl2_stream.inc src/hl2_stream.cpp
    "void HL2Stream::requestMox(bool on, PttSource source,\n" "// TX-0c-pa-debug: host-side TX safety timeout."
    "void HL2Stream::armTxSafetyTimer() {" "\n}\n\nvoid HL2Stream::onTxSafetyTimeout() {"
    "void HL2Stream::onTxSafetyTimeout() {" "\n}\n")
lyra_cut_source(tx_keying_test/trx_from_tci_server.inc src/tci_server.cpp
    "    if (cmd == QStringLiteral(\"TRX\")) {" "    // ── RIT/XIT: acknowledge inactive")
lyra_cut_source(tx_keying_test/edges_from_tci_server.inc src/tci_server.cpp
    "void TciServer::onMoxActiveChanged(bool on) {" "\n}\n"
    "void TciServer::releaseTciAudioHold() {" "\n}\n")
add_executable(test_tx_keying_limit scratch/test_tx_keying_limit.cpp)
target_include_directories(test_tx_keying_limit PRIVATE src ${CMAKE_CURRENT_BINARY_DIR}/tx_keying_test)
target_link_libraries(test_tx_keying_limit PRIVATE Qt6::Core)
set_target_properties(test_tx_keying_limit PROPERTIES AUTOMOC ON)
add_test(NAME tx_keying_limit COMMAND test_tx_keying_limit)

# The engine host's named start/stop steps (src/engine/Lifecycle) and its
# declared quit order (src/engine/QuitOrder.h): stop order, skipped steps,
# idempotent stop, the [shutdown] lines and the watchdog.  Pure, stub steps.
#   ctest --test-dir build -R '^lifecycle$'
add_executable(test_lifecycle
    scratch/test_lifecycle.cpp
    src/engine/Lifecycle.h
    src/engine/Lifecycle.cpp
    src/engine/QuitOrder.h
)
target_include_directories(test_lifecycle PRIVATE src)
add_test(NAME lifecycle COMMAND test_lifecycle)

# lyra::core::Timer (src/core/Timer): single-shot / repeating, stop, restart,
# cancel on destroy, thread affinity.  Qt-backed for now (ticket 04).
#   ctest --test-dir build -R '^core_timer$'
add_executable(test_core_timer
    scratch/test_core_timer.cpp
    src/core/Timer.h
    src/core/Timer.cpp
)
target_include_directories(test_core_timer PRIVATE src)
target_link_libraries(test_core_timer PRIVATE Qt6::Core)
add_test(NAME core_timer COMMAND test_core_timer)

# The typed settings catalog (src/core/Setting.h, SettingsStore.h,
# QSettingsStore.h): the store contract on both adapters, Setting<T> and
# SettingPattern rows, the catalog listing (ticket 04).
#   ctest --test-dir build -R '^core_settings$'
add_executable(test_core_settings
    scratch/test_core_settings.cpp
    src/core/Signal.h
    src/core/Setting.h
    src/core/Setting.cpp
    src/core/SettingsStore.h
    src/core/SettingsStore.cpp
    src/core/QSettingsStore.h
    src/core/QSettingsStore.cpp
)
target_include_directories(test_core_settings PRIVATE src)
target_link_libraries(test_core_settings PRIVATE Qt6::Core)
add_test(NAME core_settings COMMAND test_core_settings)

# GEN slot settings on the typed catalog (src/genslots_settings.h): the first
# subsystem moved off raw QSettings (ticket 04).  MemoryStore, no radio.
#   ctest --test-dir build -R '^genslots_settings$'
add_executable(test_genslots_settings
    scratch/test_genslots_settings.cpp
    src/genslots_settings.h
    src/genslots_settings.cpp
    src/core/Setting.cpp
    src/core/SettingsStore.cpp
    src/core/QSettingsStore.cpp
)
target_include_directories(test_genslots_settings PRIVATE src)
target_link_libraries(test_genslots_settings PRIVATE Qt6::Core)
add_test(NAME genslots_settings COMMAND test_genslots_settings)

# Every typed catalog row against a copy of the operator's real settings,
# exported at test time into a temp dir (macOS; prints keys, never values).
# Skipped when this machine has no Lyra settings (ticket 04).
#   ctest --test-dir build -R '^core_settings_real_plist$'
if(APPLE)
    add_executable(test_core_settings_real_plist
        scratch/test_core_settings_real_plist.cpp
        src/settings_catalog.h
        src/genslots_settings.cpp
        src/core/Setting.cpp
        src/core/SettingsStore.cpp
        src/core/QSettingsStore.cpp
    )
    target_include_directories(test_core_settings_real_plist PRIVATE src)
    target_link_libraries(test_core_settings_real_plist PRIVATE Qt6::Core)
    add_test(NAME core_settings_real_plist COMMAND test_core_settings_real_plist)
    set_tests_properties(core_settings_real_plist PROPERTIES SKIP_RETURN_CODE 77)
endif()

# Every <subsystem>_settings.h catalog header is listed in
# src/settings_catalog.h, so the real-plist test sees every row (ticket 04).
#   ctest --test-dir build -R settings_catalog_static
add_test(NAME settings_catalog_static
         COMMAND ${CMAKE_COMMAND} -DROOT=${CMAKE_SOURCE_DIR}
                 -P ${CMAKE_SOURCE_DIR}/scratch/settings_catalog.cmake)

# Plist compatibility (macOS): what QSettingsStore writes, CFPreferences reads
# under the same "a.b" key with the same plist type, and back (ticket 04).
# Throwaway preferences domain.
#   ctest --test-dir build -R '^core_settings_plist$'
if(APPLE)
    add_executable(test_core_settings_plist
        scratch/test_core_settings_plist.mm
        src/core/SettingsStore.cpp
        src/core/QSettingsStore.cpp
    )
    target_include_directories(test_core_settings_plist PRIVATE src)
    target_link_libraries(test_core_settings_plist PRIVATE Qt6::Core "-framework CoreFoundation")
    add_test(NAME core_settings_plist COMMAND test_core_settings_plist)
endif()

# lyra::core::Signal (src/core/Signal.h): connect order, disconnect,
# ScopedConnection, connect/disconnect/destroy from inside a slot, recursive
# fire.  Pure, no Qt (ticket 04).
#   ctest --test-dir build -R '^core_signal$'
add_executable(test_core_signal
    scratch/test_core_signal.cpp
    src/core/Signal.h
)
target_include_directories(test_core_signal PRIVATE src)
add_test(NAME core_signal COMMAND test_core_signal)

# lyra::core::Json (src/core/Json): typed reads, lookup misses, parse and
# dump in the stored compact format.  Qt-backed for now (ticket 04).
#   ctest --test-dir build -R '^core_json$'
add_executable(test_core_json
    scratch/test_core_json.cpp
    src/core/Json.h
    src/core/Json.cpp
)
target_include_directories(test_core_json PRIVATE src)
target_link_libraries(test_core_json PRIVATE Qt6::Core)
add_test(NAME core_json COMMAND test_core_json)

# The lyra::core headers name no Qt type and include no Qt header (ticket 04;
# the .cpp files may use Qt until ticket 06).  Static scan of src/core.
#   ctest --test-dir build -R core_no_qt_headers_static
add_test(NAME core_no_qt_headers_static
         COMMAND ${CMAKE_COMMAND} -DROOT=${CMAKE_SOURCE_DIR}
                 -P ${CMAKE_SOURCE_DIR}/scratch/core_no_qt_headers.cmake)

# MCP server over a real loopback socket: initialize, tools/list, tools/call,
# notifications, the Host/Origin/token refusals, keep-alive and the operator's
# switches, with a test tool registry (no engine).  Qt Core; the test client is plain BSD sockets.
#   ctest --test-dir build -R '^mcp_server$'
add_executable(test_mcp_server
    scratch/test_mcp_server.cpp
    src/mcp/McpTool.cpp
    src/mcp/McpHttp.cpp
    src/mcp/McpProtocol.cpp
    src/mcp/McpServer.h
    src/mcp/McpServer.cpp
    src/mcp/McpTxGuard.h
    src/mcp/McpTxGuard.cpp
    src/engine/TxRules.cpp
    src/tx/CwMorse.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp
    src/net/Resolve.h src/net/Resolve.mm
    src/net/TcpSocket.h src/net/TcpSocket.cpp
)
target_include_directories(test_mcp_server PRIVATE src)
target_link_libraries(test_mcp_server PRIVATE Qt6::Core "-framework CoreFoundation")
set_target_properties(test_mcp_server PROPERTIES AUTOMOC ON AUTOUIC OFF AUTORCC OFF)
add_test(NAME mcp_server COMMAND test_mcp_server)

# Transmit out-of-band advisory (src/bandplan.h txEmission / txWarning), the
# rule the Qt panadapter's TX warning banner used, now shared with the native
# console; plus the band-edge and US licence-class edge lists.  BandPlan.cpp
# pulls in Prefs, so the real Prefs is built standalone (its helper .cpp deps
# as test_prefs_visualizer); the test never constructs one.
#   ctest --test-dir build -R '^bandplan_txwarn$'
add_executable(test_bandplan_txwarn
    scratch/test_bandplan_txwarn.cpp
    src/bandplan.h
    src/bandplan.cpp
    src/prefs.h
    src/prefs.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp
    src/palettes.cpp
    src/grid.cpp
    src/win_perf.cpp
    src/backup.cpp
    src/rig/RigScope.cpp
    src/rig/RigRegistry.cpp
    src/rig/RadioCapabilities.cpp
    src/hardware/HardwareCatalog.cpp
)
target_include_directories(test_bandplan_txwarn PRIVATE src)
target_link_libraries(test_bandplan_txwarn PRIVATE Qt6::Core Qt6::Gui)
add_test(NAME bandplan_txwarn COMMAND test_bandplan_txwarn)

# The native Settings pages' "qs:<path>" guard: no mcp/ key is writable and
# mcp/token is not readable through it (src/bridge/settings_qs_guard.h).
# Qt Core only.  ctest --test-dir build -R '^settings_qs_guard$'
add_executable(test_settings_qs_guard
    scratch/test_settings_qs_guard.cpp
    src/bridge/settings_qs_guard.h
)
target_include_directories(test_settings_qs_guard PRIVATE src)
target_compile_definitions(test_settings_qs_guard PRIVATE LYRA_SOURCE_DIR="${CMAKE_SOURCE_DIR}")
target_link_libraries(test_settings_qs_guard PRIVATE Qt6::Core)
add_test(NAME settings_qs_guard COMMAND test_settings_qs_guard)

# MCP keys in Backup & Restore and profiles: mcp/token, mcp/allow_transmit and
# mcp/enabled are never exported or restored; the other mcp/ keys are the
# "MCP server" section; profiles leave every mcp/ key alone.  Qt Core only.
#   ctest --test-dir build -R '^backup_mcp$'
add_executable(test_backup_mcp
    scratch/test_backup_mcp.cpp
    src/backup.h
    src/backup.cpp
    src/profile/Profile.h
    src/profile/Profile.cpp
    src/profile/ProfileBindings.h
    src/profile/ProfileStore.h
    src/profile/ProfileStore.cpp
    src/profile/ProfileManager.h
    src/profile/ProfileManager.cpp
)
target_include_directories(test_backup_mcp PRIVATE src)
target_link_libraries(test_backup_mcp PRIVATE Qt6::Core)
add_test(NAME backup_mcp COMMAND test_backup_mcp)

# TX band-jump rule (src/bands.h bandJumpCrosses): a jump that leaves the
# current amateur band is refused while transmitting.  Qt Core only;
# EXCLUDE_FROM_ALL.  Build + run:  cmake --build build --target test_band_jump
add_executable(test_band_jump EXCLUDE_FROM_ALL
    scratch/test_band_jump.cpp
    src/bands.h
    src/bands.cpp
)
target_include_directories(test_band_jump PRIVATE src)
target_link_libraries(test_band_jump PRIVATE Qt6::Core)

add_executable(test_qrv EXCLUDE_FROM_ALL
    scratch/test_qrv.cpp
    src/qrv/QrvProtocol.cpp
)
target_include_directories(test_qrv PRIVATE src)
target_link_libraries(test_qrv PRIVATE Qt6::Core)

# Transverter RF→IF math (header-only).  EXCLUDE_FROM_ALL; no HL2Stream.
add_executable(test_xvtrslots EXCLUDE_FROM_ALL
    scratch/test_xvtrslots.cpp
)
target_include_directories(test_xvtrslots PRIVATE src)
set_target_properties(test_xvtrslots PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)

# What a transverter slot may hold, as Settings saves it (src/bridge/transverter_check.h).
# No Qt.  ctest --test-dir build -R '^transverter_check$'
add_executable(test_transverter_check EXCLUDE_FROM_ALL
    scratch/test_transverter_check.cpp
    src/bridge/transverter_check.h
)
target_include_directories(test_transverter_check PRIVATE src)
target_compile_definitions(test_transverter_check PRIVATE LYRA_SOURCE_DIR="${CMAKE_SOURCE_DIR}")
set_target_properties(test_transverter_check PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME transverter_check COMMAND test_transverter_check)

# Wind from a weather.gov station, converted by the unit each value names
# (src/wxmetar.h).  Qt Core only, no network.
#   cmake --build build --target test_wx_metar
#   ctest --test-dir build -R '^wx_metar$'
add_executable(test_wx_metar EXCLUDE_FROM_ALL
    scratch/test_wx_metar.cpp
    src/wxmetar.h
)
target_include_directories(test_wx_metar PRIVATE src)
target_link_libraries(test_wx_metar PRIVATE Qt6::Core)
set_target_properties(test_wx_metar PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME wx_metar COMMAND test_wx_metar)

# #89 Stage A — voice-keyer injector core unit test (ClipRecorderPlayer).
# Qt-free / DSP-free by design; EXCLUDE_FROM_ALL so the normal `lyra` build is
# untouched.  Build + run:  cmake --build build --target test_clip_player
add_executable(test_clip_player EXCLUDE_FROM_ALL
    scratch/test_clip_player.cpp
    src/tx/ClipRecorderPlayer.h
    src/tx/ClipRecorderPlayer.cpp
)
target_include_directories(test_clip_player PRIVATE src)

# #89 Stage B — WAV I/O unit test (WavIo).  Qt-free; EXCLUDE_FROM_ALL.
# Build + run:  cmake --build build --target test_wav_io
add_executable(test_wav_io EXCLUDE_FROM_ALL
    scratch/test_wav_io.cpp
    src/tx/WavIo.h
    src/tx/WavIo.cpp
)
target_include_directories(test_wav_io PRIVATE src)

# Session Recorder (#201) Stage 1 — engine + streaming WAV writer unit test.
# Qt Core only (QSettings isolated to a temp INI); EXCLUDE_FROM_ALL.
# Build + run:  cmake --build build --target test_recorder
add_executable(test_recorder EXCLUDE_FROM_ALL
    scratch/test_recorder.cpp
    src/recorder/WavStreamWriter.h
    src/recorder/WavStreamWriter.cpp
    src/recorder/RecorderEngine.h
    src/recorder/RecorderEngine.cpp
)
target_include_directories(test_recorder PRIVATE src)
target_link_libraries(test_recorder PRIVATE Qt6::Core)
set_target_properties(test_recorder PROPERTIES AUTOMOC ON)   # RecorderEngine Q_OBJECT

# Raw IQ capture / playback core (recorder/IqTap): WAV round trip, frame
# limit, sidecar centre, real-time playback pacing.  Qt-free.
#   ctest --test-dir build -R '^iq_tap$'
add_executable(test_iq_tap
    scratch/test_iq_tap.cpp
    src/recorder/WavStreamWriter.cpp
    src/recorder/IqTap.cpp
)
target_include_directories(test_iq_tap PRIVATE src)
set_target_properties(test_iq_tap PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME iq_tap COMMAND test_iq_tap)

# Band rewind: the last three minutes of RX1 IQ (recorder/BandHistory), also
# with ThreadSanitizer, and the replay sources and saved files
# (recorder/BandSource, recorder/BandFiles; Qt Core for core/Json).
#   ctest --test-dir build -R '^band_'
add_executable(test_band_history
    scratch/test_band_history.cpp
    src/recorder/BandHistory.cpp
)
target_include_directories(test_band_history PRIVATE src)
set_target_properties(test_band_history PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME band_history COMMAND test_band_history)
if(APPLE)
    add_executable(test_band_history_tsan
        scratch/test_band_history.cpp
        src/recorder/BandHistory.cpp
    )
    target_include_directories(test_band_history_tsan PRIVATE src)
    target_compile_options(test_band_history_tsan PRIVATE -fsanitize=thread)
    target_link_options(test_band_history_tsan PRIVATE -fsanitize=thread)
    set_target_properties(test_band_history_tsan PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
    add_test(NAME band_history_tsan COMMAND test_band_history_tsan)
endif()
add_executable(test_band_source
    scratch/test_band_source.cpp
    src/recorder/BandHistory.cpp
    src/recorder/BandSource.cpp
    src/recorder/BandFiles.cpp
    src/recorder/IqTap.cpp
    src/recorder/WavStreamWriter.cpp
    src/core/Json.cpp
)
target_include_directories(test_band_source PRIVATE src)
target_link_libraries(test_band_source PRIVATE Qt6::Core)
set_target_properties(test_band_source PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME band_source COMMAND test_band_source)

# Band rewind on the real engine (stream, DSP, prefs) with a made-up radio:
# the app's own objects, without its main().  Needs the WDSP library.
#   ctest --test-dir build -R '^band_replay$'
if(APPLE)
    add_executable(test_band_replay EXCLUDE_FROM_ALL
        scratch/test_band_replay.cpp
        "$<FILTER:$<TARGET_OBJECTS:lyra>,EXCLUDE,/src/main\\.cpp\\.o$>")
    add_dependencies(test_band_replay lyra)
    target_include_directories(test_band_replay PRIVATE src)
    target_compile_options(test_band_replay PRIVATE -fdeclspec)
    get_target_property(_band_defs lyra COMPILE_DEFINITIONS)
    get_target_property(_band_libs lyra LINK_LIBRARIES)
    target_compile_definitions(test_band_replay PRIVATE ${_band_defs})
    target_link_libraries(test_band_replay PRIVATE ${_band_libs})
    set_target_properties(test_band_replay PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
    add_test(NAME band_replay COMMAND test_band_replay)

    # The S-meter reads signal power, not the largest sample: known IQ through the
    # real engine and WDSP.  Built the same way as test_band_replay.
    #   ctest --test-dir build/glass -R '^s_meter$'
    add_executable(test_s_meter EXCLUDE_FROM_ALL
        scratch/test_s_meter.cpp
        "$<FILTER:$<TARGET_OBJECTS:lyra>,EXCLUDE,/src/main\\.cpp\\.o$>")
    add_dependencies(test_s_meter lyra)
    target_include_directories(test_s_meter PRIVATE src)
    target_compile_options(test_s_meter PRIVATE -fdeclspec)
    target_compile_definitions(test_s_meter PRIVATE ${_band_defs})
    target_link_libraries(test_s_meter PRIVATE ${_band_libs})
    set_target_properties(test_s_meter PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
    add_test(NAME s_meter COMMAND test_s_meter)

    # The receive spectrum shows a steady carrier clean and still shows key clicks:
    # made-up IQ through the real engine and WDSP.  Built the same way.
    #   ctest --test-dir build/glass -R '^rx_spectrum_window$'
    add_executable(test_rx_spectrum_window EXCLUDE_FROM_ALL
        scratch/test_rx_spectrum_window.cpp
        "$<FILTER:$<TARGET_OBJECTS:lyra>,EXCLUDE,/src/main\\.cpp\\.o$>")
    add_dependencies(test_rx_spectrum_window lyra)
    target_include_directories(test_rx_spectrum_window PRIVATE src)
    target_compile_options(test_rx_spectrum_window PRIVATE -fdeclspec)
    target_compile_definitions(test_rx_spectrum_window PRIVATE ${_band_defs})
    target_link_libraries(test_rx_spectrum_window PRIVATE ${_band_libs})
    set_target_properties(test_rx_spectrum_window PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
    add_test(NAME rx_spectrum_window COMMAND test_rx_spectrum_window)

    # Hover to listen: the signal under the pointer plays, the receiver drops, and mute
    # and transmit win.  Made-up IQ at the radio's own pace.  Built the same way.
    #   ctest --test-dir build/glass -R '^hover_listen$'
    add_executable(test_hover_listen EXCLUDE_FROM_ALL
        scratch/test_hover_listen.cpp
        "$<FILTER:$<TARGET_OBJECTS:lyra>,EXCLUDE,/src/main\\.cpp\\.o$>")
    add_dependencies(test_hover_listen lyra)
    target_include_directories(test_hover_listen PRIVATE src)
    target_compile_options(test_hover_listen PRIVATE -fdeclspec)
    target_compile_definitions(test_hover_listen PRIVATE ${_band_defs})
    target_link_libraries(test_hover_listen PRIVATE ${_band_libs})
    set_target_properties(test_hover_listen PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
    add_test(NAME hover_listen COMMAND test_hover_listen)

    # A band's Full Output is saved only from a reading at full drive in use
    # (src/bridge/settings_page_pagain.cpp, HL2Stream::evalSwrProtect), on the
    # real stream with made-up watts.  Built the same way as test_band_replay.
    #   ctest --test-dir build -R '^pa_calibrate_drive$'
    add_executable(test_pa_calibrate_drive EXCLUDE_FROM_ALL
        scratch/test_pa_calibrate_drive.cpp
        "$<FILTER:$<TARGET_OBJECTS:lyra>,EXCLUDE,/src/main\\.cpp\\.o$>")
    add_dependencies(test_pa_calibrate_drive lyra)
    target_include_directories(test_pa_calibrate_drive PRIVATE src)
    target_compile_options(test_pa_calibrate_drive PRIVATE -fdeclspec)
    target_compile_definitions(test_pa_calibrate_drive PRIVATE ${_band_defs})
    target_link_libraries(test_pa_calibrate_drive PRIVATE ${_band_libs})
    set_target_properties(test_pa_calibrate_drive PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
    add_test(NAME pa_calibrate_drive COMMAND test_pa_calibrate_drive)

    # Tune's own drive is held by the max drive limit and the SWR fold.  Built the same way.
    #   ctest --test-dir build -R '^tune_drive_limits'
    add_executable(test_tune_drive_limits EXCLUDE_FROM_ALL
        scratch/test_tune_drive_limits.cpp
        "$<FILTER:$<TARGET_OBJECTS:lyra>,EXCLUDE,/src/main\\.cpp\\.o$>")
    add_dependencies(test_tune_drive_limits lyra)
    target_include_directories(test_tune_drive_limits PRIVATE src)
    target_compile_options(test_tune_drive_limits PRIVATE -fdeclspec)
    target_compile_definitions(test_tune_drive_limits PRIVATE ${_band_defs})
    target_link_libraries(test_tune_drive_limits PRIVATE ${_band_libs})
    set_target_properties(test_tune_drive_limits PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
    add_test(NAME tune_drive_limits_max COMMAND test_tune_drive_limits limit)
    add_test(NAME tune_drive_limits_fold COMMAND test_tune_drive_limits fold)
    add_test(NAME tune_drive_limits_fold_capped COMMAND test_tune_drive_limits fold-capped)

    # Which way the PC clock is off, and the highest rated power of the power meter.
    #   ctest --test-dir build -R '^clock_and_power$'
    add_executable(test_clock_and_power EXCLUDE_FROM_ALL
        scratch/test_clock_and_power.cpp
        "$<FILTER:$<TARGET_OBJECTS:lyra>,EXCLUDE,/src/main\\.cpp\\.o$>")
    add_dependencies(test_clock_and_power lyra)
    target_include_directories(test_clock_and_power PRIVATE src)
    target_compile_options(test_clock_and_power PRIVATE -fdeclspec)
    target_compile_definitions(test_clock_and_power PRIVATE ${_band_defs})
    target_link_libraries(test_clock_and_power PRIVATE ${_band_libs})
    set_target_properties(test_clock_and_power PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
    add_test(NAME clock_and_power COMMAND test_clock_and_power)

    # In CW the radio keys itself; SWR protection and the time limit hold there
    # too, and TX off, Inhibit and the other locks against the KEY jack, the foot
    # switch and text.  Built the same way.
    # It has its own end of the wire in place of MetisFrame.cpp, which would send.
    #   ctest --test-dir build -R '^cw_protection'
    add_executable(test_cw_protection EXCLUDE_FROM_ALL
        scratch/test_cw_protection.cpp
        "$<FILTER:$<TARGET_OBJECTS:lyra>,EXCLUDE,/src/(main|wire/MetisFrame)\\.cpp\\.o$>")
    add_dependencies(test_cw_protection lyra)
    target_include_directories(test_cw_protection PRIVATE src)
    target_compile_options(test_cw_protection PRIVATE -fdeclspec)
    target_compile_definitions(test_cw_protection PRIVATE ${_band_defs})
    target_link_libraries(test_cw_protection PRIVATE ${_band_libs})
    set_target_properties(test_cw_protection PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
    foreach(_case
            paddle-swr-12 paddle-swr-35 paddle-swr-45 text-swr-12 text-swr-35
            good-paddle-12 good-paddle-35 good-text-12 good-text-35
            glitch-12 glitch-35 glitch-45 stalled
            late-rev-35 late-rev-45 late-fwd-35 late-fwd-45
            edges-good-12 edges-good-35 edges-good-45
            dits-glitch-45 dits-glitch-48 dits-glitch-60
            dits-swr-45 dits-swr-48 dits-swr-60
            slow-20-dits-35 slow-20-dits-45 slow-20-dits-48 slow-20-dits-60
            slow-50-dits-12 slow-50-dits-35 slow-50-dits-45 slow-50-dits-60
            slow-20-swr-35 slow-20-swr-45 slow-20-swr-60
            slow-50-swr-35 slow-50-swr-45 slow-50-swr-60
            burst-50-swr-60 burst-50-dits-60
            rate-48-swr-60 rate-48-dits-60 rate-96-swr-60 rate-96-dits-60
            rate-384-swr-60 rate-384-dits-60
            acks-swr acks-dits lost-swr lost-dits stuck-threads
            stuck-voice stuck-text stuck-watts text-mox busy-end
            old-counts watts-key stuck-mox-key stuck-timeout stuck-glitch
            over-start queue-swr stuck-queue-swr queue-limit queue-pause mox-queue
            slowest-text slowest-paddle contest-gaps text-high-swr text-time-limit
            mox-and-key mox-and-paddle mox-fold mox-usb-key mox-tap foot-timeout
            link-silent old-readings line-sticks type-while-stopped
            timelimit-mox timelimit-held timelimit-sending timelimit-text
            timelimit-overs timelimit-bypass
            lift send-again stuck-line settings mox-after fold fold-floor
            leave-cw leave-cw-stopped eleven-text p2-text p2-text-after-mox
            keyjack-tx-off keyjack-inhibit foot-tx-off foot-inhibit
            text-tx-off text-inhibit text-convert text-typing
            text-last-check text-correct text-timing held-refuses stuck-tx-off pa-switch
            tx-off-reconnect tx-off-silent startup-inhibit other-locks
            tx-off-early p2-tx-off p2-refused host-keyed
            rekey-swr rekey-floor rekey-watts
            xvtr-outside xvtr-two xvtr-shift xvtr-edges xvtr-normal xvtr-mcp
            xvtr-changes-mox xvtr-changes-tune xvtr-changes-key xvtr-changes-text xvtr-moves
            xvtr-ways xvtr-reconnect xvtr-repeater stuck-xvtr
            connect-frames end-tx-off end-inhibit end-trip end-limit
            held-stopped stuck-held live-key foot-bounces lock-order typing-again
            zero-text zero-key zero-tune zero-fold zero-filter zero-connect zero-p2
            lna-receive lna-text lna-key lna-mox lna-tune
            filter-rows filter-offsets filter-text filter-keyjack filter-ends filter-mox filter-foot
            filter-changes-mox filter-changes-tune filter-changes-key filter-changes-text
            filter-later filter-one-frequency filter-saved filter-p2 filter-told filter-leave-cw
            filter-settle filter-settle-band filter-mox-gap
            filter-mox-gap-split filter-mox-time filter-back filter-cancel filter-recall stuck-filter
            gap-messages gap-speeds gap-ten gap-queue gap-stop gap-hold gap-typed gap-tci send-result
            tci-gone tci-tune tci-frequency tune-stop zero-any-mode cap-any-mode key-line-watch stuck-key-line-watch
            dash-line-watch foot-no-watch
            cw-watts-typed cw-watts-macro cw-watts-tci cw-watts-key cw-watts-usb-key
            cw-watts-paddle cw-watts-dits cw-watts-mox-paddle cw-watts-cap
            watts-edges-12 watts-edges-20 watts-edges-30 watts-edges-45 watts-back
            mox-dots zero-mox-key zero-mox-tune
            swr-off-watts swr-off-tune swr-off-limit swr-off-cw-watts swr-off-cw-limit
            band-drive-mox band-drive-tune band-drive-key band-drive-paddle band-drive-text
            drive-in-gap drive-simplex drive-split-moves drive-set-again drive-set-folded
            quick-release tune-text)
        string(REPLACE "-" "_" _name "${_case}")
        add_test(NAME cw_protection_${_name} COMMAND test_cw_protection ${_case})
        set_tests_properties(cw_protection_${_name} PROPERTIES TIMEOUT 120)
        # Late edges on a virtual Mac whose own timers are late (scratch/bare_timer.h).
        if(_name MATCHES "^gap_")
            set_tests_properties(cw_protection_${_name} PROPERTIES SKIP_RETURN_CODE 77)
        endif()
    endforeach()
    # These hold the program to real time, some to a few ms: nothing beside them.
    foreach(_name queue_pause slowest_text slowest_paddle over_start mox_fold mox_tap text_timing
            p2_text p2_text_after_mox filter_settle filter_settle_band filter_mox_gap filter_mox_gap_split
            filter_mox_time filter_back filter_cancel gap_messages gap_speeds gap_ten gap_queue gap_stop gap_hold gap_typed gap_tci send_result
            xvtr_normal)
        set_tests_properties(cw_protection_${_name} PROPERTIES RUN_SERIAL TRUE)
    endforeach()
endif()

# The software CW keyer makes its key edges on time.
# Skipped on a virtual Mac whose own timers are too late (scratch/bare_timer.h).
#   ctest --test-dir build -R '^cw_keyer_timing$'
add_executable(test_cw_keyer_timing
    scratch/test_cw_keyer_timing.cpp
    src/tx/CwKeyer.cpp
    src/tx/CwMorse.cpp
    src/platform/thread_priority.cpp)
target_include_directories(test_cw_keyer_timing PRIVATE src)
target_link_libraries(test_cw_keyer_timing PRIVATE Qt6::Core)
set_target_properties(test_cw_keyer_timing PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME cw_keyer_timing COMMAND test_cw_keyer_timing)
set_tests_properties(cw_keyer_timing PROPERTIES SKIP_RETURN_CODE 77)

# Qt-free colour helpers (src/color_hex.h) that replace QColor in the spot
# store; expected values come from QColor, so a pass means unchanged colours.
# Qt-free; built with the app.  ctest --test-dir build -R color_hex
add_executable(test_color_hex scratch/test_color_hex.cpp src/color_hex.h)
target_include_directories(test_color_hex PRIVATE src)
set_target_properties(test_color_hex PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME color_hex COMMAND test_color_hex)

# Waterfall ID text raster (Core Text) and its audio render.  Qt-free.
#   ctest --test-dir build -R waterfall_id
add_executable(test_waterfall_id
    scratch/test_waterfall_id.cpp
    src/dsp/WaterfallId.h
    src/dsp/WaterfallId.cpp
    src/dsp/WaterfallIdRaster.mm)
target_include_directories(test_waterfall_id PRIVATE src)
target_link_libraries(test_waterfall_id PRIVATE
    "-framework CoreText" "-framework CoreGraphics" "-framework CoreFoundation")
set_target_properties(test_waterfall_id PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME waterfall_id COMMAND test_waterfall_id)

# HTTP client (src/net/HttpClient, NSURLSession) against a server the test
# runs on 127.0.0.1, so no network is needed.  Qt-free.
#   ctest --test-dir build -R http_client
if(APPLE)
    add_executable(test_http_client scratch/test_http_client.mm
        src/net/HttpClient.h src/net/HttpClient.mm)
    target_include_directories(test_http_client PRIVATE src)
    target_compile_options(test_http_client PRIVATE -fobjc-arc)
    target_link_libraries(test_http_client PRIVATE "-framework Foundation")
    set_target_properties(test_http_client PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
    add_test(NAME http_client COMMAND test_http_client)
endif()

# IPv4 helpers, the QSocketNotifier UDP socket and the async resolver
# (src/net), on loopback.  Qt Core only (no Qt Network).
#   ctest --test-dir build -R net_udp
add_executable(test_net_udp scratch/test_net_udp.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp src/net/UdpSocket.h src/net/UdpSocket.cpp
    src/net/Resolve.h src/net/Resolve.mm)
target_include_directories(test_net_udp PRIVATE src)
target_link_libraries(test_net_udp PRIVATE Qt6::Core "-framework CoreFoundation")
add_test(NAME net_udp COMMAND test_net_udp)

# TCP client and server sockets (src/net), on loopback.  Qt Core only.
#   ctest --test-dir build -R net_tcp
add_executable(test_net_tcp scratch/test_net_tcp.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp src/net/Resolve.h src/net/Resolve.mm
    src/net/TcpSocket.h src/net/TcpSocket.cpp)
target_include_directories(test_net_tcp PRIVATE src)
target_link_libraries(test_net_tcp PRIVATE Qt6::Core "-framework CoreFoundation")
add_test(NAME net_tcp COMMAND test_net_tcp)

# WebSocket server (src/net), on loopback, against a hand-rolled client:
# handshake, masking, fragments, 16/64-bit lengths, ping, close.
#   ctest --test-dir build -R net_websocket
add_executable(test_net_websocket scratch/test_net_websocket.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp src/net/Resolve.h src/net/Resolve.mm
    src/net/TcpSocket.h src/net/TcpSocket.cpp
    src/net/WebSocket.h src/net/WebSocket.cpp)
target_include_directories(test_net_websocket PRIVATE src)
target_link_libraries(test_net_websocket PRIVATE Qt6::Core "-framework CoreFoundation")
add_test(NAME net_websocket COMMAND test_net_websocket)

# Voice keyer local Review player (src/tx/LocalClipPlayer), its render step
# only: no audio device is opened.  Qt-free; built with the app.
#   ctest --test-dir build -R local_clip_player
add_executable(test_local_clip_player
    scratch/test_local_clip_player.cpp
    src/tx/LocalClipPlayer.h
    src/tx/LocalClipPlayer.cpp
)
target_include_directories(test_local_clip_player PRIVATE src)
target_link_libraries(test_local_clip_player PRIVATE portaudio)
set_target_properties(test_local_clip_player PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME local_clip_player COMMAND test_local_clip_player)

# #89 Stage C — recorder capture-core unit test (ClipRecorder).  Qt-free;
# EXCLUDE_FROM_ALL.  Build + run:  cmake --build build --target test_clip_recorder
add_executable(test_clip_recorder EXCLUDE_FROM_ALL
    scratch/test_clip_recorder.cpp
    src/tx/ClipRecorder.h
    src/tx/ClipRecorder.cpp
)
target_include_directories(test_clip_recorder PRIVATE src)

# #89 Stage B (B3) — clip bank + persistence unit test (ClipBank).  Qt-based
# (QSettings + QStandardPaths, isolated via test mode); EXCLUDE_FROM_ALL.
# Build + run:  cmake --build build --target test_clip_bank
add_executable(test_clip_bank EXCLUDE_FROM_ALL
    scratch/test_clip_bank.cpp
    src/tx/ClipBank.h
    src/tx/ClipBank.cpp
    src/tx/WavIo.h
    src/tx/WavIo.cpp
)
target_include_directories(test_clip_bank PRIVATE src)
target_link_libraries(test_clip_bank PRIVATE Qt6::Core)
set_target_properties(test_clip_bank PROPERTIES AUTOMOC ON)

# #158 DL-0 — PortAudio link/init smoke for the device-layer rebuild.
# EXCLUDE_FROM_ALL; built on demand via
# `cmake --build build --target test_portaudio`.  Proves the vendored
# static PortAudio (third_party/portaudio) compiles + links + its header
# resolves + it initialises on this host, BEFORE any IVAC device-I/O port
# (DL-1).  No Qt, no Lyra TUs — just the PortAudio surface.
add_executable(test_portaudio EXCLUDE_FROM_ALL scratch/test_portaudio.cpp)
target_link_libraries(test_portaudio PRIVATE portaudio)

# Diversity D1 — divEXT rotate math against the bundled wdsp.dll.
# EXCLUDE_FROM_ALL; `cmake --build build --target test_divext`.
# Loads the DLL itself (no WdspNative, no radio, no wire).
add_executable(test_divext EXCLUDE_FROM_ALL scratch/test_divext.cpp)
target_link_libraries(test_divext PRIVATE Qt6::Core)
set_target_properties(test_divext PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)

# #50 / #59 — native parametric EQ engine unit test (Lyra-native RBJ
# biquad cascade; wire-INERT, no Qt — pure C++).  EXCLUDE_FROM_ALL; built
# on demand via `cmake --build build --target test_parameq`.  Verifies the
# cookbook math + that magnitudeDb() matches what process() applies.
add_executable(test_parameq EXCLUDE_FROM_ALL
    scratch/test_parameq.cpp
    src/dsp/ParamEq.h
    src/dsp/ParamEq.cpp
)
target_include_directories(test_parameq PRIVATE src)

# #59 RX EQ — live analyzer unit test (dBFS calibration + the RX power-domain
# averaging; raw path unchanged when off).  No Qt.  EXCLUDE_FROM_ALL.
# Build + run:  cmake --build build --target test_eq_analyzer
add_executable(test_eq_analyzer EXCLUDE_FROM_ALL
    scratch/test_eq_analyzer.cpp
    src/dsp/EqAnalyzer.h
    src/dsp/EqAnalyzer.cpp
)
target_include_directories(test_eq_analyzer PRIVATE src)


# #88 — native speech pre-processor unit test (Auto-AGC + De-esser).
# EXCLUDE_FROM_ALL; `cmake --build build --target test_speech`.  No Qt.
add_executable(test_speech EXCLUDE_FROM_ALL
    scratch/test_speech.cpp
    src/dsp/SpeechProcessor.h
    src/dsp/SpeechProcessor.cpp
)
target_include_directories(test_speech PRIVATE src)

# #51 — native Combinator unit test (crossover reconstruction + comp + SBC).
# EXCLUDE_FROM_ALL; `cmake --build build --target test_combinator`.  No Qt.
add_executable(test_combinator EXCLUDE_FROM_ALL
    scratch/test_combinator.cpp
    src/dsp/Combinator.h
    src/dsp/Combinator.cpp
)
target_include_directories(test_combinator PRIVATE src)

# #52 — native Plate reverb unit test (decay tail + bypass + MIX).
# EXCLUDE_FROM_ALL; `cmake --build build --target test_plate`.  No Qt.
add_executable(test_plate EXCLUDE_FROM_ALL
    scratch/test_plate.cpp
    src/dsp/Plate.h
    src/dsp/Plate.cpp
)
target_include_directories(test_plate PRIVATE src)

# #173 CW-5a — native CW decoder unit test (synthetic CW → decode, reset,
# AFC lock).  EXCLUDE_FROM_ALL; `cmake --build build --target test_cw_decoder`.
add_executable(test_cw_decoder EXCLUDE_FROM_ALL
    scratch/test_cw_decoder.cpp
    src/dsp/CwDecoder.h
    src/dsp/CwDecoder.cpp
    src/dsp/cw_fldigi/gfft.h
    src/dsp/cw_fldigi/fldigi_cw.h
    src/dsp/cw_fldigi/fldigi_cw.cpp
)
target_include_directories(test_cw_decoder PRIVATE src)

# Deep CW commit rules (which decoded characters to append, and when) and the
# keying analysis behind them.  Pure C++, no Qt, no model.
#   cmake --build build --target test_deepcw_commit
add_executable(test_deepcw_commit EXCLUDE_FROM_ALL
    scratch/test_deepcw_commit.cpp
    src/dsp/deepcw/CwToneTracker.h
    src/dsp/deepcw/CwToneTracker.cpp
    src/dsp/deepcw/DeepCwCtc.h
    src/dsp/deepcw/DeepCwCommit.h
    src/dsp/deepcw/DeepCwCommit.cpp
)
target_include_directories(test_deepcw_commit PRIVATE src)
set_target_properties(test_deepcw_commit PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME deepcw_commit COMMAND test_deepcw_commit)

# Deep CW decoder end-to-end test: synthetic CW at 48 kHz streamed through
# DeepCwDecoder (resample -> spectrogram -> ONNX -> CTC -> frame-timed
# commit), checking the copy and how soon it is shown.  Needs the model, so it
# is registered with ctest only when LYRA_DEEPCW_MODEL_DIR is set.
#   cmake --build build --target test_deepcw_decoder
add_executable(test_deepcw_decoder EXCLUDE_FROM_ALL
    scratch/test_deepcw_decoder.cpp
    src/dsp/deepcw/DeepCwResampler.h
    src/dsp/deepcw/DeepCwResampler.cpp
    src/dsp/deepcw/DeepCwSpectrogram.h
    src/dsp/deepcw/DeepCwSpectrogram.cpp
    src/dsp/deepcw/CwToneTracker.h
    src/dsp/deepcw/CwToneTracker.cpp
    src/dsp/deepcw/DeepCwCtc.h
    src/dsp/deepcw/DeepCwCtc.cpp
    src/dsp/deepcw/DeepCwCommit.h
    src/dsp/deepcw/DeepCwCommit.cpp
    src/dsp/deepcw/DeepCwModel.h
    src/dsp/deepcw/DeepCwModel.cpp
    src/dsp/deepcw/DeepCwDecoder.h
    src/dsp/deepcw/DeepCwDecoder.cpp
)
target_include_directories(test_deepcw_decoder PRIVATE src)
target_link_libraries(test_deepcw_decoder PRIVATE onnxruntime)
set_target_properties(test_deepcw_decoder PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
if(LYRA_DEEPCW_ONNX)
    get_filename_component(_deepcw_dir "${LYRA_DEEPCW_ONNX}" DIRECTORY)
    get_filename_component(_deepcw_stem "${LYRA_DEEPCW_ONNX}" NAME_WE)
    add_test(NAME deepcw_decoder
             COMMAND test_deepcw_decoder "${_deepcw_dir}" "${_deepcw_stem}")
endif()

# #49 Stage 1 — TX DSP rack save/load round-trip (the four model states the
# TX profile bundle captures).  Qt Core (the models are QObject).
add_executable(test_profile_rack EXCLUDE_FROM_ALL
    scratch/test_profile_rack.cpp
    src/eqmodel.h          src/eqmodel.cpp
    src/dsp/ParamEq.h      src/dsp/ParamEq.cpp
    src/dsp/EqAnalyzer.h   src/dsp/EqAnalyzer.cpp
    src/speechmodel.h      src/speechmodel.cpp
    src/dsp/SpeechProcessor.h src/dsp/SpeechProcessor.cpp
    src/combinatormodel.h  src/combinatormodel.cpp
    src/dsp/Combinator.h   src/dsp/Combinator.cpp
    src/platemodel.h       src/platemodel.cpp
    src/dsp/Plate.h        src/dsp/Plate.cpp
)
target_include_directories(test_profile_rack PRIVATE src)
target_link_libraries(test_profile_rack PRIVATE Qt6::Core)
set_target_properties(test_profile_rack PROPERTIES AUTOMOC ON)

# macOS thread-priority shims — the MMCSS stand-ins in
# src/platform/win32_compat.h (Lyra's wire threads) and
# third_party/wdsp_posix/include (WDSP's DSP threads) must raise the calling
# thread to QOS_CLASS_USER_INTERACTIVE.  Qt-free; EXCLUDE_FROM_ALL.
# Build + run:  cmake --build build --target test_thread_qos test_wdsp_posix_qos
if(APPLE)
    add_executable(test_thread_qos EXCLUDE_FROM_ALL
        scratch/test_thread_qos.cpp
    )
    target_include_directories(test_thread_qos PRIVATE src)

    enable_language(C)
    add_executable(test_wdsp_posix_qos EXCLUDE_FROM_ALL
        scratch/test_wdsp_posix_qos.c
    )
    target_include_directories(test_wdsp_posix_qos PRIVATE
        third_party/wdsp_posix/include)

    # Closing a shim semaphore below its initial count must not trip
    # libdispatch's dispose trap (WDSP's flush_iobuffs does exactly that).
    # Build + run:  cmake --build build --target test_semaphore_close test_wdsp_posix_semaphore
    add_executable(test_semaphore_close EXCLUDE_FROM_ALL
        scratch/test_semaphore_close.cpp
    )
    target_include_directories(test_semaphore_close PRIVATE src)

    add_executable(test_wdsp_posix_semaphore EXCLUDE_FROM_ALL
        scratch/test_wdsp_posix_semaphore.c
    )
    target_include_directories(test_wdsp_posix_semaphore PRIVATE
        third_party/wdsp_posix/include)

    # Closing the audio mixer must wait for its thread to end: a slow Outbound used
    # the mixer after it was freed.
    # Build + run:  cmake --build build --target test_aamix_close && ctest --test-dir build -R '^aamix_close$'
    add_executable(test_aamix_close EXCLUDE_FROM_ALL
        scratch/test_aamix_close.cpp
        src/wire/AAMix.cpp
        src/wire/cmcomm.cpp
    )
    target_include_directories(test_aamix_close PRIVATE src)
    target_compile_options(test_aamix_close PRIVATE -fdeclspec)
    add_test(NAME aamix_close COMMAND test_aamix_close)

    # Closing a ring buffer must wait for its thread to end and for a producer inside it.
    # Build + run:  cmake --build build --target test_ob_cm_buffs_close && ctest --test-dir build -R '^ob_cm_buffs_close$'
    add_executable(test_ob_cm_buffs_close EXCLUDE_FROM_ALL
        scratch/test_ob_cm_buffs_close.cpp
        src/wire/ObBuffs.cpp
        src/wire/CmBuffs.cpp
        src/wire/CMaster.cpp
        src/wire/cmsetup.cpp
        src/wire/ILV.cpp
        src/wire/TxGain.cpp
        src/wire/AAMix.cpp
        src/wire/cmcomm.cpp
    )
    target_include_directories(test_ob_cm_buffs_close PRIVATE src)
    target_compile_options(test_ob_cm_buffs_close PRIVATE -fdeclspec)
    add_test(NAME ob_cm_buffs_close COMMAND test_ob_cm_buffs_close)
endif()

# LyraDSP test harness (ctest label `lyradsp`).
if(APPLE)
    add_subdirectory(tests/lyradsp)

    # Closing a WDSP channel must wait for the channel's thread to end.  The patched
    # channel.c, with stand-ins for all it calls.  tools/build_wdsp_macos.sh leaves that
    # file behind, so run it before configuring.
    #   cmake --build build --target test_wdsp_channel_close && ctest --test-dir build -R '^wdsp_channel_close$'
    set(_wdsp_channel_c "${CMAKE_SOURCE_DIR}/build/wdsp-macos/obj/channel.c")
    lyra_wdsp211_source_ok(_wdsp_close_ok _wdsp_close_reason)
    if(_wdsp_close_ok AND LYRA_FFTW3_INCLUDE_DIR AND EXISTS "${_wdsp_channel_c}")
        add_executable(test_wdsp_channel_close EXCLUDE_FROM_ALL
            scratch/test_wdsp_channel_close.c "${_wdsp_channel_c}")
        target_include_directories(test_wdsp_channel_close PRIVATE
            third_party/wdsp_posix/include
            "${LYRA_WDSP211_SOURCE_DIR}"
            "${LYRA_FFTW3_INCLUDE_DIR}")
        # As lyra_add_wdsp211_library() builds the WDSP sources.
        target_compile_options(test_wdsp_channel_close PRIVATE
            "SHELL:-include ${CMAKE_SOURCE_DIR}/src/lyradsp/wdsp_static_prefix.h"
            -Wno-implicit-int -Wno-implicit-function-declaration
            -Wno-deprecated-non-prototype -Wno-incompatible-pointer-types
            -Wno-int-conversion -Wno-ignored-attributes)
        add_test(NAME wdsp_channel_close COMMAND test_wdsp_channel_close)
    else()
        message(STATUS "test_wdsp_channel_close skipped: run tools/build_wdsp_macos.sh")
    endif()
endif()

# Meter face style indices (src/meter_styles.h): retired faces remap to the
# nearest kept face and indices stay append-only.  Header-only, no Qt.
# Build + run:  cmake --build build --target test_meter_styles
add_executable(test_meter_styles EXCLUDE_FROM_ALL
    scratch/test_meter_styles.cpp
    src/meter_styles.h
)
target_include_directories(test_meter_styles PRIVATE src)

# VFO frequency-display wheel stepping (src/wheel_steps.h): one digit step per
# notch for macOS smooth-scrolling mice, 120 units per step elsewhere and for
# trackpad gestures.  Qt Core only; EXCLUDE_FROM_ALL.
# Build + run:  cmake --build build --target test_wheel_steps
add_executable(test_wheel_steps EXCLUDE_FROM_ALL
    scratch/test_wheel_steps.cpp
    src/wheel_steps.h
)
target_include_directories(test_wheel_steps PRIVATE src)
target_link_libraries(test_wheel_steps PRIVATE Qt6::Core)

# VFO saved-style id migration (src/vfo_style_migrate.h): a removed style's id
# maps to its successor on load.  Qt Core only; EXCLUDE_FROM_ALL.
# Build + run:  cmake --build build --target test_vfo_style_migrate
add_executable(test_vfo_style_migrate EXCLUDE_FROM_ALL
    scratch/test_vfo_style_migrate.cpp
    src/vfo_style_migrate.h
)
target_include_directories(test_vfo_style_migrate PRIVATE src)
target_link_libraries(test_vfo_style_migrate PRIVATE Qt6::Core)

# Audio-visualizer preferences on lyra::ui::Prefs (src/prefs.h): defaults,
# clamp on set, clamp of a corrupt stored value on load, round-trip, NOTIFY.
# Builds the real Prefs standalone (its helper .cpp deps are listed here);
# QSettings is redirected to a temp INI dir, so the operator's real settings
# are never touched.  EXCLUDE_FROM_ALL.
# Build + run:  cmake --build build --target test_prefs_visualizer
add_executable(test_prefs_visualizer EXCLUDE_FROM_ALL
    scratch/test_prefs_visualizer.cpp
    src/prefs.h
    src/prefs.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp
    src/palettes.cpp
    src/grid.cpp
    src/win_perf.cpp
    src/backup.cpp
    src/rig/RigScope.cpp
    src/rig/RigRegistry.cpp
    src/rig/RadioCapabilities.cpp
    src/hardware/HardwareCatalog.cpp
)
target_include_directories(test_prefs_visualizer PRIVATE src)
target_link_libraries(test_prefs_visualizer PRIVATE Qt6::Core Qt6::Gui)

# Build + run:  cmake --build build --target test_prefs_peaklabel
add_executable(test_prefs_peaklabel EXCLUDE_FROM_ALL
    scratch/test_prefs_peaklabel.cpp
    src/prefs.h
    src/prefs.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp
    src/palettes.cpp
    src/grid.cpp
    src/win_perf.cpp
    src/backup.cpp
    src/rig/RigScope.cpp
    src/rig/RigRegistry.cpp
    src/rig/RadioCapabilities.cpp
    src/hardware/HardwareCatalog.cpp
)
target_include_directories(test_prefs_peaklabel PRIVATE src)
target_link_libraries(test_prefs_peaklabel PRIVATE Qt6::Core Qt6::Gui)

# Panadapter peak-math helpers (src/panadapter_peakmath.h) — a peak's audio
# frequency from its screen fraction + span, and the Hz/kHz label format.
# Qt Core only.  Build + run:  cmake --build build --target test_panadapter_peakmath
add_executable(test_panadapter_peakmath EXCLUDE_FROM_ALL
    scratch/test_panadapter_peakmath.cpp
    src/panadapter_peakmath.h
    src/panadapter_peakmath.cpp
)
target_include_directories(test_panadapter_peakmath PRIVATE src)
target_link_libraries(test_panadapter_peakmath PRIVATE Qt6::Core)

# VFO style digit hit-testing (src/vfo_digit_hit.h) — which digit place a
# click / wheel lands on, from the rects the active VFO style reports.
# Qt Core only.  Build + run:  cmake --build build --target test_vfo_digit_hit
add_executable(test_vfo_digit_hit EXCLUDE_FROM_ALL
    scratch/test_vfo_digit_hit.cpp
    src/vfo_digit_hit.h
)
target_include_directories(test_vfo_digit_hit PRIVATE src)
target_link_libraries(test_vfo_digit_hit PRIVATE Qt6::Core)

# CW Skim unit tests (pure C++, no Qt, no model).  See .scratch/cw-skim/.
#   cmake --build build --target test_skim_spot_rules && ctest --test-dir build -R skim
add_executable(test_skim_spot_rules EXCLUDE_FROM_ALL
    tests/skim/test_skim_spot_rules.cpp
    src/dsp/skim/SkimSpotRules.h
    src/dsp/skim/SkimSpotRules.cpp
)
target_include_directories(test_skim_spot_rules PRIVATE src tests/skim)
set_target_properties(test_skim_spot_rules PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME test_skim_spot_rules COMMAND test_skim_spot_rules)
add_executable(test_skim_signal_finder EXCLUDE_FROM_ALL
    tests/skim/test_skim_signal_finder.cpp
    tests/skim/synth.h
    src/dsp/skim/SkimFft.h
    src/dsp/skim/SkimSignalFinder.h
    src/dsp/skim/SkimSignalFinder.cpp
)
target_include_directories(test_skim_signal_finder PRIVATE src tests/skim)
set_target_properties(test_skim_signal_finder PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME test_skim_signal_finder COMMAND test_skim_signal_finder)
add_executable(test_skim_waterfall EXCLUDE_FROM_ALL
    tests/skim/test_skim_waterfall.cpp
    tests/skim/synth.h
    src/dsp/skim/SkimFft.h
    src/dsp/skim/SkimWaterfall.h
    src/dsp/skim/SkimWaterfall.cpp
)
target_include_directories(test_skim_waterfall PRIVATE src tests/skim)
set_target_properties(test_skim_waterfall PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME test_skim_waterfall COMMAND test_skim_waterfall)
add_executable(test_skim_channelizer EXCLUDE_FROM_ALL
    tests/skim/test_skim_channelizer.cpp
    tests/skim/synth.h
    src/dsp/skim/SkimFft.h
    src/dsp/skim/SkimFftMixed.h
    src/dsp/skim/SkimChannelizer.h
    src/dsp/skim/SkimChannelizer.cpp
)
target_include_directories(test_skim_channelizer PRIVATE src tests/skim)
set_target_properties(test_skim_channelizer PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME test_skim_channelizer COMMAND test_skim_channelizer)
add_executable(test_skim_copy EXCLUDE_FROM_ALL
    tests/skim/test_skim_copy.cpp
    src/dsp/skim/SkimCopy.h
    src/dsp/skim/SkimCopy.cpp
    src/dsp/deepcw/CwToneTracker.h
    src/dsp/deepcw/DeepCwCtc.h
    src/dsp/deepcw/DeepCwCommit.h
    src/dsp/deepcw/DeepCwCommit.cpp
)
target_include_directories(test_skim_copy PRIVATE src tests/skim)
set_target_properties(test_skim_copy PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME test_skim_copy COMMAND test_skim_copy)
# Deep CW decoder pool: needs the model, registered with ctest like deepcw_decoder.
add_executable(test_skim_decoder_pool EXCLUDE_FROM_ALL
    tests/skim/test_skim_decoder_pool.cpp
    tests/skim/synth.h
    src/dsp/skim/SkimCopy.h
    src/dsp/skim/SkimCopy.cpp
    src/dsp/skim/SkimDecoderPool.h
    src/dsp/skim/SkimDecoderPool.cpp
    src/dsp/deepcw/DeepCwSpectrogram.h
    src/dsp/deepcw/DeepCwSpectrogram.cpp
    src/dsp/deepcw/CwToneTracker.h
    src/dsp/deepcw/CwToneTracker.cpp
    src/dsp/deepcw/DeepCwCtc.h
    src/dsp/deepcw/DeepCwCtc.cpp
    src/dsp/deepcw/DeepCwCommit.h
    src/dsp/deepcw/DeepCwCommit.cpp
    src/dsp/deepcw/DeepCwModel.h
    src/dsp/deepcw/DeepCwModel.cpp
)
target_include_directories(test_skim_decoder_pool PRIVATE src tests/skim)
target_link_libraries(test_skim_decoder_pool PRIVATE onnxruntime)
set_target_properties(test_skim_decoder_pool PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
if(LYRA_DEEPCW_ONNX)
    add_test(NAME test_skim_decoder_pool
             COMMAND test_skim_decoder_pool "${_deepcw_dir}" "${_deepcw_stem}")
endif()
add_executable(test_skim_span EXCLUDE_FROM_ALL tests/skim/test_skim_span.cpp src/dsp/skim/SkimSpan.h)
target_include_directories(test_skim_span PRIVATE src tests/skim)
set_target_properties(test_skim_span PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
add_test(NAME test_skim_span COMMAND test_skim_span)
# The whole skimmer (finder + channelizer + decoder pool + spot rules): needs the model.
add_executable(test_skim_engine EXCLUDE_FROM_ALL
    tests/skim/test_skim_engine.cpp
    tests/skim/synth.h
    src/dsp/skim/SkimEngine.h
    src/dsp/skim/SkimEngine.cpp
    src/dsp/skim/SkimWorker.cpp
    src/dsp/skim/SkimWaterfall.cpp
    src/dsp/skim/SkimSignalFinder.cpp
    src/dsp/skim/SkimChannelizer.cpp
    src/dsp/skim/SkimCopy.cpp
    src/dsp/skim/SkimDecoderPool.cpp
    src/dsp/skim/SkimSpotRules.cpp
    src/dsp/deepcw/DeepCwSpectrogram.cpp
    src/dsp/deepcw/CwToneTracker.cpp
    src/dsp/deepcw/DeepCwCtc.cpp
    src/dsp/deepcw/DeepCwCommit.cpp
    src/dsp/deepcw/DeepCwModel.cpp
)
target_include_directories(test_skim_engine PRIVATE src tests/skim)
target_link_libraries(test_skim_engine PRIVATE onnxruntime)
set_target_properties(test_skim_engine PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
if(LYRA_DEEPCW_ONNX)
    add_test(NAME test_skim_engine
             COMMAND test_skim_engine "${_deepcw_dir}" "${_deepcw_stem}")
endif()
# End to end on a real capture.  Registered with ctest when LYRA_SKIM_TEST_WAV
# names the Nov 29 40 m capture (Lyra_IQ_20261129T021817Z_7030000Hz_96000sps_p01.wav).
set(LYRA_SKIM_TEST_WAV "" CACHE FILEPATH "IQ capture for the CW Skim end-to-end test")
add_executable(test_skim_playback EXCLUDE_FROM_ALL
    tests/skim/test_skim_playback.cpp
    src/recorder/IqTap.cpp
    src/recorder/WavStreamWriter.cpp
    src/dsp/skim/SkimEngine.cpp
    src/dsp/skim/SkimWaterfall.cpp
    src/dsp/skim/SkimSignalFinder.cpp
    src/dsp/skim/SkimChannelizer.cpp
    src/dsp/skim/SkimCopy.cpp
    src/dsp/skim/SkimDecoderPool.cpp
    src/dsp/skim/SkimSpotRules.cpp
    src/dsp/deepcw/DeepCwSpectrogram.cpp
    src/dsp/deepcw/CwToneTracker.cpp
    src/dsp/deepcw/DeepCwCtc.cpp
    src/dsp/deepcw/DeepCwCommit.cpp
    src/dsp/deepcw/DeepCwModel.cpp
)
target_include_directories(test_skim_playback PRIVATE src tests/skim)
target_link_libraries(test_skim_playback PRIVATE onnxruntime)
set_target_properties(test_skim_playback PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
if(LYRA_DEEPCW_ONNX AND LYRA_SKIM_TEST_WAV)
    add_test(NAME test_skim_playback
             COMMAND test_skim_playback "${_deepcw_dir}" "${_deepcw_stem}" "${LYRA_SKIM_TEST_WAV}"
                     60 "${CMAKE_SOURCE_DIR}/data/dxcc_prefix.csv")
endif()
# Skim spot colour and click on the real SpotStore (ticket 06).  Real Prefs on
# a temp QSettings; link stubs stand in for the radio (see the test).
add_executable(test_skim_spot_colour EXCLUDE_FROM_ALL
    tests/skim/test_skim_spot_colour.cpp
    src/spotstore.h
    src/spotstore.cpp
    src/bands.cpp
    src/dxcc.h
    src/dxcc.cpp
    src/prefs.h
    src/prefs.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp
    src/palettes.cpp
    src/grid.cpp
    src/win_perf.cpp
    src/backup.cpp
    src/rig/RigScope.cpp
    src/rig/RigRegistry.cpp
    src/rig/RadioCapabilities.cpp
    src/hardware/HardwareCatalog.cpp
)
target_include_directories(test_skim_spot_colour PRIVATE src tests/skim)
target_link_libraries(test_skim_spot_colour PRIVATE Qt6::Core Qt6::Gui)
add_test(NAME test_skim_spot_colour COMMAND test_skim_spot_colour)

# Which radio is selected at launch (src/rig/RigRegistry.cpp).
add_executable(test_rig_seed EXCLUDE_FROM_ALL
    tests/rig/test_rig_seed.cpp
    src/rig/RigRegistry.cpp
    src/rig/RadioCapabilities.cpp
    src/hardware/HardwareCatalog.cpp
)
target_include_directories(test_rig_seed PRIVATE src)
target_link_libraries(test_rig_seed PRIVATE Qt6::Core)
add_test(NAME test_rig_seed COMMAND test_rig_seed)
# Worked spots on the real SpotStore: SDRLogger+ marks them over the Combo
# link (CONTEXT.md, "Worked spot").  Same link stubs as the Skim colour test.
add_executable(test_spot_worked EXCLUDE_FROM_ALL
    tests/spots/test_spot_worked.cpp
    src/spotstore.h
    src/spotstore.cpp
    src/bands.cpp
    src/dxcc.h
    src/dxcc.cpp
    src/prefs.h
    src/prefs.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp
    src/palettes.cpp
    src/grid.cpp
    src/win_perf.cpp
    src/backup.cpp
    src/rig/RigScope.cpp
    src/rig/RigRegistry.cpp
    src/rig/RadioCapabilities.cpp
    src/hardware/HardwareCatalog.cpp
)
target_include_directories(test_spot_worked PRIVATE src tests/skim)
target_link_libraries(test_spot_worked PRIVATE Qt6::Core Qt6::Gui)
add_test(NAME test_spot_worked COMMAND test_spot_worked)
# The mode and dial a click on a spot leaves, on the real SpotStore, and which
# spots the display takes (its sources).  Same link stubs as above.  And the CW
# sideband a TCI program's "CW" leaves, on TciServer's own function.
lyra_cut_source(spot_tune_test/mode_from_tci_server.inc src/tci_server.cpp
    "QString TciServer::fromTciMode(" "\n}\n")
add_executable(test_spot_tune EXCLUDE_FROM_ALL
    tests/spots/test_spot_tune.cpp
    src/spotstore.h
    src/spotstore.cpp
    src/bands.cpp
    src/dxcc.h
    src/dxcc.cpp
    src/prefs.h
    src/prefs.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp
    src/palettes.cpp
    src/grid.cpp
    src/win_perf.cpp
    src/backup.cpp
    src/rig/RigScope.cpp
    src/rig/RigRegistry.cpp
    src/rig/RadioCapabilities.cpp
    src/hardware/HardwareCatalog.cpp
)
target_include_directories(test_spot_tune PRIVATE src tests/skim ${CMAKE_CURRENT_BINARY_DIR}/spot_tune_test)
target_link_libraries(test_spot_tune PRIVATE Qt6::Core Qt6::Gui)
add_test(NAME test_spot_tune COMMAND test_spot_tune)
# Split from a spot's comment ("UP 2"), and instant replay's buffer.
add_executable(test_spot_split EXCLUDE_FROM_ALL tests/spots/test_spot_split.cpp src/bands.cpp)
target_include_directories(test_spot_split PRIVATE src tests/skim)
target_link_libraries(test_spot_split PRIVATE Qt6::Core)
add_test(NAME test_spot_split COMMAND test_spot_split)
add_executable(test_instant_replay EXCLUDE_FROM_ALL tests/audio/test_instant_replay.cpp)
target_include_directories(test_instant_replay PRIVATE src tests/skim)
add_test(NAME test_instant_replay COMMAND test_instant_replay)
# DX cluster feeder against a fake node on loopback: login prompt, split
# lines, spot parsing, off clears its spots.
#   ctest --test-dir build -R dxcluster_feeder
add_executable(test_dxcluster_feeder
    tests/spots/test_dxcluster_feeder.cpp
    src/dxcluster_feeder.h
    src/dxcluster_feeder.cpp
    src/spotstore.h
    src/spotstore.cpp
    src/bands.cpp
    src/dxcc.h
    src/dxcc.cpp
    src/prefs.h
    src/prefs.cpp
    src/net/Ipv4.h src/net/Ipv4.cpp src/net/Resolve.h src/net/Resolve.mm
    src/net/TcpSocket.h src/net/TcpSocket.cpp
    src/palettes.cpp
    src/grid.cpp
    src/win_perf.cpp
    src/backup.cpp
    src/rig/RigScope.cpp
    src/rig/RigRegistry.cpp
    src/rig/RadioCapabilities.cpp
    src/hardware/HardwareCatalog.cpp
)
target_include_directories(test_dxcluster_feeder PRIVATE src tests/skim)
target_link_libraries(test_dxcluster_feeder PRIVATE Qt6::Core Qt6::Gui "-framework CoreFoundation")
add_test(NAME dxcluster_feeder COMMAND test_dxcluster_feeder)
# The DXCC prefix check behind the Skim spot rule, on Lyra's own prefix table.
add_executable(test_skim_dxcc_prefix EXCLUDE_FROM_ALL
    tests/skim/test_skim_dxcc_prefix.cpp
    src/engine/SkimDxcc.h
    src/engine/SkimDxcc.cpp
    src/dxcc.h
    src/dxcc.cpp
)
qt_add_resources(test_skim_dxcc_prefix "skim_dxcc_data"
    PREFIX "/data"
    BASE "${CMAKE_CURRENT_SOURCE_DIR}/data"
    FILES
        data/dxcc_prefix.csv
)
target_include_directories(test_skim_dxcc_prefix PRIVATE src tests/skim)
target_link_libraries(test_skim_dxcc_prefix PRIVATE Qt6::Core)
add_test(NAME test_skim_dxcc_prefix COMMAND test_skim_dxcc_prefix)

# Swift-only Phase 1 mapping — EngineHost

**Project:** Lyrae, Swift-only (design `docs/superpowers/specs/2026-11-25-swift-only-lyrae-design.md`, §7 and §8 Phase 1)
**Status:** draft for signature (section 12). Decisions the user has already made are written as decided; everything
marked **proposal** waits for the signature.
**Operator:** the user (git user `op`), signing for Rick (N8SDR) as in the design's §12
**Implementor:** Claude (Anthropic)
**Started:** 2026-11-26
**Reference:** today's Lyrae (design §12 ruling): branch `swift-only` at `d2881e3` plus the Phase 0 Task 6 working tree.
Task 6 adds 67 lines near the top of `src/main.cpp`, so every `main.cpp` line below assumes Task 6 has landed.
`mw:` is `src/mainwindow.cpp`, `Console.mm` is `src/bridge/LyraEngineFacadeConsole.mm`.
**Governing rules:** `docs/RULES.md` Rules 4, 6, 7, 12, 13, 14, 19, 20, 21, 23
**Plan:** `docs/superpowers/plans/2026-11-25-swift-only-phase0.md`, Task 7. Phase 1's own plan is written from this
document once it is signed.

---

## 1. Scope

Phase 1 moves the services MainWindow's constructor builds (`mw:729-2749`) into a new `EngineHost`
(`src/engine/EngineHost.{h,cpp}`), one group per step, until MainWindow is no longer constructed. It changes no DSP
and no wire behaviour. Each step ends in a working app, a DMG and the user's go-ahead (Rule 4).

**Decided by the user (2026-11-26):**
- **Streamline for macOS and Swift.** In the user's words: "we're going to streamline this for macOS and Swift".
  Qt-only and Windows-only features are not carried over unless this document keeps them by name.
- **CatServer ×3 is DROP.** It is not moved; it goes with MainWindow at 1a.5c. This differs from the signed design,
  whose §7 and §8 1a.4 list "CAT ×3" as moved.
- **`shutdownServices()` is added empty at a new step 1a.0** (the EngineHost skeleton). Each later step adds its own
  service's stop.
- **1a.3 is split** into 1a.3a, 1a.3b, 1a.3c and 1a.3d (section 3).

**Steps:**

| Step | Content | Bench |
|---|---|---|
| 1a.0 | EngineHost skeleton, built where MainWindow is built; empty `shutdownServices()` first in handler-1 | receive-only |
| 1a.1a | Bands, BandPlan, StatusBus, ActiveFrontEndModel, TunerMemory, GenSlots, TimeStations, QsoTracker, backup auto-snapshot | receive-only + 30-minute soak |
| 1a.1b | SpotStore and feeders, QrvClient, TimeSync, SolarService, NcdxfFollow, WxService routing, CompanionLauncher | receive-only; quit check: QRV shows QRT after quit |
| 1a.1c | RecorderEngine, SessionConverter (the TX lockouts stay until 1a.3c) | receive-only; quit check: quitting while recording writes the manifest |
| 1a.2 | ConnectionController | connect/disconnect from console and Settings; watchdog; App Nap hold |
| 1a.3a | One MeterModel and the AGC floor provider | receive-only; `[compose] meter_models` 2 → 1 |
| 1a.3b | XvtrSlots, BandMemory (MemoryStore dropped, D11) | user keyed bench |
| 1a.3c | The four TX rack models, RX EqModel, ClipBank, VoiceKeyer, CwMacroModel, EssbCoachModel, PracticeLoop, the RX record tap, the converter lockouts | user keyed bench; quit check: practice stop logs before the stream close |
| 1a.3d | Re-hosted QML-only engine logic, CTUN persistence | receive-only |
| 1a.4 | TciServer, SerialPtt, SerialCwKey | user keyed bench by TCI and serial; quit while keyed by each leaves the radio unkeyed |
| 1a.5a | Legacy Settings on `src/legacy/LegacySettingsHost` | receive-only + Settings walk-through |
| 1a.5b | Native About Lyrae, Reveal Log, notifications | receive-only |
| 1a.5c | MainWindow no longer constructed | as the design's 1a.5 bench |

**Decided** (user, 2026-11-26): steps 1a.0 and 1a.3a–1a.3d with the services listed in them, and CatServer's DROP. Steps
1a.2 and 1a.5c come from the signed design. **Proposals:** the services placed in 1a.1a–1a.1c, 1a.4 and 1a.5a–1a.5b,
every DROP and UI status other than CatServer, the benches' quit checks, and D1–D10 (sections 3, 8 and 9).

Signing this document is the Rule 13 green light for writing the Phase 1 plan, and for the files in section 2 only.
Each commit still needs an explicit "commit it" (Rule 12).

## 2. Files

| File | Change | Step |
|---|---|---|
| `src/engine/EngineHost.h`, `.cpp` | New: parentless QObject, no QtWidgets; owns the moved services; `shutdownServices()`; `radioLayerReady` | 1a.0 on |
| `src/engine/ConnectionController.h`, `.cpp` | New: every connect, disconnect and rig-switch path, the watchdog, `radioRunning()`, the App Nap hold | 1a.2 |
| `src/main.cpp` | Build EngineHost before the facade (`:1573`); hand it to MainWindow until 1a.5c; `shutdownServices()` in handler-1; delete `obsMeterModel` at 1a.3a; at 1a.5c remove `win` | 1a.0, 1a.3a, 1a.5c (handler-1 and `shutdownServices()` grow at each step that adds a stop) |
| `src/mainwindow.h`, `.cpp` | Each moved block is deleted from the constructor, which takes the service from the host instead; unbuilt at 1a.5c and kept in the tree as the A/B checkpoint | 1a.1a–1a.5c |
| `src/legacy/LegacySettingsHost.h`, `.cpp` | New: builds and shows `SettingsDialog` on host services, with null dropped services | 1a.5a |
| `src/settingsdialog.cpp` | Rows for dropped features hidden; Settings → Open through ConnectionController | 1a.2, 1a.5a |
| `src/bridge/LyraEngineFacadeConsole.mm`, `src/bridge/ObservatoryWindow.mm` | Take the host instead of the window (`attachHostWindow` `Console.mm:287`, `openSettings` `:1203`, `lyra_set_observatory_host` `ObservatoryWindow.mm:59`) | 1a.0, 1a.5c |
| `Observatory/**` | About Lyrae, Reveal Log, `UNUserNotificationCenter` alerts | 1a.5b |
| `CMakeLists.txt` | New sources; `mainwindow.*` out of the build at 1a.5c | each step |
| `docs/architecture/composition_parity.txt` | Classification list (Phase 0 Task 8), updated per step | each step |
| `docs/architecture/PARITY_CHECKPOINTS.md` | One section per new component | each step |

If a step finds it needs another file, it stops and asks first.

## 3. Components

All services are built on the main thread with MainWindow as parent unless noted. MainWindow is parentless
(`mainwindow.h` default `parent = nullptr`) and never deleted, so "dtor" under *shutdown today* means "never runs".
QML never loads in the hybrid build, so every QML-only feed is already dead today.

### 1a.0 — skeleton

| Piece | Today | After |
|---|---|---|
| EngineHost | — | Built in `main.cpp` after WxService (`:1563`) and **before** `obsMeterModel` and the facade (`:1573-1574`), so at 1a.3a the facade can take the host's single MeterModel instead of `obsMeterModel` (proposal). That is also before `new lyra::ui::MainWindow(` (`:1580`) and `profiles->applyDefaultAtStartup(` (`:1741`). Parentless, never destroyed. MainWindow's constructor takes it as an argument. |
| `shutdownServices()` | — | Empty, called first in handler-1 (`main.cpp:1006`). Idempotent. |

### 1a.1a — non-TX state (proposal)

| Service | Built at | Connects to | Thread | Shutdown today → after | QML-only feeds |
|---|---|---|---|---|---|
| Bands | `mw:854` | EibiStore arg (dropped) | main | none → none | Band panel |
| BandPlan | `mw:859` | out-of-band advisory (`mw:2602-2626`); facade `bandPlan()` `Console.mm:360`, `:723` | main | none → none | panadapter overlay |
| StatusBus | `mw:863` | `message` → status bar; posters TimeSync `mw:959-968`, own-call `:1380`, `rptDropped` `:2598-2601`, advisories `:2602-2626`; facade `statusBus()` `Console.mm:314`; `main.cpp` digital-drive announce (`:2343-2360`, through `win->statusBus()` `:2355`) | main | none → none | QML `Status.show` |
| ActiveFrontEndModel | `mw:795`, with `p2Bridge_` | P1 stream signals; P2 signals only if `p2_` (`ActiveFrontEndModel.cpp:22`) | main | none → none | front-end controls |
| TunerMemory | `mw:1036` | SettingsDialog arg | main | none → none | Tuner panel |
| GenSlots | `mw:980` | `aboutToTune` → deactivate from TimeStations, MemoryStore, XvtrSlots (`mw:1002-1004`); from 1a.1a until 1a.3b the MemoryStore and XvtrSlots connections stay in MainWindow's constructor, using the host's GenSlots | main | none → none | `Gen.deactivate()` on band recall (`BandPanel.qml:52`), re-hosted at 1a.3d |
| TimeStations | `mw:992` | `aboutToTune` (`mw:1002`) | main | none → none | GEN TIME button |
| QsoTracker | `mw:1083` | no C++ connection; fed only from QML (`QsoTrackerPanel.qml:38-52`) | main | none → none | entirely QML-fed |
| backup auto-snapshot | `mw:2734` `autoSnapshotOnLaunch()` | — | main | — | — |

ActiveFrontEndModel is built with a null P2 bridge from 1a.1a. That is safe: the P2 connections are guarded by
`if (p2_)` (`ActiveFrontEndModel.cpp:22`), and `p2Active()` returns false for a null bridge (`:40-43`), which guards
every other `p2_->` use (`:51-90`). HL2 behaviour is unchanged; the P2 front end is the dropped Protocol 2 path.

### 1a.1b — network and companion services (proposal)

| Service | Built at | Connects to | Thread | Shutdown today → after | QML-only feeds |
|---|---|---|---|---|---|
| SpotStore | `mw:1359` | `ownCallSpotted` → tray + status (`mw:1369-1391`); TciServer arg (`:1397`); facade `spotStore()` `Console.mm:348`, `:702`, `:751`, `:950`, `:967` | main | none → none | panadapter spots |
| SpotHoleFeeder | `mw:1363` | feeds SpotStore | main | none → none | — |
| DxClusterFeeder | `mw:1366` | feeds SpotStore | main | none → none | — |
| QrvClient | `mw:2534` | `syncQrv` on stream/engine/P2 signals (`mw:2542-2561`); QrvPanel (UI, `mw:3620`) | main; `flushQrtBlocking` (`QrvClient.cpp:322`) calls `postQrt(true, …)` (`:328`; defined `:282`), which spins a nested `QEventLoop` (`:298-304`) | QRT flush only in `closeEvent` (`mw:7215`), which does not run → **QRT flush in `shutdownServices()`** (D1) | — |
| TimeSync | `mw:946` | `result`/`failed`/`resyncDone` → StatusBus + QMessageBox (`mw:947-972`) | main | none → none | header clock menu (UI) |
| SolarService | `mw:2533` | SolarPanel (UI, `mw:3719`) | main | none → none | — |
| NcdxfFollow | `mw:2578` | QSYs the stream; SolarPanel | main | none → none | — |
| WxService (routing) | `main.cpp:1563` (stays there) | `toast` → tray (`mw:5554`), `chime` (`mw:5568`); WxIndicator (UI, `mw:5552`) | main | none → none | — |
| CompanionLauncher | `mw:2569` | `ProfileManager::userLoaded` → `launchFor` (`mw:2572`); startup `launchDetached` stays in `main.cpp:2585-2604` | main | none → none | — |

TimeSync's placement here is the implementor's (the design groups it with NCDXF and solar; the user's 1a.1b list does
not name it). Its QMessageBoxes are open question 4.

### 1a.1c — recorder (proposal)

| Service | Built at | Connects to | Thread | Shutdown today → after | QML-only feeds |
|---|---|---|---|---|---|
| RecorderEngine | `mw:898` | `error`, `snapshotDue` → QML grab (dropped, design §5 call 5), `settingsRequested`, can-record probes (one reads `p2Bridge_`); EssbCoach `setRecorder`; RX tap (1a.3c) | main + writer `std::thread` (`RecorderEngine.cpp:291`) | dtor `:147` → `stop()` `:305` + `finalizeManifest()` `:316` never runs → **stop + manifest in `shutdownServices()`** (D1) | Recorder panel |
| SessionConverter | `mw:924` | `finished`/`error`; TX probe + lockout `mw:926-927` (1a.3c) | main + ffmpeg `QProcess` | none → none | `Converter` context |

### 1a.2 — ConnectionController (from the design; rows marked proposal are not)

| Piece | Today | After |
|---|---|---|
| `onStartStop` | `mw:5719`; callers: toolbar Start, CAT `startRequested`/`stopRequested` (`mw:2509-2514`), TCI `startRequested` (`mw:2522-2524`) | ConnectionController. From 1a.2 until 1a.5c the CAT lambdas, still in MainWindow, call ConnectionController's `onStartStop` and `radioRunning()` (proposal); they go with CatServer at 1a.5c |
| `radioRunning()` | `mw:5714-5717`: `st->isRunning() \|\| p2Bridge_->isRunning()` (merge `a0866f4`: P1 **or** P2); used by the CAT and TCI start/stop handlers (`mw:2510`, `:2513`, `:2523`) | ConnectionController carries it, and the TCI and CAT handlers call it. It keeps the P2 half while P2RxBridge exists in MainWindow; at 1a.5c it becomes `st->isRunning()` (proposal) |
| `beginConnect` | `mw:5761`; callers: facade `connectRadio` (`Console.mm:1022`, `:1045`, `:1075`); `main.cpp` auto-connect (`:2530-2558`), which waits on `docksReady` and is dead in the hybrid | ConnectionController; the `main.cpp` auto-connect does not move and is deleted at 1a.5c (proposal, section 3 1a.5) |
| `scanAndOpenFirst` | `mw:5897` | ConnectionController |
| watchdog | `armConnWatchdog` `mw:5953` (8 s, `QMessageBox::warning` at `:5972`), `disarmConnWatchdog` `:5983` | signal shown inline by the console (D6) |
| `updateConnState` | `mw:5987`; `setStreamingActivity` `:5996` (the only App Nap hold); `setSuppressLocalTxBadge` `:6060` | ConnectionController; the badge suppression is always false (D5) |
| rig switch | `switchRig` `mw:4709`; SettingsDialog `requestRigSwitch` → `switchRig`, queued (`mw:4076-4095`) | ConnectionController, keeping the `txDisplayActive` guard and `--await-primary` |
| rig registry on discovery | `radioFound` → `ensureRig` (`mw:814`) | ConnectionController |
| Settings → Open | `settingsdialog.cpp:4847` `stream_->open(ip)` (P1) and `:4802` `p2_->open` (P2, dropped) bypass `beginConnect` | through ConnectionController (D7) |
| facade radio-layer poll | `Console.mm:992` waits on `lyra::wire::prn` | `radioLayerReady` signal |

Thread: main. Shutdown: handler-2's `stream->close()` (`main.cpp:1146`), unchanged.

### 1a.3a — one MeterModel (decided split)

| Service | Built at | Connects to | Thread | Shutdown today → after | QML-only feeds |
|---|---|---|---|---|---|
| MeterModel | `mw:1011` and `main.cpp:1573` (`obsMeterModel`, `#if LYRA_OBSERVATORY`) | `setP2Bridge` `mw:1016` (removed at 1a.5c); **AGC floor provider** `mw:1029`; TCI `setMeterModel` `mw:1404`; facade meter callback | main | none → none | meter panel |

After 1a.3a one instance exists; `obsMeterModel` is deleted. `[compose] meter_models` goes 2 → 1, and
`agc_floor_provider=1` must hold.

### 1a.3b — tuning state that changes TX (decided split)

| Service | Built at | Connects to | Thread | Shutdown today → after | QML-only feeds | Why keyed bench |
|---|---|---|---|---|---|---|
| XvtrSlots | `mw:983` | registers into the stream in its own ctor (`xvtrslots.cpp:32`); `setAttApply` through `p2Bridge_` (`mw:985`); `reapplyStoredGain` (`:989`); `aboutToTune` (`:1004`) | main | none → none | `Xvtr` context, transverter tab | DDS, PA overlay, RX-only TX block in HL2Stream; `attApply` becomes a no-op (D4) |
| BandMemory | `mw:976` | stream frequency signals; facade `bandMemory()` `Console.mm:293` | main | none → none | `BandMemory.recallFreq` (BandPanel) | restores per-band TX drive (`bandmemory.cpp:370-383`) |
| MemoryStore | `mw:996` | `aboutToTune` (`mw:1003`); SettingsDialog arg | main | none → none | Mem button, `MemoryRecallPopup.qml` | recall sets split, RPT, CTCSS, FM burst (`memorystore.cpp:107-122`) |

### 1a.3c — the TX audio chain and keyers (decided split)

| Service | Built at | Connects to / hooks | Thread | Shutdown today → after | QML-only feeds |
|---|---|---|---|---|---|
| EqModel (TX) | `mw:1040` | `txeq/state` restore/persist (save gated by `deskApplyQuiet()` `mw:1063`); `main.cpp` `SendpTxEqProcessor` registration, profile capture/apply, refreshModified | main; `txProcessCb` on the cm TX thread | none → none | rack editor |
| SpeechModel | `mw:1174` | `txspeech/state` (`mw:1184`); as above | as above | none → none | rack editor |
| CombinatorModel | `mw:1195` | `txcombinator/state` (`mw:1207`); as above | as above | none → none | rack editor |
| PlateModel | `mw:1237` | `txplate/state` (`mw:1247`); as above | as above | none → none | rack editor |
| EqModel (RX) | `mw:1148` | `setRxEqEngine` (`mw:1150`); `rxeq/state` | main; WdspEngine audio path | none → none | RX EQ editor |
| ClipBank + VoiceKeyer | `mw:1090-1091` | `setKeyFn` → `requestMox(on, PttSource::Keyer)` (`mw:1100`); `setBlockedFn` (`:1104`); `SendpTxMicRecordTap`/`SendpTxClipInject` (`:1116-1117`); unhook on `destroyed` (`:1120-1123`) | hooks on the cm TX thread | unhook never runs → **keyer unhook in `shutdownServices()`** | voice keyer panel |
| CwMacroModel | `mw:1077` | keys CW through `stream_->sendCw`; TCI `setCwMacros` (`mw:1408`) | main | none → none | CW console |
| EssbCoachModel | `mw:1222` | engine, recorder, frequency; DeskLink availability (dropped) | main; taps on engine threads while active | none → none | coach dock |
| PracticeLoop | `mw:1298` | rack edits, stream MOX/VOX/running, Prefs mode; **`aboutToQuit` → `stop` (`mw:1339`)**; keyer `setLockoutFn` (`:1343`); coach `setTxEdgesProvider` (`:1351`) | main + refuse fn on the cm TX thread | stop runs after the stream close → **in `shutdownServices()`, before the stream close** (D2) | practice dock |
| RX record tap | `mw:1134` `setRxRecordTap` | clip recorder + RecorderEngine | WdspEngine audio thread | `wdspEngine->shutdown()` (handler-4) → unchanged | — |
| converter lockouts | `mw:926-927` (`setTxActiveProbe`, `setTxLockout` → `setConvertLockout`) | — | main | none → none | — |

The rack models stay ahead of `applyDefaultAtStartup` (section 5). PracticeLoop's own `aboutToQuit` connection
(`mw:1339`) is removed when its stop moves into `shutdownServices()`, so it does not run twice.

### 1a.3d — re-hosted QML-only logic (decided split)

| Logic | Today | After |
|---|---|---|
| Sample-rate three-way apply | `ModeFilterPanel.qml:69-76` (startup copy in `main.cpp`'s deferred start) | EngineHost |
| `Gen.deactivate` on band recall | `BandPanel.qml:52` | EngineHost, on BandMemory recall |
| Zero beat | `TuningPanel.qml:414-420` | EngineHost |
| CW decoder config | `CwDecoderPanel.qml:208-223` | EngineHost |
| CTUN persistence | restore `main.cpp:2508`; persist in a toolbar chip lambda (`mw:5125`, `ui/ctunEnabled`) | a plain connection on `ctuneChanged` |

### 1a.4 — keying servers (proposal)

| Service | Built at | Connects to | Starts | Thread | Shutdown today → after | QML-only feeds |
|---|---|---|---|---|---|---|
| TciServer | `mw:1397` (prefs, stream, engine, spots) | `setMeterModel` `mw:1404`, `setCwMacros` `:1408`, `setDeskLink` `:1410` (dropped); `remoteLockChanged` (`:2472`); `startRequested` → `onStartStop` (`:2522`) | `mw:2528` if enabled | main (`QWebSocketServer`) | dtor `tci_server.cpp:458` → `stop()` `:614` (releases TCI TX, `:638`) never runs → **first in `shutdownServices()`** | TCI status chip |
| SerialPtt | `mw:2483` | `statusMessage` (`mw:2485`) | own ctor (`SerialPtt.cpp:22`) | main (poll `QTimer`) | dtor `:25` → `stop()` `:99` unkeys (`:103`) never runs → **in `shutdownServices()`** | — |
| SerialCwKey | `mw:2492` | `statusMessage` (`mw:2494`) | own ctor (`SerialCwKey.cpp:22`) | main (poll `QTimer`) | dtor `:25` → `stop()` `:98` never runs → **in `shutdownServices()`** | — |

Ordering: TciServer needs SpotStore (1a.1b), MeterModel (1a.3a) and CwMacroModel (1a.3c) first.

`TciServer::stop` still checks `desk_` (`tci_server.cpp:635`), as does the client-disconnect path (`:713`); with
DeskLink unconstructed the pointer is null and the checks are false. Phase 5 removes them.

### 1a.5a–1a.5c — MainWindow retired (1a.5c from the design; 1a.5a and 1a.5b proposals)

| Piece | Today | After | Step |
|---|---|---|---|
| Legacy Settings | `ensureSettingsDialog` (`mw:4076`) builds `SettingsDialog` with 26 arguments, among them `usbBcd_`, `eibi_`, `catServers_`, `p2Bridge_`, `desk_` | `src/legacy/LegacySettingsHost` builds it on host services; dropped services are null and their rows hidden (**proposal**; open question 1) | 1a.5a |
| About Lyrae, Reveal Log | Qt menus in `buildMenus` (`mw:3882`) | native menu items | 1a.5b |
| Weather and own-call alerts | weather `toast` → tray (`mw:5554`), `chime` (`:5568`); own-call → tray + status (`mw:1369-1391`) | `UNUserNotificationCenter` (D8) | 1a.5b |
| MainWindow | `main.cpp:1580` | not constructed; files kept unbuilt | 1a.5c |

**Still reaching the window from `main.cpp`, re-pointed or removed at 1a.5c** (every `win`/`winRef` use found on the
current tree; the Phase 1 plan re-checks with a grep):
- `winRef = win` for handler-1 (`:1005`, `:1582`);
- `hidVfo->bind(win, …)` `:1584` (HidVfoWheel is DROP);
- `win->show()` (`:1602`, `:1618`, `:1806`, `:2565`), the hidden-window show and the `#if !LYRA_OBSERVATORY` reveals;
- `QTimer::singleShot(2000, win, …)` `:1627`, and the `singleShot(500, win, …)` safe-boot/layout-reset prompts with `QMessageBox box(win)` (`:1663-1664`, `:1676-1679`),
  which need a native replacement or the host as context;
- `lyra_set_observatory_host(win)` `:1593` → the host;
- `startSingleInstanceServer(…, win, …)` `:1595`/`:1599` (QLocalServer parent) → the host;
- the deferred-start capture `:1767`;
- the digital-drive announce through `win->statusBus()` `:2355`, and `win` as its connection context (`:2369-2373`) →
  the host;
- `win->docksAreReady()` in the noise re-apply (`:2499`) and the auto-connect (`:2550`), and `win->beginConnect` (`:2548`);
- the `gatherTxSafetySnap(stream, prefs, win)` read (`:1749`, Phase 0 Task 6) → the host;
- `winRef->p2Bridge()` in handler-1 `:1032-1036` → removed (P2 dropped);
- the noise-profile re-apply on `docksReady` (`:2485-2506`) and the auto-connect on `docksReady` (`:2530-2558`) →
  **deleted, no behaviour change (proposal)**: `docksReady` never fires in the hybrid. The `[startup] docks ready`
  line (`mw:3058`) is absent from both `t4-launch.log` and `t5-launch.log`, and both launches connected through the
  console's own scan (`[console] scan found`).

The TUN drive-mode orchestrator stays in `main.cpp` (`:1488` on), because Phase 2's TxController needs it
(**proposal**).

**Dropped, not moved (proposal, section 9):** P2RxBridge (`mw:792-806`), EibiStore (`mw:1007`), MemoryStore (`mw:996`, D11), DeskLink and its block
(`mw:1409-2471`, including `setCwEdgeHook` `:2349`), UsbBcd (`mw:2583`), HidVfoWheel (`main.cpp:1579`), the
QSystemTrayIcon (`mw:1377`, `:5557`), UpdateChecker (`mw:5586-5601`), CatServer ×3 (`mw:2502-2516`).

The CW edge hook: today it is set whenever the stream exists (`mw:2349`), and its queued lambda returns at once unless a
desk is attached and is not the host (`mw:2351`), so with no desk it does nothing. With DeskLink unconstructed the hook
is never set, and `HL2Stream::noteCwEdge` calls it only `if (hook)` (`hl2_stream.cpp:5694-5703`). Same behaviour.

`lyra::deskApplyQuiet()` still gates the rack persistence (`mw:1063`, `:1184`, `:1207`, `:1247`). With no desk it is
always false, which is today's behaviour; Phase 5 removes it.

## 4. Threading

Unchanged. Every moved service stays on the main thread. The threads that exist today keep their owners:
- the cm TX thread runs the rack processors and the keyer hooks (lock-free atomics, `mw:1114-1123`);
- RecorderEngine's writer `std::thread` (`RecorderEngine.cpp:291`), joined by `stop()`;
- WdspEngine's audio thread (the RX record tap), stopped by `wdspEngine->shutdown()` in handler-4;
- SessionConverter's ffmpeg `QProcess`.

EngineHost adds no thread. `flushQrtBlocking` (`QrvClient.cpp:322`) calls `postQrt(true, …)` (`:328`; defined `:282`), which spins a nested `QEventLoop` (`:298-304`) from aboutToQuit.
Whether it still spins once the main loop has exited is unverified; the 1a.1b quit check ("QRV shows QRT after quit")
settles it.

## 5. Construction order

1. `main.cpp` builds the engine, Prefs and ProfileManager as today, then WxService (`:1563`).
2. **EngineHost** comes next (proposal), ahead of the facade. Today `obsMeterModel` (`:1573`) is passed to
   `lyra_create_engine_facade` (`:1574`) before MainWindow exists (`:1580`), so the single MeterModel of 1a.3a has to
   exist before the facade is created. Building the host here from 1a.0 avoids moving the facade later.
3. Until 1a.3a, `obsMeterModel` and the facade (`:1573-1574`); from 1a.3a the facade takes the host's MeterModel.
4. **EngineHost takes MainWindow's place as the composition root**, before `profiles->applyDefaultAtStartup(`
   (`:1741`). Until 1a.5c, MainWindow is still built at `:1580` and takes its services from the host.
5. Inside EngineHost, the moved services keep MainWindow's order. In particular:
   - the four rack models are built in EngineHost's constructor, so they exist before `applyDefaultAtStartup`
     (checked by `[compose] rack_*=1` and by the Task 6 static scan's guard 3);
   - TciServer comes after SpotStore, MeterModel and CwMacroModel.
6. The `[compose]` rack fields are captured, then `applyDefaultAtStartup` (`:1741`), then the `[txsafety]` and
   `[compose]` lines (`:1748`), then the deferred start (`:1767`).

## 6. Shutdown order

aboutToQuit handlers in connection order, after Phase 1:

1. the 10 s watchdog (`main.cpp:987`);
2. **handler-1** (`main.cpp:1006`): first `shutdownServices()`, in this order (**proposal**):
   1. TCI stop (releases a TCI-held MOX);
   2. serial PTT stop (unkeys);
   3. serial CW key stop;
   4. QRV QRT flush (`flushQrtBlocking(2500)`);
   5. practice stop;
   6. keyer unhook;
   7. recorder stop and manifest.

   Then handler-1's existing steps: `registerTxIqSource({})`, `registerTxControl({})`. The P2 close (`:1032-1036`) is
   removed at 1a.5c.
3. handler-2 `stream->close()` (`main.cpp:1146`);
4. handler-3 `delete micSource` (`:1160`);
5. handler-4 `destroy_cmaster`, `destroy_xmtr`, `wdspEngine->shutdown()` (`:1196`);
6. handler-PA `ivacTerminatePortAudio()` (`:1213`);
7. the facade's `-invalidate` (`ObservatoryWindow.mm:71`) and the `ui/gfxStartupPending` clear (`main.cpp:1654`).

After `app.exec()` (`:2628`): `g_shutdown_complete` (`:2636`), then `delete wdspEngine` (`:2644`, from the merge), then
`app`'s children. **EngineHost is never destroyed**: it is parentless and outlives `destroy_cmaster`, so no service
destructor runs against a torn-down engine. Every `shutdownServices()` step is idempotent.

PracticeLoop's own `aboutToQuit` → `stop` (`mw:1339`) is removed at 1a.3c, when its stop moves into `shutdownServices()`
(section 3); UsbBcd's (`usb_bcd.cpp:100`) goes with its owner.

## 7. Call sites

| Caller | Today | After |
|---|---|---|
| `main.cpp` | `win` (section 3, 1a.5) | the host |
| facade `attachHostWindow` | `Console.mm:287`: `bandMemory()` `:293`, `p2Bridge()` `:295`, `statusBus()` `:314`, `spotStore()` `:348`, `bandPlan()` `:360` (accessors `mainwindow.h:131`, `:141-144`) | the host's accessors; every `host->p2Bridge()` use (`Console.mm:86`, `:295`, `:1010`, `:1085`) removed |
| facade connect | `beginConnect` `Console.mm:1022`, `:1045`, `:1075` | ConnectionController |
| facade `openSettings` | `Console.mm:1203` → `MainWindow::openSettings` (`mw:4143`) | LegacySettingsHost |
| facade quit | `quitApplication` `Console.mm:1209` | unchanged |
| `ObservatoryWindow.mm` | `#include "mainwindow.h"` (`:9`), `lyra_set_observatory_host` (`:59`) | the host |
| SettingsDialog | constructor arguments (`mw:4076-4095`); Open (`settingsdialog.cpp:4802`, `:4847`) | host services; ConnectionController |
| Task 6 snapshot | `gatherTxSafetySnap(stream, prefs, win)` in `main.cpp`, reading `win->tciServer()`, `catServers()`, `serialPtt()`, `serialCwKey()` | the host's accessors (D10) |

## 8. Declared deviations

Every row is 🔴 until signed.

| # | Deviation | Today | After |
|---|---|---|---|
| D1 | The service stops really run at quit | TCI, serial, recorder stops, keyer unhook and the QRT flush never run (MainWindow is never deleted; `closeEvent` does not run) | `shutdownServices()` runs them first in handler-1 |
| D2 | Practice stop runs before the stream close | `mw:1339` runs after handler-2 and handler-4 | step 5 of `shutdownServices()` |
| D3 | Status text goes to StatusBus | services post to `statusBar()->showMessage` (`mw:2475`, `:2486`, `:2495`) | StatusBus, shown by the console |
| D4 | XvtrSlots `attApply` becomes a no-op | it only calls `p2Bridge_->setRxAttenuationDb(db)` (`mw:985-988`); P1 gets no attenuator call today either | a no-op (the P2 attenuator is dropped) |
| D5 | `suppressLocalTxBadge` is always false | `setSuppressLocalTxBadge(deskRole)` (`mw:6060`) | false (DeskLink dropped) |
| D6 | The watchdog shows an inline signal | `QMessageBox::warning` (`mw:5972`) | a ConnectionController signal the console shows inline |
| D7 | Settings → Open goes through ConnectionController | `stream_->open(ip)` (`settingsdialog.cpp:4847`) skips the watchdog and the in-flight guard | ConnectionController |
| D8 | Alerts become `UNUserNotificationCenter` notifications | tray messages and a chime (`mw:5554`, `:5568`, `:1369-1391`) | macOS notifications |
| D9 | Space-bar PTT and the F-key CW macros are lost until Phase 2 and Phase 4, if they work today | Space PTT: `MainWindow::eventFilter` (`mw:7360`, Space `:7375`), installed on `qApp` (`mw:786`). F1–F12: `MainWindow::keyPressEvent` (`mw:7478`) sends CW macros (`cwMacros_->sendByFkey`, `:7490`) in CWU/CWL only, and fires only while the hidden MainWindow has key focus, so it is almost certainly dead in the hybrid today | gone at 1a.5c; Space PTT returns in Phase 2, the F-key macros in Phase 4 |
| D10 | CAT is dropped, so the `[txsafety]` CAT fields change at 1a.5c | `cat1_en=1 cat1_run=0 cat1_bind=serial:COM15` on the user's settings | every `catN_*` prints the struct defaults (`catN_en=0 catN_run=0 catN_bind=serial:-`); the rest of the line stays byte-identical |

## 9. Parity classes

The classification Phase 0 Task 8 copies into `docs/architecture/composition_parity.txt`. **KEEP** must be built in a
composition file; **DROP** is a dropped feature, never built in `src/engine/**`; **UI** leaves with MainWindow and is
never built in `src/engine/**`; **ALLOW** is a generic Qt utility. Decided rows: CatServer (DROP), and the step of every
service the user listed in 1a.3a–1a.3d. Every other status and step is a proposal.

**`src/main.cpp` and the MainWindow constructor:**

| Class | Built at | Status | Step | Reason |
|---|---|---|---|---|
| QApplication | `main.cpp:693` (stack) | KEEP | — | QGuiApplication in Phase 4 |
| HL2Discovery | `main.cpp:761` | KEEP | — | engine |
| HL2Stream | `main.cpp:864` | KEEP | — | engine |
| WdspNative | `main.cpp:874` | KEEP | — | engine |
| WdspEngine | `main.cpp:881` | KEEP | — | engine |
| Prefs | `main.cpp:1231` | KEEP | — | settings |
| QSettings | `main.cpp:1301` | KEEP | — | ProfileManager's store |
| ProfileManager | `main.cpp:1436` | KEEP | — | profiles |
| WxService | `main.cpp:1563` | KEEP | 1a.1b | weather; routing moves |
| MeterModel | `main.cpp:1573`, `mw:1011` | KEEP | 1a.3a | one instance after 1a.3a |
| LyraEngineFacade | `main.cpp` `lyra_create_engine_facade` (factory) | KEEP | — | the Swift bridge |
| Hl2Ep6MicSource | `main.cpp:1929` | KEEP | — | engine, deferred start |
| TxFilter | `main.cpp:1967` (`make_shared`, local struct) | ALLOW | — | local helper |
| WaterfallIdController | `main.cpp:2385` | DROP | Phase 5 | Waterfall ID dropped (design §5) |
| HidVfoWheel | `main.cpp:1579` | DROP | 1a.5c | Windows Raw Input only |
| MainWindow | `main.cpp:1580` | DROP | 1a.5c | replaced by EngineHost |
| TooltipGate | `mw:778` | UI | 1a.5c | Qt tooltip filter |
| PopupFocusGuard | `mw:780` | UI | 1a.5c | Qt popup focus filter (merge `3065fe9`) |
| P2RxBridge | `mw:792` | DROP | 1a.5c | Protocol 2 dropped |
| ActiveFrontEndModel | `mw:795` | KEEP | 1a.1a | front-end controls, null P2 bridge |
| Help | `mw:848` | UI | 1a.5c | QML "?" bridge |
| Bands | `mw:854` | KEEP | 1a.1a | |
| BandPlan | `mw:859` | KEEP | 1a.1a | |
| StatusBus | `mw:863` | KEEP | 1a.1a | |
| QLabel | `mw:880` | UI | 1a.5c | telemetry strip |
| RecorderEngine | `mw:898` | KEEP | 1a.1c | session recorder |
| SessionConverter | `mw:924` | KEEP | 1a.1c | MP4 converter |
| TimeSync | `mw:946` | KEEP | 1a.1b | NTP drift check |
| BandMemory | `mw:976` | KEEP | 1a.3b | restores TX drive |
| GenSlots | `mw:980` | KEEP | 1a.1a | |
| XvtrSlots | `mw:983` | KEEP | 1a.3b | DDS, PA overlay, RX-only TX block |
| TimeStations | `mw:992` | KEEP | 1a.1a | |
| MemoryStore | `mw:996` | DROP | 1a.5c | memory bank dropped (user, 2026-11-26, D11) |
| EibiStore | `mw:1007` | DROP | 1a.5c | EiBi dropped |
| TunerMemory | `mw:1036` | KEEP | 1a.1a | UI + QSettings |
| EqModel | `mw:1040` (TX), `mw:1148` (RX) | KEEP | 1a.3c | TX rack and RX EQ |
| CwMacroModel | `mw:1077` | KEEP | 1a.3c | keys CW; before TCI |
| QsoTracker | `mw:1083` | KEEP | 1a.1a | |
| ClipBank | `mw:1090` | KEEP | 1a.3c | keyer |
| VoiceKeyer | `mw:1091` | KEEP | 1a.3c | keyer |
| SpeechModel | `mw:1174` | KEEP | 1a.3c | rack |
| CombinatorModel | `mw:1195` | KEEP | 1a.3c | rack |
| EssbCoachModel | `mw:1222` | DROP | - | eSSB coach removed (user, 2026-12-04), code gone |
| PlateModel | `mw:1237` | KEEP | 1a.3c | rack |
| PracticeLoop | `mw:1298` | DROP | - | eSSB coach removed (user, 2026-12-04), code gone |
| SpotStore | `mw:1359` | KEEP | 1a.1b | |
| SpotHoleFeeder | `mw:1363` | KEEP | 1a.1b | |
| DxClusterFeeder | `mw:1366` | KEEP | 1a.1b | |
| QSystemTrayIcon | `mw:1377`, `:5557` | DROP | 1a.5c | alerts → notifications |
| TciServer | `mw:1397` | KEEP | 1a.4 | |
| DeskLink | `mw:1409` | DROP | 1a.5c | remote desk link dropped |
| SerialPtt | `mw:2483` | KEEP | 1a.4 | |
| SerialCwKey | `mw:2492` | KEEP | 1a.4 | |
| CatServer | `mw:2503` (×3) | DROP | 1a.5c | decided 2026-11-26 |
| SolarService | `mw:2533` | KEEP | 1a.1b | |
| QrvClient | `mw:2534` | KEEP | 1a.1b | |
| CompanionLauncher | `mw:2569` | KEEP | 1a.1b | |
| NcdxfFollow | `mw:2578` | KEEP | 1a.1b | |
| UsbBcd | `mw:2583` | DROP | 1a.5c | Windows-only |
| QWidget | `mw:2649`, `:5493` | UI | 1a.5c | central placeholder, toolbar |
| ProfileUi | `mw:2657` | UI | 1a.5c | QML Save-Profile helper |
| DockDragController | `mw:2662` | UI | 1a.5c | |
| HelpHint | `mw:2672` | UI | 1a.5c | |
| HelpCard | `mw:2676` | UI | 1a.5c | |

**The five builders** (`buildDocks` `mw:3384`, `buildMenus` `:3882`, `buildToolbar` `:4877`, `restoreLayout` `:6377`,
`initLayoutUndo` `:7114`), classes not listed above:

| Class | Built at | Status | Step |
|---|---|---|---|
| FloatingDockMemory | `mw:3480` | UI | 1a.5c |
| DockStateWatcher | `mw:3545` | UI | 1a.5c |
| QrvPanel | `mw:3620` | UI | 1a.5c |
| SolarPanel | `mw:3719` | UI | 1a.5c |
| LogDialog | `mw:4013` | UI | 1a.5c |
| ToolBarHandleCursor | `mw:4885` | UI | 1a.5c |
| QToolButton | `mw:4953` | UI | 1a.5c |
| QMenu | `mw:5414` | UI | 1a.5c |
| QTimer | `mw:5506`, `:7115` | ALLOW | — |
| WxIndicator | `mw:5552` | UI | 1a.5c |
| UpdateChecker | `mw:5586` | DROP | 1a.5c |

Classes built only deeper than the five builders (SettingsDialog `mw:4078`, HelpDialog, PanelRack, QQuickWidget,
QDockWidget, ResizeGrip) are not listed: the composition scan covers the constructor and the builders only. SettingsDialog
lives on in LegacySettingsHost (1a.5a) until Phase 4; Task 8 may add it as `KEEP SettingsDialog P4`.

Counts from the constructor: 50 `new` sites, 49 classes (EqModel twice). `[compose]` today:
`xvtr_registered=1 agc_floor_provider=1 rack_eq=1 rack_speech=1 rack_combinator=1 rack_plate=1 meter_models=2`.

## 10. Rollback

Each step is one commit and reverts on its own, newest first. A revert puts the block back in MainWindow's
constructor, which still builds until 1a.5c. 1a.5c's revert builds MainWindow again from the files kept in the tree.
The `[txsafety]` and `[compose]` lines of the Phase 0 build are the comparison baseline for every step.

## 11. Open questions

**Resolved in this document** (from the plan's list):
- A null `P2RxBridge*` is safe in ActiveFrontEndModel (section 3, 1a.1a: `ActiveFrontEndModel.cpp:22`, `:40-43`,
  `:51-90`).
- An unset CW edge hook behaves as today's hook with no desk (section 3, 1a.5: `mw:2349-2351`,
  `hl2_stream.cpp:5694-5703`).
- `DeskLink::allowDesk()` (`desk_link.h:53`) is not in the `[txsafety]` snapshot, because the desk link is dropped.
  Its only readers are SettingsDialog's Remote rows (`settingsdialog.cpp:2819`, `:2960`), which are hidden at 1a.5a
  with `desk_` null (open question 1).

Still open, each with the check that settles it:

1. **Does Legacy SettingsDialog tolerate null dropped services?** In `settingsdialog.cpp` (13,407 lines): `p2_->` 50
   uses with about 20 guard-like tests, `eibi_->` 13 with about 3, `desk_->` 2 with 1, `usbBcd_->` none. *Check:*
   list each unguarded use and whether its row is hidden at 1a.5a; then open every Settings page with the dropped
   services null.
2. **Does Space key today in the Swift window?** The filter is on `qApp` (`mw:786`), but the console window may not
   route Space through it. *Check:* the user presses Space on the Phase 0 DMG. This decides whether D9 loses Space
   PTT. The F-key macros need no check: their handler is `keyPressEvent` on the hidden window (`mw:7478`), so they
   cannot fire from the console window today.
3. **`tci_run=1` at startup.** The TCI server listens on 127.0.0.1:40001 even under `LYRA_SAFE` (Phase 0 Task 6
   smoke run). *Check:* the launch gate asks the user before each unattended launch, as global constraints require.
4. **TimeSync's QMessageBoxes** (`mw:960`, `:964`, `:971`) cannot live in a QtWidgets-free EngineHost. *Proposal:*
   they become signals the console shows. *Check:* sign D3's wording to cover them, or add a D11.
5. **PureSignal and TCI audio can't be tested on the bench.** *Check:* the user says whether they are used; if so, a
   bench is planned for them before 1a.3c and 1a.4.
6. **Leftover Windows COM port names.** The user's settings hold `serial_ptt_port=COM8`, `serial_cw_port=COM14` and
   `cat1_bind=serial:COM15`, which never open on macOS. *Check:* the user clears or re-points them in Settings (no code
   change).

## 12. Sign-off

| Date | Section | Sign-off | Notes |
|---|---|---|---|
| 2026-11-26 | §1–11 | Signed: the operator (git user `op`), "Mapping is fine." | Signed as committed at `a5012b7`, which covers the proposals and D1–D10. The swift-settings-native merge (`ec5b7d0`) came after it and adds console couplings to MainWindow; Phase 1 Task 1 reconciles them and brings any change back for signature |

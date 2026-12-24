// Lyra — Hermes Lite 2 / 2+ SDR transceiver (C++23 / Qt 6 rebuild).
//
// Step 1 entry point.  Opens a Qt Quick window backed by RHI
// (Vulkan/D3D12 on Windows; Metal on macOS; OpenGL fallback) and
// kicks off a C++ UDP discovery sweep on a dedicated worker
// QThread.  Discovery results stream into the window as they
// arrive.  No Python, no GIL, no in-process bottleneck on the
// wire path.

#include "bridge/ObservatoryWindow.h"
#include "single_instance.h"   // one-instance guard (TCI-port / double-radio collision)
#include "engine/EngineHost.h"  // builds, wires, starts and stops every engine service
#include "logbuffer.h"
#include "rig/RigRegistry.h"   // multi-rig Stage 2 — rig identity/registry
#include "rig/RigScope.h"      // multi-rig Stage 3 — seed + snapshot-gated migration

#include <QCoreApplication>
#include <QGuiApplication>
#include <QSettings>
#include <QString>
#include <QTimer>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#endif


int main(int argc, char *argv[])
{
    // NOTE: the FFTW wisdom build used to run here as a self-spawned
    // `lyra.exe --build-wisdom <dir>` child (to isolate WDSPwisdom's
    // AllocConsole from the parent's stdout).  That was removed: an
    // unsigned exe launching a copy of itself trips antivirus SONAR
    // heuristics, which killed the build child on some machines so the
    // wisdom file never persisted and Lyra re-optimized on every launch.
    // The build now runs IN-PROCESS on a worker thread with the console
    // tamed -- see WdspNative::runWisdomCall (the Thetis model).

#ifdef _WIN32
    // Explicit WSAStartup before any native socket use (HL2Stream
    // uses raw WinSock2 — see src/hl2_stream.cpp).  Qt would do it
    // lazily for QUdpSocket, but we don't want to depend on Qt's
    // init ordering for our wire path.  WSAStartup is refcounted —
    // safe to call alongside Qt's.
    WSADATA wsa;
    ::WSAStartup(MAKEWORD(2, 2), &wsa);
#endif

    // Single-instance guard — FIRST, before the graphics-safe-mode sentinel
    // below (so a bounced second launch never leaves ui/gfxStartupPending
    // set and false-triggers safe mode on the next real launch) and before
    // any radio / audio / port is touched.  A second copy would collide on
    // the HL2 socket, the audio device, and the TCI listen port (40001) the
    // first already owns — the operator-visible "port in use".  Instead the
    // second launch RAISES the running window and exits.  `siServerName` is
    // used further down (after the window exists) to start the raise channel.
    //
    // instanceId is "default" today; the planned two-radio / two-config
    // feature will pass a distinct id per config so each radio gets exactly
    // one instance.  `--new-instance` bypasses the guard (power-user hatch).
    QString siServerName;
    if (!lyra::ui::acquireSingleInstance(argc, argv,
                                         QStringLiteral("default"),
                                         &siServerName))
        return 0;   // live primary answered the raise pipe (user was told)

    // Qt RHI backend selection.  Lyra targets Vulkan as the
    // primary graphics path per FEATURES.md §0 (cross-vendor /
    // cross-platform).  setGraphicsApi()
    // MUST be called BEFORE QGuiApplication construction.  If
    // Vulkan is unavailable at runtime (no driver loader / no
    // SDK / unsupported GPU) Qt RHI transparently falls back to
    // D3D12 → OpenGL — no operator-visible breakage.
    //
    // Setting QSG_INFO=1 makes Qt log the chosen backend on
    // startup so the operator can VERIFY which RHI is live
    // (look for "Using QRhi with backend Vulkan" in stdout).
    // qputenv is portable; std::setenv would be POSIX-only.
    qputenv("QSG_INFO", "1");
    // Org/app identity set statically (before any QSettings read) so the
    // graphics-backend pref below resolves to the right HKCU location.
    // QStandardPaths leaf is "Lyra-cpp" — no dir sharing with Python Lyra
    // ("Lyra") per CLAUDE.md §15.26.
    QCoreApplication::setOrganizationName(QStringLiteral("N8SDR"));
    QCoreApplication::setApplicationName(QStringLiteral(LYRA_APP_NAME));
    QCoreApplication::setOrganizationDomain(
        QStringLiteral("github.com/N8SDR1/Lyra-SDR"));
    // Capture qDebug/qWarning/etc into the in-app Log viewer + a rolling
    // app-data log file.  Release builds are GUI-subsystem (no console),
    // so this is the operator's window into diagnostics.  Install early —
    // after the app-data path resolves (org/app name set above), before
    // any service object starts logging.
    lyra::ui::LogBuffer::instance().install();

    // Factory-reset sentinel.  The Settings "Reset to factory defaults"
    // button can't safely wipe QSettings from inside the running app — the
    // live UI + docks would just re-persist their state on shutdown.  So it
    // arms this key and asks for a restart; here, on the NEXT launch (before
    // ANY pref / layout / graphics value is read), we clear the whole scope
    // so everything comes up at code defaults.  Same deferred-to-next-launch
    // idiom as the graphics safe-mode sentinel below and the wisdom rebuild.
    // Snapshot files (%APPDATA%\…\snapshots) and the FFT wisdom cache are on
    // disk, not in QSettings, so they deliberately survive — the snapshots
    // are the safety net if the reset was a mistake.
    {
        QSettings s;
        if (s.value(QStringLiteral("app/factoryResetPending"), false).toBool()) {
            s.clear();               // also removes the sentinel
            s.sync();
            qInfo("[factory-reset] cleared all settings to defaults");
        }
    }

    // Multi-rig (Stage 2/3): seed the rig registry from the remembered
    // single radio (additive/idempotent), then relocate the per-rig config
    // GROUPS routed so far under the active rig's namespace — snapshot-gated,
    // once.  Runs before any subsystem reads a per-rig key.  On a fresh
    // install (no remembered radio) the seed is a no-op and every routed key
    // stays at its legacy flat location, so behavior is unchanged.
    // Routed groups (grow one per stage): cal/, band_mem/, oc/.  Plus
    // specific per-rig keys inside mixed groups (meter/ = hardware cal +
    // shared UI prefs) via the exact-key migration.
    {
        lyra::rig::registry::seedFromLegacyRadio();
        // Fold the retired JSON RadioProfileStore (per-MAC saved model/
        // antenna/audio-route/nickname/timestamps) into the registry —
        // additive/idempotent, safe to run every launch.  Without this,
        // upgrading from the pre-fold build silently dropped every
        // saved P2 radio's config and could strand a startupMac that no
        // longer resolves (bench finding 2026-07-20).
        if (const int n = lyra::rig::registry::migrateLegacyRadioProfiles(); n > 0)
            qInfo("[rig] migrated %d legacy radio profile(s) into the registry", n);
        lyra::rig::migrate::migrateGroupToActiveRig(QStringLiteral("cal/"));
        lyra::rig::migrate::migrateGroupToActiveRig(QStringLiteral("band_mem/"));
        // oc/ is HL2 N2ADR / J16. Same gate as pa_gain: do not dump the
        // HL2 table onto a Brick / ANAN that happens to be active.
        lyra::rig::migrate::migrateKeyToActiveRig(QStringLiteral("meter/pwrRatedMaxW"));
        lyra::rig::migrate::migrateKeyToActiveRig(QStringLiteral("meter/calDb"));
        // S4d — panadapter dB-scale defaults (RX+TX spectrum & waterfall
        // floor/ceiling).  Closes the S4a "never-visited band" fallback gap.
        for (const auto *k : {"panadapter/dbMin", "panadapter/dbMax",
                              "panadapter/txDbMin", "panadapter/txDbMax",
                              "panadapter/waterfallDbMin", "panadapter/waterfallDbMax",
                              "panadapter/txWaterfallDbMin", "panadapter/txWaterfallDbMax"})
            lyra::rig::migrate::migrateKeyToActiveRig(QLatin1String(k));
        // S4e — per-rig TX hardware: watts cap, global drive fallback, PA
        // arm (new rig defaults PA-off = safer), mic boost.  Per-band drive
        // already lives in band_mem/.
        for (const auto *k : {"tx/maxOutputW", "tx/driveLevel",
                              "tx/paEnabled", "tx/micBoost", "tx/mic_source"})
            lyra::rig::migrate::migrateKeyToActiveRig(QLatin1String(k));
        // pa_gain/* (PA-gain-by-band + full-output + cap) and meter/pwrTrim/*
        // (PWR-meter cal) are the HL2's TX power + meter calibration.  Relocate
        // them to the active rig ONLY when that rig is the HL2 (their owner),
        // so a P2 rig (Brick / G2) that is active first gets clean neutral
        // defaults instead of inheriting HL2 numbers.  The global set waits
        // until the HL2 is active, then migrates once (snapshot-gated).  An
        // ungated migrateGroup here would wrongly dump HL2 cal onto whatever
        // rig is active — e.g. a Brick.
        if (lyra::rig::registry::rig(lyra::rig::registry::activeRigId()).family
                == lyra::rig::RadioFamily::Hl2) {
            lyra::rig::migrate::migrateGroupToActiveRig(QStringLiteral("oc/"));
            lyra::rig::migrate::migrateGroupToActiveRig(QStringLiteral("pa_gain/"));
            lyra::rig::migrate::migrateGroupToActiveRig(QStringLiteral("meter/pwrTrim/"));
        }
    }

    // Safe-boot hatch: `--safe` (or LYRA_SAFE=1 in the environment) forces the
    // software renderer and skips PC audio-device enumeration + auto-connect —
    // a guaranteed way in when a wedged GPU driver or a faulting virtual audio
    // device (VoiceMeeter / VB-Cable) is killing startup before the window ever
    // appears, and a quick way to localise which one.  --safe is normalised to
    // the env var so the WdspEngine ctor (which owns the audio enumeration) and
    // the auto-connect gate both see it without threading a flag through.
    bool safeBoot = qEnvironmentVariableIsSet("LYRA_SAFE");
    for (int i = 1; i < argc; ++i) {
        if (QString::fromLocal8Bit(argv[i]) == QStringLiteral("--safe")) {
            safeBoot = true;
            qputenv("LYRA_SAFE", "1");
        }
    }
    if (safeBoot)
        qWarning("[safe] SAFE BOOT active — software graphics, no audio device "
                 "enumeration, no auto-connect");

    // No Qt widget is ever shown (swift-only Phase 4): the console is
    // SwiftUI.  QGuiApplication is now the engine's only Qt Gui use: its
    // Cocoa platform plugin pumps the NSApplication events the console needs,
    // which QCoreApplication would not.  Ticket 06 (qt-free-engine) hands the
    // loop to NSApplication and drops this.
    QGuiApplication app(argc, argv);

    // (Org / app / domain identity already set statically above, before
    // the graphics-backend QSettings read.)

    // The engine host builds every engine service and wires them (its
    // constructor), applies the startup profile, logs the startup snapshot
    // and schedules the radio layer for the first event-loop turn (start()).
    // main.cpp connects aboutToQuit to its stop() once.
    auto *host = new lyra::engine::EngineHost();
    QObject::connect(&app, &QCoreApplication::aboutToQuit,
                     host, &lyra::engine::EngineHost::stop);
    host->start();
    auto *discovery  = host->discovery();
    auto *stream     = host->stream();
    auto *wdspEngine = host->wdspEngine();
    auto *prefs      = host->prefs();
    auto *profiles   = host->profiles();

    // The native console: create the bridge facade on the engine host (the
    // backend objects and the EngineHost already exist).  No Qt main window
    // is built (Swift-only Phase 1, 1a.5c): the host owns every engine
    // service and runs the engine init (wdsp, create_rnet) in its deferred
    // radio-layer start, and the console connects through the host's
    // ConnectionController.  The facade reads the host's MeterModel.
    void *obsFacade = lyra_create_engine_facade(
        static_cast<void *>(stream), static_cast<void *>(wdspEngine),
        static_cast<void *>(host->meter()), static_cast<void *>(prefs),
        static_cast<void *>(discovery), static_cast<void *>(profiles));
    (void)lyra_show_observatory_window(obsFacade);
    lyra_set_observatory_host(static_cast<void *>(host));
    qInfo("[startup] Observatory window shown (native console, no Qt window)");
    // Single-instance raise channel: a later launch of the same instanceId
    // pings this server (see acquireSingleInstance) instead of starting a
    // second radio; bring the console to the front.
    lyra::ui::startSingleInstanceServer(siServerName, &app, []() {
        lyra_raise_observatory_window();
    });
    // Smoke-test hook (tools/smoke_launch_quit.sh), inert unless
    // LYRA_QUIT_AFTER_MS=<ms> above 0: the startup companions are skipped,
    // and once the radio layer has been attempted (also when the WDSP load
    // fails) Lyra quits after <ms> through QCoreApplication::quit, the call
    // the console makes when its window closes, so the whole quit order runs.
    bool smokeMsOk = false;
    const int smokeQuitMs =
        qEnvironmentVariableIntValue("LYRA_QUIT_AFTER_MS", &smokeMsOk);
    const bool smokeQuit = smokeMsOk && smokeQuitMs > 0;
    host->setSkipCompanionAutostart(smokeQuit);
    if (smokeQuit) {
        QObject::connect(host, &lyra::engine::EngineHost::radioLayerAttempted,
                         &app, [smokeQuitMs]() {
            qWarning("[smoke] LYRA_QUIT_AFTER_MS=%d — quitting through QCoreApplication::quit",
                     smokeQuitMs);
            QTimer::singleShot(smokeQuitMs, qApp, &QCoreApplication::quit);
        });
    }

    const int rc = app.exec();

    // Teardown completed: the watchdog stands down, then the WdspEngine is
    // deleted while libwdsp is still loaded.
    host->release();

#ifdef _WIN32
    qWarning("[shutdown] WSACleanup - start");
    ::WSACleanup();
    qWarning("[shutdown] WSACleanup - done");
#endif
    qWarning("[shutdown] main() returning rc=%d", rc);
    return rc;
}

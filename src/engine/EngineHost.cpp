// Lyra — EngineHost: the one non-UI composition root (see EngineHost.h).

#include "engine/EngineHost.h"
#include "engine/EngineHostWiring.h"
#include "engine/CwSkim.h"

#include "engine/ConnectionController.h"
#include "engine/QuitOrder.h"
#include "engine/StartupSnapshot.h"
#include "engine/RxControlsPort.h"
#include "engine/TxController.h"

#include "CwMacroModel.h"
#include "QsoTracker.h"
#include "backup.h"
#include "bandplan.h"
#include "bandmemory.h"
#include "bands.h"
#include "combinatormodel.h"
#include "dxcluster_feeder.h"
#include "eqmodel.h"
#include "genslots.h"
#include "hardware/ActiveFrontEndModel.h"
#include "hl2_stream.h"
#include "mcp/McpEngine.h"
#include "mcp/McpServer.h"
#include "metermodel.h"
#include "ncdxffollow.h"
#include "platemodel.h"
#include "prefs.h"
#include "profile/CompanionLauncher.h"
#include "profile/ProfileManager.h"
#include "qrv/QrvClient.h"
#include "qrv/QrvProtocol.h"
#include "recorder/BandReplay.h"
#include "recorder/IqSession.h"
#include "recorder/RecorderEngine.h"
#include "recorder/SessionConverter.h"
#include "solarservice.h"
#include "speechmodel.h"
#include "spothole_feeder.h"
#include "spotstore.h"
#include "statusbus.h"
#include "time_stations.h"
#include "timesync.h"
#include "tci_server.h"
#include "tunermemory.h"
#include "tx/ClipBank.h"
#include "tx/ClipRecorder.h"
#include "tx/ClipRecorderPlayer.h"
#include "tx/VoiceKeyer.h"
#include "wdsp_engine.h"
#include "wire/CMaster.h"
#include "wxservice.h"
#include "xvtrslots.h"

#include <QDir>
#include <QDebug>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPointer>
#include <QSettings>
#include <QTimer>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <string>
#include <vector>

namespace lyra::engine {

namespace {
// #89 voice keyer ↔ CMaster TX hooks (plain C function pointers, so the
// objects are reached through these).  Called on the cm (TX) thread.
std::atomic<lyra::tx::ClipRecorderPlayer *> g_keyerPlayer{nullptr};
std::atomic<lyra::tx::ClipRecorder *>       g_keyerRecorder{nullptr};

void keyerMicRecordTap(int nsamples, double *buff)
{
    if (auto *r = g_keyerRecorder.load(std::memory_order_acquire))
        r->feedMicPairs(buff, nsamples);   // no-op unless a Mic record is running
}

// 0 = no clip, 1 = clip written, 2 = clip written + skip the native rack.
int keyerClipInject(int nsamples, double *buff)
{
    auto *p = g_keyerPlayer.load(std::memory_order_acquire);
    if (!p || !p->active()) return 0;   // no lock on the idle path
    const bool bypass = p->activeBypassDsp();
    if (!p->fillBlock(nsamples, buff)) return 0;
    return bypass ? 2 : 1;
}
} // namespace

// "[txsafety]" startup snapshot: every setting that can key the radio or
// limit transmit, read once after the startup profile apply.  The reads live
// here, at the composition site; StartupSnapshot only formats.  HW PTT and
// Space-bar PTT come from Prefs, because the stream's HW PTT mirror is only
// pushed later, in the deferred start.
static TxSafetySnap gatherTxSafetySnap(const lyra::ipc::HL2Stream *st,
                                                     const lyra::ui::Prefs *prefs,
                                                     const EngineHost *host
                                                     )
{
    TxSafetySnap s;
    s.timeoutSec      = st->txTimeoutSec();
    s.timeoutBypass   = st->txTimeoutBypass();
    s.inhibit         = st->txInhibit();
    s.swrProtect      = st->swrProtectEnabled();
    s.swrLimit        = st->swrProtectLimit();
    s.swrDuringTune   = st->swrProtectDuringTune();
    s.swrAction       = st->swrProtectAction();
    s.foldMinPct      = st->foldMinDrivePct();
    s.moxDelayMs      = st->moxDelayMs();
    s.rfDelayMs       = st->rfDelayMs();
    s.spaceMoxDelayMs = st->spaceMoxDelayMs();
    s.pttOutDelayMs   = st->pttOutDelayMs();
    s.txStopDelayMs   = st->txStopDelayMs();
    s.pa              = st->paEnabled();
    s.capW            = st->maxOutputW();
    s.capArmed        = st->capArmed();
    s.driveRaw        = st->txDriveLevel();
    s.maxDrivePct     = st->maxDrivePct();
    s.attOnTx         = st->attOnTxEnabled();
    s.attOnTxDb       = st->attOnTxDb();
    s.vox             = st->voxEnabled();
    s.voxThrDbfs      = st->voxThresholdDbfs();
    s.voxOpenMs       = st->voxOpenMs();
    s.voxHangMs       = st->voxHangMs();
    s.antiVox         = st->voxAntiVoxOn();
    s.antiVoxDbfs     = st->voxAntiVoxDbfs();
    s.hwPtt           = prefs->hwPttEnabled();
    s.spacePtt        = prefs->spaceBarPttEnabled();
    s.split           = st->splitEnabled();
    s.rpt             = st->rptActive();

    // The keying servers are the host's (1a.4).  CAT and serial PTT/CW
    // keying are deleted, so their fields report the defaults (not
    // enabled, not running); the log line keeps its shape.


    if (const auto *t = host->tci())
        s.tci = {t->enabled(), t->running(), t->bindHost(), t->port()};
    return s;
}

EngineHost::EngineHost()
    : QObject(nullptr),
      lifecycle_(std::vector<std::string>(kQuitOrder.begin(), kQuitOrder.end()),
                 [](const std::string &line) { qWarning("%s", line.c_str()); })
{
    using namespace lyra::ui;

    // Task #40 -- TX-triggered zombie shutdown watchdog.  Operator-flagged
    // 2026-05-31: closing Lyra after using TX left the process running.
    // stop() arms it before any teardown step; if release() has not run
    // within 10 s it exits the process.  Aggressive (bypasses static
    // destructors), but the OS reclaims everything at exit anyway, and the
    // [shutdown] lines logged before it fires show which step wedged.  It
    // stays as belt-and-suspenders against future regressions.
    lifecycle_.setWatchdog({std::chrono::seconds(10),
                            "[shutdown] === aboutToQuit FIRED — watchdog armed (10 s) ===",
                            "[shutdown] === WATCHDOG: teardown >10 s — TerminateProcess ===",
                            {}});

    // The core services, moved from main.cpp (EngineHostCore.cpp).
    buildCore();
    qInfo("[startup] services ready — building the engine host");

    // --- 1a.1a: receive-side state, moved from MainWindow::MainWindow in
    // its order.  Protocol 2 is dropped, so the front end gets no P2 bridge
    // (every P2 use in ActiveFrontEndModel is guarded by a null check).
    frontEnd_ = new lyra::hardware::ActiveFrontEndModel(stream_, nullptr, this);

    // --- 1a.2: the connection controller (Start/Stop, connect attempts and
    // their watchdog, the App Nap hold, the rig registry on discovery, the
    // rig-switch guard), where MainWindow wired the rig registry.
    connection_ = new ConnectionController(stream_, discovery_, this);

    // Amateur band table — exposed to QML for the Band panel.
    bands_ = new Bands(this);

    // Band-plan data (sub-band segments / edges / landmarks per region)
    // — exposed to QML for the panadapter's top-strip overlay.  Reads
    // the region + layer toggles from Prefs.
    bandPlan_ = new BandPlan(prefs_, this);

    // Transient status messages (out-of-band advisory, "Tuned to …").
    // QML posts via the `Status` context property; C++ posts via show().
    statusBus_ = new StatusBus(this);

    // --- 1a.1c: the session recorder (#201) and its offline converter.
    // The Qt UI build's MainWindow keeps the recorder's Settings shortcut and
    // its QML snapshot grab.

    // Session recorder.  The engine is headless.
    recorder_ = new lyra::recorder::RecorderEngine(this);
    // Its errors go to the status bus (mapping D3), which MainWindow shows in
    // its status bar as before and the native console shows too.
    connect(recorder_, &lyra::recorder::RecorderEngine::error, statusBus_,
            [this](const QString &m) { statusBus_->show(m, 8000); });
    // Supply the engine the CURRENT (freqHz, mode) at start time so the session
    // folder + manifest are stamped without the engine reaching into the radio.
    recorder_->setContextProvider([this]() -> QPair<qint64, QString> {
        if (bandReplay_ && bandReplay_->active())       // that is what is heard
            return qMakePair(bandReplay_->dialHz(), bandReplay_->mode());
        const qint64 f = stream_ ? static_cast<qint64>(stream_->rx1FreqHz()) : 0;
        return qMakePair(f, prefs_ ? prefs_->mode() : QString());
    });
    // Refuse to record while the radio is stopped (would just capture silence).
    // Protocol 2 is dropped, so only the P1 stream counts.
    recorder_->setCanRecordProbe([this]() -> bool {
        return stream_ && stream_->isRunning();
    });

    // #201 Stage 5 — offline MP4 converter.  Runs a below-normal-priority
    // ffmpeg as a separate process.
    converter_ = new lyra::recorder::SessionConverter(this);
    // 1a.5c: its results go to the status bus (they went to MainWindow's
    // status bar, D3).
    connect(converter_, &lyra::recorder::SessionConverter::finished, this,
            [this](const QString &, const QString &out) {
                statusBus_->show(tr("Saved %1").arg(out), 8000);
            });
    connect(converter_, &lyra::recorder::SessionConverter::error, this,
            [this](const QString &m) { statusBus_->show(m, 8000); });
    // 1a.3c: the TX ⇄ convert mutual lock-out, enforced via HL2Stream so the
    // engine stays decoupled (probe = don't start while keyed; lockout = block
    // keying while converting).
    if (auto *st = qobject_cast<lyra::ipc::HL2Stream *>(stream_)) {
        converter_->setTxActiveProbe([st] { return st->moxActive(); });
        converter_->setTxLockout([st](bool on) { st->setConvertLockout(on); });
    }

    // PC clock-drift check (NCDXF beacon timing is UTC-locked).  On-demand
    // via the header clock right-click menu; result drives the ⚠ on the
    // UTC clock (Qt UI build) and a notification (D8).
    timeSync_ = new TimeSync(this);
    // Its status lines, and a re-check after a resync (moved from MainWindow
    // at 1a.5c; the ⚠ on the Qt clock stays there).
    connect(timeSync_, &TimeSync::result, this,
            [this](double, const QString &, int, const QString &sum) {
        statusBus_->show(sum, 5000);
    });
    connect(timeSync_, &TimeSync::failed, this, [this](const QString &why) {
        statusBus_->show(why, 5000);
    });
    connect(timeSync_, &TimeSync::resyncDone, this,
            [this](bool ok, const QString &msg) {
        statusBus_->show(msg, 5000);
        if (ok) QTimer::singleShot(1500, this,
                                   [this]() { timeSync_->checkDrift(); });
    });

    // --- 1a.3b: band memory and transverter slots, moved from
    // MainWindow::MainWindow in its order (BandMemory before GenSlots,
    // XvtrSlots after both).  They change what goes on air on a tune:
    // per-band TX and TUN drive, and the transverter DDS translation, PA
    // overlay and RX-only TX block.  The memory bank (MemoryStore) is
    // dropped (user, 2026-11-26) and stays in MainWindow until it goes.

    // Per-band memory: restores each band's mode + panadapter/waterfall dB
    // ranges as you move across band edges (saved live while on a band).
    bandMemory_ = new BandMemory(prefs_, stream_, this);

    // GEN1/2/3 general-coverage slots (shortwave / MW quick-tune).
    gen_ = new GenSlots(prefs_, stream_, this);

    // Transverter slots; registers itself into HL2Stream.  No setAttApply:
    // its only use was the Protocol 2 attenuator, and P2 is dropped (D4); on
    // P1 the hook was a no-op.
    xvtr_ = new XvtrSlots(stream_, prefs_, this);
    xvtr_->reapplyStoredGain();

    // HF time-station TIME cycle (TIME button on the GEN row).
    time_ = new TimeStations(prefs_, stream_, this);

    // A TIME or XVTR jump that really happens releases the GEN slot (a
    // band-lockout-blocked jump does not).  Emitted before the retune, so
    // GenSlots::onFreqChanged can't overwrite the slot with the new frequency.
    // (MainWindow wires the Mem jump to the same slot.)
    connect(time_, &TimeStations::aboutToTune, gen_, &GenSlots::deactivate);
    connect(xvtr_, &XvtrSlots::aboutToTune,    gen_, &GenSlots::deactivate);

    // --- 1a.3a: the one MeterModel, where MainWindow built its own (the
    // console had a second one until this step).  Protocol 2 is dropped, so
    // it gets no P2 bridge (since 1a.5c nothing hands it one).

    // RX signal-strength meter (Horizon Arc / Plasma Bar panel).
    // Source = WDSP RXA_S_AV (in-passband), standard HF S-unit scale.
    meter_ = new MeterModel(stream_, engine_, this);

    // Auto AGC-T (latching) floor source: the engine's re-track timer anchors
    // the knee to this floor every 500 ms while the latch is engaged.
    if (auto *we = engine_) {
        // Floor source: the engine's robust spectrum-percentile floor
        // (deskHPSDR reference) on BOTH rigs.  The HL2 used to anchor to the
        // S-meter rolling-min floor, but that floor only snaps down and leaks
        // up 1 dB/s toward whatever sits in the passband, so with a signal
        // present the knee climbed ~1 dB/s and max-gain collapsed over
        // 10-15 s (signals faded quiet; a bandwidth change snapped the floor
        // down and "reset" it).  Same failure the Brick had; an in-passband
        // carrier can't drag a 20th-percentile spectrum floor.
        we->setAgcFloorProvider([we]() {
            return we->spectrumFloorRawDbFs();
        });
    }

    // --- 1a.3d: the receive-side logic the QML panels carried (sample rate,
    // band recall, zero-beat markers, CW decoder start-up).  A band recall
    // goes through the host's band memory (1a.3b).
    rxControls_ = std::make_unique<RxControls>(
        makeEngineRxPort(this, stream_, engine_, prefs_, gen_, bandMemory_));
    // Send the saved IQ rate to the radio and engine at launch.  The rate
    // panel's QML did this when it loaded; until that QML goes (1b) both
    // run, and a repeat of the same rate changes nothing.
    if (prefs_)
        rxControls_->applySampleRate(prefs_->sampleRate());
    // The zero-beat estimator follows the markers preference, and the CW
    // decoder gets its saved knobs and engine, from launch.  TuningPanel.qml
    // and CwDecoderPanel.qml did this when they loaded, but the Swift console
    // never shows MainWindow, so those docks never load; the native CW Decoder
    // panel repeats the pushes only when first opened.  Repeats are harmless:
    // setZeroBeatEnabled and setCwDecodeEngine ignore an unchanged value, and
    // the decoder knobs are plain stores of the same saved numbers.
    rxControls_->bindZeroBeatMarkers();
    rxControls_->applyCwDecoderConfig();
    qInfo("[enginehost] zero-beat markers bound, CW decoder config applied");

    // Raw RX1 IQ capture / playback, armed from LYRA_IQ_* launch variables
    // (recorder/IqSession.h).  Receive only.
    iqSession_ = new lyra::recorder::IqSession(stream_, engine_, rxControls_.get(), this);
    iqSession_->startFromEnvironment();

    // Band rewind.  Keeps nothing until a console asks for it (setEnabled).
    if (stream_ && engine_ && prefs_) {
        bandReplay_ = new lyra::recorder::BandReplay(
            stream_, engine_, prefs_, QDir::homePath() + QStringLiteral("/Lyra/Recordings/IQ"), this);
        connect(bandReplay_, &lyra::recorder::BandReplay::message, this,
                [this](const QString &text) { statusBus_->show(text, 5000); });
    }

    // CTUN on/off persists across restarts (main.cpp re-engages it once the
    // dial is at the restored frequency).  Was the toolbar chip's job, so it
    // keeps working without the toolbar.
    if (stream_) {
        connect(stream_, &lyra::ipc::HL2Stream::ctuneChanged, this, [this]() {
            QSettings().setValue(QStringLiteral("ui/ctunEnabled"), stream_->ctuneEnabled());
        });
    }

    // Tuner panel — manual-ATU tuning memory (tracks the dial vs stored
    // Input/Output/Inductor points per antenna).  Pure UI + QSettings.
    tuner_ = new TunerMemory(stream_, this);

    // --- 1a.3c: the TX audio rack, the CW macro bank, the voice keyer, the
    // RX EQ, moved from
    // MainWindow::MainWindow in its order.  The rack models are built here,
    // at the top level of the constructor, so they exist before
    // applyDefaultAtStartup (composition_parity rule F).

    // #50 TX parametric EQ model (drives EqPanel.qml, "Eq" context property).
    // Routes the TX mic rack through eqModel_->engine() (CMaster TX hook).
    eqModel_ = new EqModel(EqModel::Side::Tx, this);
    // TX-rack standalone persistence (bug fix 2026-07-17).  The TX EQ (and the
    // speech / combinator / plate stages below) are #49 profile fields, but —
    // unlike the RX EQ further down and EVERY Prefs-backed field (bandwidth,
    // mode, gains …) — they had NO independent QSettings persistence.  So on
    // restart the Prefs fields restored while the TX rack reset to flat/default,
    // leaving the active profile HALF-applied and the "● modified" light falsely
    // lit (live flat EQ != the active profile's stored curve).  Field report
    // (John S Williams): saved AM 9K profile, restart -> bandwidth restores, TX
    // EQ reverts flat, orange on; re-loading the profile fixes it.  Mirror the
    // RX EQ idiom: restore the live TX rack from QSettings at construction +
    // persist on every edit, so the rack survives restart exactly like the
    // bandwidth does.  A profile load still overwrites the rack as a unit (and
    // writes back here), and the startup default-apply (main.cpp) still wins
    // when a default profile is set.
    {
        QSettings s;
        const QString js = s.value(QStringLiteral("txeq/state")).toString();
        if (!js.isEmpty()) {
            const auto doc = QJsonDocument::fromJson(js.toUtf8());
            if (doc.isObject()) eqModel_->loadState(doc.object());
        }
        auto save = [this]() {
            QSettings st;
            st.setValue(QStringLiteral("txeq/state"),
                        QString::fromUtf8(QJsonDocument(eqModel_->saveState())
                                              .toJson(QJsonDocument::Compact)));
        };
        connect(eqModel_, &EqModel::bandsChanged, this, save);
        connect(eqModel_, &EqModel::bypassChanged, this, save);
        connect(eqModel_, &EqModel::makeupDbChanged, this, save);
    }

    // #176 CW macro bank (drives CwConsolePanel.qml, "CwMacros" context
    // property + the F1-F12 global accelerators in keyPressEvent).  Owns the
    // macros + the "current contact" row + token expansion + send-via-keyer.
    cwMacros_ = new CwMacroModel(
        prefs_, qobject_cast<lyra::ipc::HL2Stream *>(stream_), this);

    // RX QSO tracker (drives QsoTrackerPanel.qml, "Qso" context property).  A
    // pure consumer of the WdspEngine decoded-text signals — wired from QML —
    // so it never touches the decode pipeline or the audio thread.
    qsoTracker_ = new QsoTracker(this);

    // #89 Voice keyer (Build 1) — the clip bank (Clips) + the panel controller
    // (VoiceKeyer) behind VoiceKeyerPanel.qml + the voice-mode F1-F12 keys.
    // Management (import / rename / gain / F-key / delete / folder) is live now;
    // Transmit / Review / Record light up when B1 wires the injector into the
    // live mic funnel (voiceKeyer_->setLive(true)).
    clipBank_   = new lyra::tx::ClipBank(this);
    voiceKeyer_ = new lyra::tx::VoiceKeyer(clipBank_, this);

    // #89 B1 — keying seams.  Nothing keys until the operator opts in
    // (VoiceKeyer.live, default OFF) AND deliberately triggers OTA / an F-key.
    if (auto *st = qobject_cast<lyra::ipc::HL2Stream *>(stream_)) {
        auto *player = voiceKeyer_->player();
        using PttSource = lyra::ipc::HL2Stream::PttSource;
        // Key via PttSource::Keyer — own-key discipline (same posture as VOX):
        // OTA asserts/releases only ITS key; a manual key / Stop aborts.
        player->setKeyFn([st](bool on) { st->requestMox(on, PttSource::Keyer); });
        // Never key over — and never drop — a higher-priority (Manual / HW-PTT /
        // TCI / Serial) key: blocked when the radio is already keyed by a
        // non-Keyer source.
        player->setBlockedFn([st]() {
            return st->moxActive() && st->pttSource() != PttSource::Keyer;
        });
    }
    // #89 — record tap + clip injector on the TX path (xcmaster), right after
    // the mic-source selection, so REC captures and OTA replaces whichever
    // source is live: codec mic, VAC (PC / USB / Bluetooth mic) or TCI.  They
    // used to sit on the HL2 EP6 mic, upstream of the VAC/TCI override, so
    // with a VAC mic REC recorded the idle codec jack and OTA was overwritten
    // by the VAC audio.  Idle → lock-free early return, mic flows unchanged.
    g_keyerPlayer.store(voiceKeyer_->player(), std::memory_order_release);
    g_keyerRecorder.store(voiceKeyer_->recorder(), std::memory_order_release);
    lyra::wire::SendpTxMicRecordTap(&keyerMicRecordTap);
    lyra::wire::SendpTxClipInject(&keyerClipInject);
    // The host is never destroyed: shutdownServices() unhooks these at quit
    // ("keyer-unhook"), while the stream is still open.

    // #201 session recorder + #89 RX-clip tap: post-RX-DSP "what you heard".
    // Must live on WdspEngine regardless of Protocol 1 vs 2 — gating this
    // behind HL2Stream left Protocol 2 with empty WAVs (and a silent tap
    // if the stream object is not an HL2Stream).
    if (auto *we = qobject_cast<lyra::dsp::WdspEngine *>(engine_)) {
        auto *clipRec = voiceKeyer_ ? voiceKeyer_->recorder() : nullptr;
        auto *sessionRec = recorder_;
        we->setRxRecordTap(
            [clipRec, sessionRec](const double *audio, int n) {
                if (clipRec) clipRec->feedRxStereoDup(audio, n);
                if (sessionRec) sessionRec->feedAudioDoubles(audio, n, 2);
            });
    }

    // #59 RX parametric EQ model (drives RxEqPanel.qml, "RxEq" context
    // property).  The RX twin of the TX EQ — same engine, shaped on the
    // post-RXA receive audio instead of the mic.  R-2 wired
    // WdspEngine::setRxEqEngine to run engine()+analyzer() at the top of
    // dispatchAudioFrame (pre-tap; auto-bypassed in DIGU/DIGL; manual ON/OFF
    // any mode).  Persists standalone (QSettings "rxeq/*"), NOT in the TX
    // Profile (#49) — it's an RX listening setting like the RX bandwidth.
    rxEqModel_ = new EqModel(EqModel::Side::Rx, this);
    if (auto *we = qobject_cast<lyra::dsp::WdspEngine *>(engine_))
        we->setRxEqEngine(rxEqModel_->engine(), rxEqModel_->analyzer());
    {
        // Restore the saved RX EQ chain (bypass + makeup + all bands).
        QSettings s;
        const QString js = s.value(QStringLiteral("rxeq/state")).toString();
        if (!js.isEmpty()) {
            const auto doc = QJsonDocument::fromJson(js.toUtf8());
            if (doc.isObject()) rxEqModel_->loadState(doc.object());
        }
        // Persist on every edit (band / bypass / makeup).  Display-only
        // analyzer options are excluded by saveState(), as on the TX side.
        auto save = [this]() {
            QSettings st;
            st.setValue(QStringLiteral("rxeq/state"),
                        QString::fromUtf8(QJsonDocument(rxEqModel_->saveState())
                                              .toJson(QJsonDocument::Compact)));
        };
        connect(rxEqModel_, &EqModel::bandsChanged, this, save);
        connect(rxEqModel_, &EqModel::bypassChanged, this, save);
        connect(rxEqModel_, &EqModel::makeupDbChanged, this, save);
    }

    // #88 speech-rack model (drives SpeechPanel.qml) — Auto-AGC + De-esser,
    // pre-EQ in the mic rack (wired via SendpTxSpeechProcessor in main.cpp).
    speechModel_ = new SpeechModel(this);
    // Standalone persistence (see the TX EQ note above) — survive restart.
    {
        QSettings s;
        const QString js = s.value(QStringLiteral("txspeech/state")).toString();
        if (!js.isEmpty()) {
            const auto doc = QJsonDocument::fromJson(js.toUtf8());
            if (doc.isObject()) speechModel_->loadState(doc.object());
        }
        connect(speechModel_, &SpeechModel::changed, this, [this]() {
            QSettings st;
            st.setValue(QStringLiteral("txspeech/state"),
                        QString::fromUtf8(QJsonDocument(speechModel_->saveState())
                                              .toJson(QJsonDocument::Compact)));
        });
    }
    // Each over starts the speech rack fresh: the leveller holds its gain
    // through silence, so without this a loud over's pulled-down gain would
    // carry into the start of the next one.
    if (auto *st = qobject_cast<lyra::ipc::HL2Stream *>(stream_)) {
        connect(st, &lyra::ipc::HL2Stream::moxActiveChanged, speechModel_, [this](bool on) {
            if (on) speechModel_->engine()->requestReset();
        });
    }

    // #51 combinator model (drives CombinatorPanel.qml) — 5-band multiband
    // comp + SBC, after the EQ in the mic rack.  Wire-INERT until Stage 3
    // routes the rack through it (SendpTxCombinatorProcessor).
    combinatorModel_ = new CombinatorModel(this);
    // Standalone persistence (see the TX EQ note above) — survive restart.
    // Only the real state edits persist (bypass / params); metersChanged is a
    // poll tick and selectedBandChanged is UI-only, so neither is wired.
    {
        QSettings s;
        const QString js = s.value(QStringLiteral("txcombinator/state")).toString();
        if (!js.isEmpty()) {
            const auto doc = QJsonDocument::fromJson(js.toUtf8());
            if (doc.isObject()) combinatorModel_->loadState(doc.object());
        }
        auto save = [this]() {
            QSettings st;
            st.setValue(QStringLiteral("txcombinator/state"),
                        QString::fromUtf8(QJsonDocument(combinatorModel_->saveState())
                                              .toJson(QJsonDocument::Compact)));
        };
        connect(combinatorModel_, &CombinatorModel::bypassChanged, this, save);
        connect(combinatorModel_, &CombinatorModel::paramsChanged, this, save);
    }

    // #52 plate-reverb model (drives PlatePanel.qml) — last native rack
    // stage, after the Combinator.  Wire-INERT until Stage 3 registers
    // SendpTxPlateProcessor.
    plateModel_ = new PlateModel(this);
    // Standalone persistence (see the TX EQ note above) — survive restart.
    {
        QSettings s;
        const QString js = s.value(QStringLiteral("txplate/state")).toString();
        if (!js.isEmpty()) {
            const auto doc = QJsonDocument::fromJson(js.toUtf8());
            if (doc.isObject()) plateModel_->loadState(doc.object());
        }
        auto save = [this]() {
            QSettings st;
            st.setValue(QStringLiteral("txplate/state"),
                        QString::fromUtf8(QJsonDocument(plateModel_->saveState())
                                              .toJson(QJsonDocument::Compact)));
        };
        connect(plateModel_, &PlateModel::bypassChanged, this, save);
        connect(plateModel_, &PlateModel::paramsChanged, this, save);
    }

    // --- 1a.1b: network and receive-only services, moved from
    // MainWindow::MainWindow in its order.

    // DX-cluster spots (pushed over TCI; drawn on the panadapter).
    spots_ = new SpotStore(prefs_, stream_, engine_, this);
    // SpotHole REST feeder — a standalone DX-spot source (no SDRLogger+ /
    // cluster node needed) that pours into the same SpotStore bus.
    spotHole_ = new SpotHoleFeeder(spots_, prefs_, stream_, this);
    // DX-cluster telnet feeder — operator-chosen node into the same bus.
    dxCluster_ = new DxClusterFeeder(spots_, prefs_, this);
    // CW Skim — Lyra's own skimmer on RX1 IQ, into the same bus.
    cwSkim_ = new CwSkim(prefs_, stream_, engine_, spots_,
                         [this]() -> qint64 { return iqSession_ ? iqSession_->currentCenterHz() : 0; },
                         iqSession_ && !iqSession_->playbackPath().isEmpty(), this);

    // --- 1a.4: the keying servers (TCI, serial PTT, serial CW key), moved
    // from MainWindow::MainWindow in its order: after SpotStore, MeterModel
    // and CwMacroModel.  CAT and the remote desk link are deleted.
    // shutdownServices() stops these first.

    // TCI server — lets loggers/cluster apps drive + read Lyra over a
    // WebSocket (Settings → Network).  START may open a stopped radio;
    // STOP must not close it or drop MOX (clients send STOP on silent
    // TCI RX audio during TX).
    tci_ = new lyra::ui::TciServer(prefs_, qobject_cast<lyra::ipc::HL2Stream *>(stream_),
                         qobject_cast<lyra::dsp::WdspEngine *>(engine_),
                         spots_, this);
    // The TCI rx_channel_sensors S-meter broadcast reads its dBm from the
    // MeterModel (created above) so the wire matches the on-screen meter's
    // single calibration.  MeterModel outlives TciServer (both parented to
    // this host), so the raw pointer is safe for the app lifetime.
    tci_->setMeterModel(meter_);
    // Lyra ↔ SDRLogger+ Combo link: the TCI server shares the CW Console
    // contact row (CwMacros, created above) with a linked logger.  Same
    // lifetime story — both parented to this host.
    tci_->setCwMacros(cwMacros_);

    // A TCI client's "start;" (SDRLogger+ sends one on every connect) must
    // only start a stopped radio.  onStartStop() toggles, so the check has
    // to cover BOTH wire paths — it used to look at the Protocol 1 stream
    // only, so with a Protocol 2 radio running it read "stopped" and the
    // toggle stopped the radio.
    // A remote-lock notice (moved from MainWindow at 1a.5c, D3).
    connect(tci_, &TciServer::remoteLockChanged, this,
            [this](const QString &text) {
                if (!text.isEmpty())
                    statusBus_->show(text, Prefs::kRemoteLockoutSec * 1000);
            });
    connect(tci_, &TciServer::startRequested, this, [this]() {
        auto *conn = connection_;
        if (!conn->radioRunning()) conn->onStartStop();
    });
    // TCI STOP must not close the radio. WSJT-X sends STOP when TCI
    // RX audio drops (MOX zeros the tap). Mapping that to onStartStop
    // closed the HL2 session and TCI never recovered.
    if (tci_->enabled()) tci_->start();

    // Solar / HF-propagation service — fetches HamQSL, derives per-band
    // ratings for the operator's day/night.  Drives the PROP dock.  It
    // re-arms itself on a Prefs location change internally.
    solar_ = new lyra::solar::SolarService(prefs_, this);
    qrv_ = new lyra::qrv::QrvClient(this);
    if (prefs_) {
        qrv_->prefillCallsignIfEmpty(prefs_->callsign());
        connect(prefs_, &Prefs::callsignChanged, this, [this]() {
            if (qrv_)
                qrv_->prefillCallsignIfEmpty(prefs_->callsign());
        });
    }
    // Protocol 2 is dropped, so only the P1 stream counts as connected.
    auto syncQrv = [this]() {
        if (!qrv_ || (engine_ && engine_->bandReplay()))
            return;     // others see where the radio is, not an old band
        qrv_->setRadioConnected(stream_ && stream_->isRunning());
        const qint64 hz = stream_ ? static_cast<qint64>(stream_->rx1FreqHz()) : 0;
        qrv_->setVfo(hz, engine_ ? engine_->mode() : QString());
    };
    if (stream_) {
        connect(stream_, &lyra::ipc::HL2Stream::runningChanged, this, syncQrv);
        connect(stream_, &lyra::ipc::HL2Stream::rx1FreqChanged, this, syncQrv);
    }
    if (engine_) {
        connect(engine_, &lyra::dsp::WdspEngine::modeChanged, this, syncQrv);
    }
    syncQrv();

    // #193 Companion-app launcher.  When the operator EXPLICITLY picks a profile
    // (Settings "Load" or the front quick-recall dock → ProfileManager
    // ::userLoaded), optionally launch that profile's digital-mode app
    // (VarAC/MSHV/…) after a short delay so Lyra's CAT server + VAC come up
    // first.  Per-machine binding; never fires on the automatic mode-change
    // auto-recall or the startup default; never auto-closes the app.
    companion_ = new lyra::profile::CompanionLauncher(this);
    // Its status messages go to the status bus (moved from MainWindow's
    // status bar at 1a.5c, D3).
    connect(companion_, &lyra::profile::CompanionLauncher::statusMessage,
            this, [this](const QString &m) { statusBus_->show(m, 5000); });
    if (profiles_)
        connect(profiles_, &lyra::profile::ProfileManager::userLoaded,
                companion_, &lyra::profile::CompanionLauncher::launchFor);

    // NCDXF beacon auto-follow engine (drives the Solar panel's Follow
    // dropdown).  Needs the stream to QSY + Prefs to set CWU.
    ncdxfFollow_ = new NcdxfFollow(prefs_, stream_, this);

    // --- 1a.5b: operator alerts, posted by the console as macOS
    // notifications (mapping D8).  The texts are MainWindow's.  MainWindow
    // keeps its status line, header badge and clock warning; the tray toasts,
    // the beep and the message boxes are gone.

    // Own callsign spotted (opt-in, with a cooldown, Settings -> Network).
    connect(spots_, &SpotStore::ownCallSpotted, this,
            [this](const QString &call, const QString &mode, qint64 hz,
                   const QString &text) {
        const QString mhz = QString::number(hz / 1.0e6, 'f', 3);
        const QString body = tr("%1 spotted on %2 MHz %3%4")
                                 .arg(call, mhz, mode,
                                      text.isEmpty() ? QString()
                                                     : QStringLiteral(" — ") + text);
        if (statusBus_) statusBus_->show(tr("★ ") + body, 8000);
        emit alert(QStringLiteral("ownCall"), tr("You've been spotted!"), body, false);
    });

    // Weather alerts (desktop notice and audio chime, each opt-in in
    // Settings -> Weather).  The "Lyra Mac Edition — " prefix lets the operator tell a
    // Lyra alert from other weather notifiers; the log line records exactly
    // what Lyra emitted, and when.
    if (wx_) {
        connect(wx_, &lyra::wx::WxService::toast, this,
                [this](const QString &title, const QString &body) {
            const QString t = QStringLiteral("Lyra Mac Edition — ") + title;
            qWarning().noquote() << "[wx] DESKTOP NOTICE FIRED:" << t << "—" << body;
            emit alert(QStringLiteral("weather"), t, body, false);
        });
        connect(wx_, &lyra::wx::WxService::chime, this, [this]() {
            emit alert(QStringLiteral("chime"), QString(), QString(), true);
        });
    }

    // PC clock drift: the result of a check, a failed check, a failed resync.
    connect(timeSync_, &TimeSync::result, this,
            [this](double, const QString &srv, int sev, const QString &sum) {
        QString body = tr("Network time (%1):\n%2").arg(srv, sum);
        if (sev == TimeSync::Warn)
            body += tr("\n\nYour clock is drifting. NCDXF beacon markers and "
                       "Follow may show the wrong station near the 10-second "
                       "slot boundaries.");
        else if (sev == TimeSync::Bad)
            body += tr("\n\nYour clock is significantly off — NCDXF beacon "
                       "tracking will identify the wrong stations. Sync the "
                       "clock in System Settings → General → Date & Time.");
        emit alert(QStringLiteral("timeSync"), tr("PC clock drift"), body, false);
    });
    connect(timeSync_, &TimeSync::failed, this, [this](const QString &why) {
        emit alert(QStringLiteral("timeSync"), tr("PC clock drift"), why, false);
    });
    connect(timeSync_, &TimeSync::resyncDone, this, [this](bool ok, const QString &msg) {
        if (!ok)
            emit alert(QStringLiteral("timeSync"), tr("Sync time"), msg, false);
    });

    // --- 1a.5c: two status-line advisories MainWindow posted, moved
    // verbatim so the console's status line keeps them.
    if (auto *st = stream_) {
        // RPT (FM repeater offset) dropped because RX1 crossed a band
        // edge — the stream already turned split off and parked VFO B on
        // the new band; this is the operator-visible half (DL1VE).
        connect(st, &lyra::ipc::HL2Stream::rptDropped, this,
                [this](const QString &leftBand) {
            statusBus_->show(tr("RPT off — left %1").arg(leftBand), 4000);
        });
        // Band-plan in/out-of-band advisory: on a band-state transition
        // post a status message (gated like old Lyra on the edge-warning
        // layer + a real region).  The red edge lines are the visual half.
        connect(st, &lyra::ipc::HL2Stream::rx1FreqChanged, this,
                [this, st]() {
            if (!prefs_->bandPlanEdges()
                || prefs_->bandPlanRegion() == QLatin1String("NONE")) {
                lastBandState_ = -1;
                return;
            }
            const double f = double(st->rx1FreqHz());
            const int xv = xvtr_ ? xvtr_->matchingSlot(static_cast<qint64>(st->rx1FreqHz()))
                                 : -1;
            const QString name = xv >= 0 ? xvtr_->slotName(xv)
                                         : bandPlan_->bandContaining(f);
            const int inb = name.isEmpty() ? 0 : 1;
            if (inb == lastBandState_) return;
            lastBandState_ = inb;
            if (inb && xv >= 0)
                statusBus_->show(tr("Xvtr: %1").arg(name), 2500);
            else if (inb)
                statusBus_->show(tr("In band: %1  (%2)")
                                     .arg(name, prefs_->bandPlanRegion()), 2500);
            else
                statusBus_->show(tr("⚠ Out of band — %1 MHz is outside the "
                                    "%2 amateur allocations")
                                     .arg(f / 1.0e6, 0, 'f', 3)
                                     .arg(prefs_->bandPlanRegion()), 5000);
        });
    }

    // The console's keying path.  The native console's MOX, TUN, 2-Tone, VOX
    // and Space presses go through it, and so does MCP transmit, so both see
    // one "console TX live" switch (off at every launch).
    txController_ = new lyra::engine::TxController(stream_, this);

    // MCP server — an MCP client's tools (Claude Code and others) on
    // 127.0.0.1 only, off unless the operator turned it on (Settings →
    // Network).  Its transmit tools key only through txController_, behind
    // the MCP transmit guard.  Built last, so every service its tools read
    // exists.  shutdownServices() stops it first.
    mcp_ = new lyra::mcp::McpServer(this);
#ifdef LYRA_VERSION
    mcp_->setServerVersion(QStringLiteral(LYRA_VERSION));
#endif
    {
        lyra::mcp::EngineServices ms;
        ms.host = this;
        ms.discovery = discovery_;
        ms.stream = stream_;
        ms.engine = engine_;
        ms.prefs = prefs_;
        ms.profiles = profiles_;
        ms.tx = txController_;
        ms.server = mcp_;
        lyra::mcp::installEngineTools(mcp_, ms);
    }
    // Every backup carries the MCP server's restorable settings at their
    // current values, defaults included, so a restore can always put them
    // back.  The server is only read, so a missing one adds nothing.
    lyra::backup::setExportExtras([mcp = QPointer<lyra::mcp::McpServer>(mcp_)] {
        return mcp ? mcp->restorableSettings() : QVariantMap();
    });

    // Backup & Restore — roll an automatic settings snapshot every N launches
    // (Settings → Backup & Restore).  Reads last session's persisted config,
    // so this is a genuine "last known good" you can fall back to.  Taken
    // once the MCP server has its tools, so the snapshot carries their
    // switches; nothing above writes a setting.
    lyra::backup::autoSnapshotOnLaunch();

    if (mcp_->enabled()) mcp_->start();

    // Quit order step host-services: the moved services stop first, while
    // the stream is still open, then the stream's TX callbacks are cleared.
    lifecycle_.started("host-services", [this]() {
        shutdownServices();
        // Clear BOTH TX callback registrations while the stream is open:
        // the EP2 writer thread (source) and the FSM (control) could call
        // into them concurrently.  Both take a brief mutex; afterwards the
        // EP2 writer zero-fills and the FSM's keydown/keyup hooks no-op.
        qWarning("[shutdown] handler-1 ENTRY");
        if (stream_) {
            qWarning("[shutdown] handler-1 step a: registerTxIqSource({}) - start");
            stream_->registerTxIqSource({});
            qWarning("[shutdown] handler-1 step a: done");
            qWarning("[shutdown] handler-1 step b: registerTxControl({}) - start");
            stream_->registerTxControl({});
            qWarning("[shutdown] handler-1 step b: done");
        }
        qWarning("[shutdown] handler-1 EXIT");
    });

    qInfo("[enginehost] constructed");
}

void EngineHost::shutdownServices()
{
    if (shutDown_) {
        qInfo("[shutdown] services: already stopped");
        return;
    }
    shutDown_ = true;
    // Each Phase 1 step adds its services' stops here, in order, with a
    // "[shutdown] services: <step>" line each.

    // Band rewind: the live receiver back, and a save still going gets done.
    qWarning("[shutdown] services: band-live");
    if (bandReplay_)
        bandReplay_->shutdown();

    // IQ player / capture: stop feeding RX1 and close the WAV.
    qWarning("[shutdown] services: iq-stop");
    if (iqSession_)
        iqSession_->shutdown();

    // CW Skim: stop its thread and decoder pool.
    qWarning("[shutdown] services: cwskim-stop");
    if (cwSkim_)
        cwSkim_->shutdown();

    // Keying servers first, so nothing can re-key while the rest stops.
    // MCP: end an MCP key-down and close the clients.
    qWarning("[shutdown] services: mcp-stop");
    if (mcp_)
        mcp_->stop();
    // TCI: release a TCI TX owner (unkeys a TCI key) and close the clients.
    qWarning("[shutdown] services: tci-stop");
    if (tci_)
        tci_->stop();

    // Voice keyer: take the clip injector and the mic record tap off the TX
    // path, so no keyer audio can reach the radio while the rest stops.
    qWarning("[shutdown] services: keyer-unhook");
    lyra::wire::SendpTxClipInject(nullptr);
    lyra::wire::SendpTxMicRecordTap(nullptr);
    g_keyerPlayer.store(nullptr, std::memory_order_release);
    g_keyerRecorder.store(nullptr, std::memory_order_release);

    // Recorder: stop a session still recording, so its WAV is closed and its
    // manifest finished (writer join + finalizeManifest).  A no-op if idle.
    qWarning("[shutdown] services: recorder");
    if (recorder_)
        recorder_->stop();

    // QRV: post QRT while the network is still up (blocks up to 2.5 s; a
    // no-op if this install never joined the board).  MainWindow::closeEvent
    // keeps its own copy until 1a.5c; a second QRT is harmless.
    qWarning("[shutdown] services: qrv-qrt");
    if (qrv_)
        qrv_->flushQrtBlocking(2500);
}

void EngineHost::start()
{
    // Local names as main.cpp had them, so the moved code reads unchanged.
    auto *profiles   = profiles_;
    auto *prefs      = prefs_;
    auto *stream     = stream_;
    auto *wdspEngine = engine_;

    // #49 v3 — the TX DSP rack models now exist (MainWindow members).
    // (1) Flag the active profile ● modified when any rack control changes,
    //     so dirty-tracking covers the rack (operator-confirmed).
    // (2) Apply the default profile NOW (deferred from before MainWindow) so
    //     its rack blobs reach the live models at startup.
    lyra::engine::wiring::rackDirtyTracking(profiles);
    // "[compose]" startup line: the TX rack models exist now (MainWindow
    // members) and must still exist when the startup profile is applied, so
    // capture them right before the apply.
    lyra::engine::ComposeSnap composeSnap;
    composeSnap.rackEq         = lyra::ui::EqModel::instance() != nullptr;
    composeSnap.rackSpeech     = lyra::ui::SpeechModel::instance() != nullptr;
    composeSnap.rackCombinator = lyra::ui::CombinatorModel::instance() != nullptr;
    composeSnap.rackPlate      = lyra::ui::PlateModel::instance() != nullptr;

    // Prefs already restored the last operating mode.  Apply a matching
    // chain: mode-family binding → last active profile → Default.
    profiles->applyDefaultAtStartup(prefs->mode());

    // Startup snapshot lines, after the profile apply (it writes the TX
    // timeout) and before the deferred start.  qWarning, as for the
    // [shutdown] markers: warnings reach lyra-log.txt even with Debug
    // logging off.  The format is frozen; see engine/StartupSnapshot.h.
    {
        const QString txLine = lyra::engine::txSafetySnapshotLine(
            gatherTxSafetySnap(stream, prefs, this
                               ));
        qWarning("%s", qUtf8Printable(txLine));

        composeSnap.xvtrRegistered   = stream->xvtrSlots() != nullptr;
        composeSnap.agcFloorProvider = wdspEngine->hasAgcFloorProvider();
        composeSnap.meterModels      = lyra::ui::MeterModel::liveCount();
        const QString composeLine = lyra::engine::composeSnapshotLine(composeSnap);
        qWarning("%s", qUtf8Printable(composeLine));
    }

    // Defer the WDSP load / wisdom / channel-open to the FIRST
    // event-loop iteration via a zero-delay single-shot.  These steps
    // emit status via logLine signals; if we run them here (before
    // app.exec()) the QML scene isn't live yet, so the lines reach the
    // console via qInfo() but NOT the in-UI Log panel (operator-
    // observed — only [disc]/[strm], which fire after exec, showed).
    // Posting to the event loop means every [wdsp] line lands in the
    // Log panel exactly like [disc]/[strm].
    QTimer::singleShot(0, this, [this]() { startRadioLayer(); });
}

void EngineHost::stop()
{
    lifecycle_.stop();
}

void EngineHost::release()
{
    // Signal the watchdog that teardown completed cleanly before any further
    // work that could itself hang.
    qWarning("[shutdown] app.exec() returned cleanly — clearing watchdog");
    lifecycle_.markTeardownComplete();

    // Destroy the DSP engine while libwdsp is still loaded.  Both are
    // children of the app, which deletes children in creation order, so the
    // WDSP library object (created first) would unload the library before
    // the engine's destructor closed its channels: a crash on exit inside
    // the unloaded library.
    delete engine_;
    engine_ = nullptr;
}

void EngineHost::tuneQrvSpot(qint64 hz, const QString &mode)
{
    // Same carrier + CW-pitch convention as SpotStore::activate, but the
    // focused VFO only (green-border RX1/RX2). Posted Lyra mode is applied
    // as-is — no STD/Logger mapping (qrv_client.md §10.1).
    auto *st = stream_;
    if (!st || hz <= 0 || st->bandReplayRefuses())
        return;
    auto *eng = engine_;
    const bool rx2 = st->subEnabled() && st->focusedRx() == 2;
    const QString lyraMode = lyra::qrv::normalizeMode(mode);
    if (!lyraMode.isEmpty() && prefs_) {
        if (rx2)
            prefs_->setModeRx2(lyraMode);
        else
            prefs_->setMode(lyraMode);
    }
    QString offsetMode = lyraMode;
    if (offsetMode.isEmpty() && prefs_)
        offsetMode = rx2 ? prefs_->modeRx2() : prefs_->mode();
    qint64 dds = hz;
    if (eng && !offsetMode.isEmpty())
        dds -= eng->cwMarkerOffsetForMode(offsetMode);
    dds = std::clamp(dds, qint64(0), qint64(2147483647));
    if (rx2)
        st->setRx2FreqHz(quint32(dds));
    else
        st->setRx1FreqHz(quint32(dds));
    if (statusBus_) {
        statusBus_->show(
            tr("QRV: %1 Hz %2")
                .arg(hz)
                .arg(lyraMode.isEmpty() ? mode : lyraMode),
            2500);
    }
}

void EngineHost::markRadioLayerReady()
{
    if (radioLayerReady_)
        return;
    radioLayerReady_ = true;
    emit radioLayerReadyChanged();
}

} // namespace lyra::engine

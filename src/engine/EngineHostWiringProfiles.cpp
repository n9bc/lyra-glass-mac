// Lyra — engine host wiring: the profile bindings, per-mode auto-recall and
// the "modified" fan-out.  Moved from main.cpp unchanged (ticket 07); see
// engine/EngineHostWiring.h.

#include "engine/EngineHostWiring.h"

#include "combinatormodel.h"
#include "eqmodel.h"
#include "hl2_stream.h"
#include "platemodel.h"
#include "prefs.h"
#include "speechmodel.h"
#include "wdsp_engine.h"
#include "profile/ProfileManager.h"

#include <QObject>

namespace lyra::engine::wiring {

lyra::profile::ProfileBindings profileBindings(lyra::ipc::HL2Stream *stream,
                                               lyra::ui::Prefs *prefs,
                                               lyra::dsp::WdspEngine *wdspEngine)
{
    lyra::profile::ProfileBindings pb;
        pb.isTxActive = [stream]() { return stream->moxActive(); };
        pb.keepsOwnBandwidth = [prefs]() {
            return lyra::profile::ProfileManager::modeFamily(prefs->mode())
                   == QLatin1String("CW");
        };
        pb.capture = [prefs, stream, wdspEngine]() {
            lyra::profile::Profile p;
            // NOTE: mode is deliberately NOT captured — a profile is a pure
            // signal chain; recall never changes the operating mode (§A,
            // Thetis-faithful).  Per-family auto-recall keys on the mode but
            // applies only the chain.
            p.rxBandwidth     = prefs->rxBandwidth();
            p.txBandwidth     = prefs->txBandwidth();
            p.bwLocked        = prefs->bwLocked();
            p.filterLow       = prefs->filterLow();
            p.txFilterLow     = prefs->txFilterLow();
            p.micSource       = prefs->micSource();
            p.micGainDb       = stream->micGainDb();
            p.micBoost        = stream->micBoost();
            p.tuneDriveMode     = prefs->tuneDriveMode();
            p.fixedTuneDrivePct = prefs->fixedTuneDrivePct();
            // tuneDrivePct / txDriveLevel intentionally NOT captured — they are
            // per-band (BandMemory), so capturing them made a band change dirty
            // the profile (operator report 2026-06-16; see Profile.h).
            p.tciRxGainDb     = prefs->tciRxGainDb();
            p.agcMode         = wdspEngine->agcMode();
            p.autoMuteOnTx    = wdspEngine->autoMuteOnTx();
            // #160: ALC ceiling + Leveler trio — operator runs leveler ON for
            // SSB / OFF for digital, so it must ride in the profile.
            p.alcMaxGainLinear     = stream->alcMaxGainLinear();
            p.levelerOn            = stream->levelerOn();
            p.levelerMaxGainLinear = stream->levelerMaxGainLinear();
            p.levelerDecayMs       = stream->levelerDecayMs();
            // v4 (#109/#107/#93): TX modulation knobs — part of "how this setup
            // sounds", so they ride per-profile (PHROT for SSB/ESSB, FM deviation
            // + CTCSS for repeater vs simplex, AM carrier per AM profile).
            p.phrotEnabled    = stream->phrotEnabled();
            p.fmDeviationHz   = stream->fmDeviationHz();
            p.ctcssEnabled    = stream->ctcssEnabled();
            p.ctcssToneHz     = stream->ctcssToneHz();
            p.amCarrierPct    = stream->amCarrierPct();
            p.txTimeoutSec    = stream->txTimeoutSec();
            p.txTimeoutBypass = stream->txTimeoutBypass();
            // Native TX DSP rack (#49 v3) — capture each stage's full state via
            // its live model (a MainWindow member; reached statically since the
            // models aren't in this lambda's scope).  instance() is null until
            // MainWindow builds them, so an early capture just omits the blobs.
            if (auto *m = lyra::ui::EqModel::instance())         p.eq         = m->saveState();
            if (auto *m = lyra::ui::SpeechModel::instance())     p.speech     = m->saveState();
            if (auto *m = lyra::ui::CombinatorModel::instance()) p.combinator = m->saveState();
            if (auto *m = lyra::ui::PlateModel::instance())      p.plate      = m->saveState();
            return p;
        };
        pb.apply = [prefs, stream, wdspEngine](const lyra::profile::Profile &p) {
            // Apply order: BW/lock/filterLow -> source -> gains/dsp.  Mode is
            // intentionally NOT applied (profiles never change the operating
            // mode — §A).  (load() guards this whole pass on !moxActive — §15.25.)
            // Unlock first: while locked, the TX width would drag the RX one along.
            if (!p.bwLocked) prefs->setBwLocked(false);
            prefs->setRxBandwidth(p.rxBandwidth);
            prefs->setTxBandwidth(p.txBandwidth);
            prefs->setBwLocked(p.bwLocked);
            prefs->setFilterLow(p.filterLow);
            if (!p.bwLocked)
                prefs->setTxFilterLow(p.txFilterLow);
            prefs->setMicSource(p.micSource);   // fires the applyTciTxSource gate above
            stream->setMicGainDb(p.micGainDb);
            stream->setMicBoost(p.micBoost);
            prefs->setTuneDriveMode(p.tuneDriveMode);
            prefs->setFixedTuneDrivePct(p.fixedTuneDrivePct);
            // tuneDrivePct / txDriveLevel NOT applied — BandMemory owns per-band
            // TX power + tune drive; a profile load leaves them untouched.
            prefs->setTciRxGainDb(p.tciRxGainDb);
            wdspEngine->setAgcMode(p.agcMode);
            wdspEngine->setAutoMuteOnTx(p.autoMuteOnTx);
            // #160: ALC ceiling + Leveler trio (these forward to the live TXA
            // chain via the txControl_ seam; safe to push any time).
            stream->setAlcMaxGainLinear(p.alcMaxGainLinear);
            stream->setLevelerOn(p.levelerOn);
            stream->setLevelerMaxGainLinear(p.levelerMaxGainLinear);
            stream->setLevelerDecayMs(p.levelerDecayMs);
            // v4 (#109/#107/#93): TX modulation knobs (forward through the
            // txControl_ seam; CTCSS run stays FM-gated via applyCtcssRun, PHROT
            // stays digital-gated via applyPhrotRun — safe to push any time).
            stream->setPhrotEnabled(p.phrotEnabled);
            stream->setFmDeviationHz(p.fmDeviationHz);
            stream->setCtcssEnabled(p.ctcssEnabled);
            stream->setCtcssToneHz(p.ctcssToneHz);
            stream->setAmCarrierPct(p.amCarrierPct);
            stream->setTxTimeoutSec(p.txTimeoutSec);
            stream->setTxTimeoutBypass(p.txTimeoutBypass);
            // Native TX DSP rack (#49 v3) — apply each stage to its live model.
            // Tolerant: an empty blob (pre-rack profile) leaves the stage at its
            // current state.  Runs after the wire chain so it never interleaves
            // with the BW/source switches above.
            if (auto *m = lyra::ui::EqModel::instance())         m->loadState(p.eq);
            if (auto *m = lyra::ui::SpeechModel::instance())     m->loadState(p.speech);
            if (auto *m = lyra::ui::CombinatorModel::instance()) m->loadState(p.combinator);
            if (auto *m = lyra::ui::PlateModel::instance())      m->loadState(p.plate);
        };
    return pb;
}

void profilesFollow(lyra::ipc::HL2Stream *stream, lyra::ui::Prefs *prefs,
                    lyra::dsp::WdspEngine *wdspEngine,
                    lyra::profile::ProfileManager *profiles)
{
        // Per-mode auto-recall: switching to a mode bound to a profile recalls
        // it (DIGU/DIGL -> TCI-source profile), mid-TX-guarded inside load().
        QObject::connect(prefs, &lyra::ui::Prefs::modeChanged, profiles,
                         [prefs, profiles]() { profiles->onModeChanged(prefs->mode()); });

        // Dirty-refresh fan-out (Stage 0c): every live-state source that
        // capture() reads re-runs ProfileManager::refreshModified() so the
        // "● modified" indicator (Settings → Profiles + the front dock)
        // stays live.  refreshModified() early-returns while load() is
        // applying, so the apply-time setter storm never churns the flag.
        // Qt drops the trailing signal args for the arg-less slot.
        // modeChanged is NOT here — mode isn't a profile field, so changing
        // mode must not mark the active profile "modified" (it stays wired
        // to onModeChanged below for the per-family auto-recall).
        for (auto sig : {&lyra::ui::Prefs::rxBandwidthChanged,
                         &lyra::ui::Prefs::txBandwidthChanged,
                         &lyra::ui::Prefs::bwLockedChanged,
                         &lyra::ui::Prefs::filterLowChanged,
                         &lyra::ui::Prefs::txFilterLowChanged,
                         &lyra::ui::Prefs::micSourceChanged,
                         &lyra::ui::Prefs::tuneDriveModeChanged,
                         &lyra::ui::Prefs::fixedTuneDrivePctChanged,
                         &lyra::ui::Prefs::tciRxGainDbChanged})
            QObject::connect(prefs, sig, profiles,
                             &lyra::profile::ProfileManager::refreshModified);
        QObject::connect(stream, &lyra::ipc::HL2Stream::micGainDbChanged, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
        QObject::connect(stream, &lyra::ipc::HL2Stream::micBoostChanged, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
        // txDriveLevelChanged intentionally NOT wired — TX drive is per-band
        // (BandMemory), not a profile field, so it must not affect "modified".
        QObject::connect(stream, &lyra::ipc::HL2Stream::txTimeoutSecChanged, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
        QObject::connect(stream, &lyra::ipc::HL2Stream::txTimeoutBypassChanged, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
        QObject::connect(wdspEngine, &lyra::dsp::WdspEngine::agcModeChanged, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
        QObject::connect(wdspEngine, &lyra::dsp::WdspEngine::autoMuteOnTxChanged, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
}

void rackDirtyTracking(lyra::profile::ProfileManager *profiles)
{
    if (auto *m = lyra::ui::EqModel::instance()) {
        QObject::connect(m, &lyra::ui::EqModel::bandsChanged, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
        QObject::connect(m, &lyra::ui::EqModel::bypassChanged, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
        QObject::connect(m, &lyra::ui::EqModel::makeupDbChanged, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
    }
    if (auto *m = lyra::ui::SpeechModel::instance())
        QObject::connect(m, &lyra::ui::SpeechModel::changed, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
    if (auto *m = lyra::ui::CombinatorModel::instance()) {
        QObject::connect(m, &lyra::ui::CombinatorModel::paramsChanged, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
        QObject::connect(m, &lyra::ui::CombinatorModel::bypassChanged, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
    }
    if (auto *m = lyra::ui::PlateModel::instance()) {
        QObject::connect(m, &lyra::ui::PlateModel::paramsChanged, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
        QObject::connect(m, &lyra::ui::PlateModel::bypassChanged, profiles,
                         &lyra::profile::ProfileManager::refreshModified);
    }
}

} // namespace lyra::engine::wiring

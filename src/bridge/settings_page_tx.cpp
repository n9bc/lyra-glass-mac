// Lyra — native Settings entries for the transmit pages: TX (SettingsDialog::
// buildTxTab), VOX (buildVoxTab) and CW (buildCwTab).  Same HL2Stream /
// WdspEngine setters as the classic tabs; each clamps and persists.
//
// Turning VOX on keys the radio on voice, so it is not an entry here: the
// page's switch runs the facade's "vox.toggle", which goes through
// TxController like the console's VOX button (inert while console TX is off).

#include "bridge/settings_pages_internal.h"

#include "hl2_stream.h"
#include "prefs.h"
#include "wdsp_engine.h"

#include <QVariantMap>

namespace lyra::bridge::settings_pages {

namespace {

using lyra::ipc::HL2Stream;

std::function<bool(const double &)> betweenReal(double lo, double hi)
{
    return [lo, hi](const double &v) { return v >= lo && v <= hi; };
}

void registerVox(Table &t)
{
    t.entries["vox.enabled"] = {[](const Services &s) -> QVariant {
        return s.stream ? QVariant(s.stream->voxEnabled()) : QVariant();
    }, nullptr};
    bind(t, "vox.thresholdDbfs", &Services::stream, &HL2Stream::voxThresholdDbfs,
         &HL2Stream::setVoxThresholdDbfs, betweenReal(-80, 0));
    bind(t, "vox.openMs", &Services::stream, &HL2Stream::voxOpenMs, &HL2Stream::setVoxOpenMs, between(0, 500));
    bind(t, "vox.hangMs", &Services::stream, &HL2Stream::voxHangMs, &HL2Stream::setVoxHangMs, between(0, 3000));
    bind(t, "vox.antiVoxOn", &Services::stream, &HL2Stream::voxAntiVoxOn, &HL2Stream::setVoxAntiVoxOn);
    bind(t, "vox.antiVoxDbfs", &Services::stream, &HL2Stream::voxAntiVoxDbfs, &HL2Stream::setVoxAntiVoxDbfs,
         betweenReal(-90, 0));
    // The live meters, polled by the page (≈20 Hz on the stream).
    t.entries["vox.levels"] = {[](const Services &s) -> QVariant {
        if (!s.stream) return {};
        return QVariantMap{{QStringLiteral("mic"), s.stream->voxMicDbfs()},
                           {QStringLiteral("rx"), s.stream->voxRxDbfs()},
                           {QStringLiteral("keying"), s.stream->voxKeying()}};
    }, nullptr};
}

// The CW keyer.  None of these key the radio: they configure the gateware and
// host keyers, which key only on a paddle, the KEY jack or CW text.  The pitch is
// the engine's single CW pitch (the console's Pitch control edits the same value).
// The classic tab's "CW key over COM port" group is left out on the Mac, with
// the CAT / Serial page.
void registerCw(Table &t)
{
    bind(t, "cw.speedWpm", &Services::stream, &HL2Stream::cwKeyerSpeedWpm, &HL2Stream::setCwKeyerSpeedWpm,
         between(1, 60));
    bind(t, "cw.pitchHz", &Services::engine, &lyra::dsp::WdspEngine::cwPitchHz,
         &lyra::dsp::WdspEngine::setCwPitchHz, between(200, 1500));
    bind(t, "cw.weight", &Services::stream, &HL2Stream::cwKeyerWeight, &HL2Stream::setCwKeyerWeight,
         between(33, 66));
    bind(t, "cw.iambic", &Services::stream, &HL2Stream::cwIambic, &HL2Stream::setCwIambic);
    bind(t, "cw.modeB", &Services::stream, &HL2Stream::cwModeB, &HL2Stream::setCwModeB);
    bind(t, "cw.reversePaddles", &Services::stream, &HL2Stream::cwRevPaddle, &HL2Stream::setCwRevPaddle);
    bind(t, "cw.strictSpacing", &Services::stream, &HL2Stream::cwStrictSpacing,
         &HL2Stream::setCwStrictSpacing);
    bind(t, "cw.breakIn", &Services::stream, &HL2Stream::cwBreakInMode, &HL2Stream::setCwBreakInMode,
         between(0, 2));
    bind(t, "cw.hangMs", &Services::stream, &HL2Stream::cwHangDelayMs, &HL2Stream::setCwHangDelayMs,
         between(0, 1000));
    bind(t, "cw.sidetoneOn", &Services::stream, &HL2Stream::cwSidetoneOn, &HL2Stream::setCwSidetoneOn);
    bind(t, "cw.sidetoneLevel", &Services::stream, &HL2Stream::cwSidetoneLevel,
         &HL2Stream::setCwSidetoneLevel, between(0, 127));
}

// The TX page.  Each value configures how a transmission behaves; none starts
// one.  TX Inhibit only locks keying out (engaging it while keyed drops to
// receive); releasing it lets the console's TX controls work again, still
// behind TX LIVE.  The tune and digital drive levels and the mic source are
// Prefs keys, which the page binds directly.
void registerTx(Table &t)
{
    // TR sequencing (HL2Stream's 1..500 ms FSM delays).
    bind(t, "tx.moxDelayMs", &Services::stream, &HL2Stream::moxDelayMs, &HL2Stream::setMoxDelayMs, between(1, 500));
    bind(t, "tx.rfDelayMs", &Services::stream, &HL2Stream::rfDelayMs, &HL2Stream::setRfDelayMs, between(1, 500));
    bind(t, "tx.spaceMoxDelayMs", &Services::stream, &HL2Stream::spaceMoxDelayMs, &HL2Stream::setSpaceMoxDelayMs,
         between(1, 500));
    bind(t, "tx.pttOutDelayMs", &Services::stream, &HL2Stream::pttOutDelayMs, &HL2Stream::setPttOutDelayMs,
         between(1, 500));
    bind(t, "tx.txStopDelayMs", &Services::stream, &HL2Stream::txStopDelayMs, &HL2Stream::setTxStopDelayMs,
         between(1, 500));
    // The classic tab's "Restore hot-switch-safe defaults": the bench-validated
    // delays, safe for typical solid-state HF linears.
    t.actions["tx.restoreDelays"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.stream) return {};
        s.stream->setMoxDelayMs(15);
        s.stream->setRfDelayMs(50);
        s.stream->setSpaceMoxDelayMs(13);
        s.stream->setPttOutDelayMs(5);
        s.stream->setTxStopDelayMs(10);
        return true;
    };

    // Mic, ALC, leveler and phase rotator (WDSP TXA).
    bind(t, "tx.micBoost", &Services::stream, &HL2Stream::micBoost, &HL2Stream::setMicBoost);
    bind(t, "tx.micGainDb", &Services::stream, &HL2Stream::micGainDb, &HL2Stream::setMicGainDb,
         betweenReal(-90, 40));
    bind(t, "tx.alcMaxGain", &Services::stream, &HL2Stream::alcMaxGainLinear, &HL2Stream::setAlcMaxGainLinear,
         betweenReal(0, 120));
    bind(t, "tx.alcDecayMs", &Services::stream, &HL2Stream::alcDecayMs, &HL2Stream::setAlcDecayMs, between(1, 50));
    bind(t, "tx.levelerOn", &Services::stream, &HL2Stream::levelerOn, &HL2Stream::setLevelerOn);
    bind(t, "tx.levelerMaxGain", &Services::stream, &HL2Stream::levelerMaxGainLinear,
         &HL2Stream::setLevelerMaxGainLinear, betweenReal(0, 20));
    bind(t, "tx.levelerDecayMs", &Services::stream, &HL2Stream::levelerDecayMs, &HL2Stream::setLevelerDecayMs,
         between(1, 5000));
    bind(t, "tx.phrot", &Services::stream, &HL2Stream::phrotEnabled, &HL2Stream::setPhrotEnabled);

    // Waterfall ID (#175).  Arming is the console's WF ID chip, not a setting:
    // it is off at every launch.  The level's ceiling (0.065) is Prefs' own.
    bind(t, "tx.wfIdLevel", &Services::prefs, &lyra::ui::Prefs::wfIdLevel,
         &lyra::ui::Prefs::setWfIdLevel, betweenReal(0, 0.065));
    bind(t, "tx.wfIdIntervalMin", &Services::prefs, &lyra::ui::Prefs::wfIdIntervalMin,
         &lyra::ui::Prefs::setWfIdIntervalMin, between(0, 20));

    // AM and FM.
    bind(t, "tx.amCarrierPct", &Services::stream, &HL2Stream::amCarrierPct, &HL2Stream::setAmCarrierPct,
         betweenReal(0, 100));
    bind(t, "tx.fmDeviationHz", &Services::stream, &HL2Stream::fmDeviationHz, &HL2Stream::setFmDeviationHz,
         betweenReal(1000, 6000));
    bind(t, "tx.fmEmphasis", &Services::stream, &HL2Stream::fmEmphasisMode, &HL2Stream::setFmEmphasisMode,
         between(0, 1));
    bind(t, "tx.ctcssOn", &Services::stream, &HL2Stream::ctcssEnabled, &HL2Stream::setCtcssEnabled);
    // 0 = no encode; the setter snaps anything else to the standard tone table.
    bind(t, "tx.ctcssToneHz", &Services::stream, &HL2Stream::ctcssToneHz, &HL2Stream::setCtcssToneHz,
         betweenReal(0, 260));

    // Protection.
    bind(t, "tx.attOnTx", &Services::stream, &HL2Stream::attOnTxEnabled, &HL2Stream::setAttOnTxEnabled);
    bind(t, "tx.attOnTxDb", &Services::stream, &HL2Stream::attOnTxDb, &HL2Stream::setAttOnTxDb, between(0, 31));
    bind(t, "tx.rx2GroundOnTx", &Services::stream, &HL2Stream::rx2GroundOnTx, &HL2Stream::setRx2GroundOnTx);
    bind(t, "tx.inhibit", &Services::stream, &HL2Stream::txInhibit, &HL2Stream::setTxInhibit);
    bind(t, "tx.swrProtect", &Services::stream, &HL2Stream::swrProtectEnabled, &HL2Stream::setSwrProtectEnabled);
    bind(t, "tx.swrLimit", &Services::stream, &HL2Stream::swrProtectLimit, &HL2Stream::setSwrProtectLimit,
         betweenReal(HL2Stream::kSwrProtectMinLimit, HL2Stream::kSwrProtectMaxLimit));
    bind(t, "tx.swrDuringTune", &Services::stream, &HL2Stream::swrProtectDuringTune,
         &HL2Stream::setSwrProtectDuringTune);
    bind(t, "tx.swrAction", &Services::stream, &HL2Stream::swrProtectAction, &HL2Stream::setSwrProtectAction,
         between(0, 1));
    bind(t, "tx.foldFloorPct", &Services::stream, &HL2Stream::foldMinDrivePct, &HL2Stream::setFoldMinDrivePct,
         between(1, 90));
}

} // namespace

void registerTxPages(Table &t)
{
    registerTx(t);
    registerVox(t);
    registerCw(t);
}

} // namespace lyra::bridge::settings_pages

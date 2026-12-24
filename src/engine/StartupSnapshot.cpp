// Lyra — startup snapshot lines (see StartupSnapshot.h).
//
// Every key is written out literally, in the frozen order, so
// scratch/startup_snapshot.cmake can check the sequence.  Numbers go through
// QString::number, which always uses '.' as the decimal point, so a
// comma-decimal macOS locale cannot change the line.

#include "engine/StartupSnapshot.h"

namespace lyra::engine {

namespace {

QString flag(bool v) { return v ? QStringLiteral("1") : QStringLiteral("0"); }
QString num(int v) { return QString::number(v); }
QString num2(double v) { return QString::number(v, 'f', 2); }
QString text(const QString &v) { return v.isEmpty() ? QStringLiteral("-") : v; }

QString swrActionName(int a)
{
    if (a == 0) return QStringLiteral("cut");
    if (a == 1) return QStringLiteral("fold");
    return QString::number(a);
}

// The transport flag alone picks the form; the other transport's leftover
// fields are ignored.
QString catBind(const CatSnap &c)
{
    if (c.tcp)
        return QStringLiteral("tcp:") + text(c.host) + QLatin1Char(':') + num(c.tcpPort);
    return QStringLiteral("serial:") + text(c.port);
}

} // namespace

QString txSafetySnapshotLine(const TxSafetySnap &s)
{
    QString l;
    l += QStringLiteral("[txsafety] timeout_s=") + num(s.timeoutSec);
    l += QStringLiteral(" timeout_bypass=") + flag(s.timeoutBypass);
    l += QStringLiteral(" inhibit=") + flag(s.inhibit);
    l += QStringLiteral(" swr_protect=") + flag(s.swrProtect);
    l += QStringLiteral(" swr_limit=") + num2(s.swrLimit);
    l += QStringLiteral(" swr_tune=") + flag(s.swrDuringTune);
    l += QStringLiteral(" swr_action=") + swrActionName(s.swrAction);
    l += QStringLiteral(" fold_min_pct=") + num(s.foldMinPct);
    l += QStringLiteral(" mox_delay_ms=") + num(s.moxDelayMs);
    l += QStringLiteral(" rf_delay_ms=") + num(s.rfDelayMs);
    l += QStringLiteral(" space_mox_delay_ms=") + num(s.spaceMoxDelayMs);
    l += QStringLiteral(" ptt_out_delay_ms=") + num(s.pttOutDelayMs);
    l += QStringLiteral(" tx_stop_delay_ms=") + num(s.txStopDelayMs);
    l += QStringLiteral(" pa=") + flag(s.pa);
    l += QStringLiteral(" cap_w=") + num2(s.capW);
    l += QStringLiteral(" cap_armed=") + flag(s.capArmed);
    l += QStringLiteral(" drive_raw=") + num(s.driveRaw);
    l += QStringLiteral(" max_drive_pct=") + num(s.maxDrivePct);
    l += QStringLiteral(" att_on_tx=") + flag(s.attOnTx);
    l += QStringLiteral(" att_on_tx_db=") + num(s.attOnTxDb);
    l += QStringLiteral(" vox=") + flag(s.vox);
    l += QStringLiteral(" vox_thr_dbfs=") + num2(s.voxThrDbfs);
    l += QStringLiteral(" vox_open_ms=") + num(s.voxOpenMs);
    l += QStringLiteral(" vox_hang_ms=") + num(s.voxHangMs);
    l += QStringLiteral(" antivox=") + flag(s.antiVox);
    l += QStringLiteral(" antivox_dbfs=") + num2(s.antiVoxDbfs);
    l += QStringLiteral(" hw_ptt=") + flag(s.hwPtt);
    l += QStringLiteral(" space_ptt=") + flag(s.spacePtt);
    l += QStringLiteral(" split=") + flag(s.split);
    l += QStringLiteral(" rpt=") + flag(s.rpt);
    l += QStringLiteral(" serial_ptt_en=") + flag(s.serialPtt.enabled);
    l += QStringLiteral(" serial_ptt_run=") + flag(s.serialPtt.running);
    l += QStringLiteral(" serial_ptt_port=") + text(s.serialPtt.port);
    l += QStringLiteral(" serial_cw_en=") + flag(s.serialCw.enabled);
    l += QStringLiteral(" serial_cw_run=") + flag(s.serialCw.running);
    l += QStringLiteral(" serial_cw_port=") + text(s.serialCw.port);
    l += QStringLiteral(" cat1_en=") + flag(s.cat[0].enabled);
    l += QStringLiteral(" cat1_run=") + flag(s.cat[0].running);
    l += QStringLiteral(" cat1_bind=") + catBind(s.cat[0]);
    l += QStringLiteral(" cat2_en=") + flag(s.cat[1].enabled);
    l += QStringLiteral(" cat2_run=") + flag(s.cat[1].running);
    l += QStringLiteral(" cat2_bind=") + catBind(s.cat[1]);
    l += QStringLiteral(" cat3_en=") + flag(s.cat[2].enabled);
    l += QStringLiteral(" cat3_run=") + flag(s.cat[2].running);
    l += QStringLiteral(" cat3_bind=") + catBind(s.cat[2]);
    l += QStringLiteral(" tci_en=") + flag(s.tci.enabled);
    l += QStringLiteral(" tci_run=") + flag(s.tci.running);
    l += QStringLiteral(" tci_bind=") + text(s.tci.host) + QLatin1Char(':') + num(s.tci.port);
    return l;
}

QString composeSnapshotLine(const ComposeSnap &s)
{
    QString l;
    l += QStringLiteral("[compose] xvtr_registered=") + flag(s.xvtrRegistered);
    l += QStringLiteral(" agc_floor_provider=") + flag(s.agcFloorProvider);
    l += QStringLiteral(" rack_eq=") + flag(s.rackEq);
    l += QStringLiteral(" rack_speech=") + flag(s.rackSpeech);
    l += QStringLiteral(" rack_combinator=") + flag(s.rackCombinator);
    l += QStringLiteral(" rack_plate=") + flag(s.rackPlate);
    l += QStringLiteral(" meter_models=") + num(s.meterModels);
    return l;
}

} // namespace lyra::engine

// Offline test for the "[txsafety]" and "[compose]" startup lines
// (src/engine/StartupSnapshot.h).  The golden strings freeze the format:
// key order, 0/1 booleans, two-place doubles whatever the locale, "-" for an
// empty string, and a CAT bind chosen by the transport flag alone.
//   build: cmake --build build --target test_startup_snapshot
//   run:   build/test_startup_snapshot   (or ctest -R '^startup_snapshot$')
#include "engine/StartupSnapshot.h"

#include <QLocale>
#include <QString>

#include <cstdio>

using lyra::engine::ComposeSnap;
using lyra::engine::TxSafetySnap;
using lyra::engine::composeSnapshotLine;
using lyra::engine::txSafetySnapshotLine;

static int g_failures = 0;

static void check(const char *name, const QString &got, const QString &want)
{
    const bool ok = got == want;
    std::printf("  %-24s %s\n", name, ok ? "PASS" : "FAIL");
    if (ok) return;
    ++g_failures;
    // Point at the first differing character, so a long line is readable.
    int i = 0;
    while (i < got.size() && i < want.size() && got[i] == want[i]) ++i;
    std::printf("    first difference at column %d\n    got:  %s\n    want: %s\n", i,
                qUtf8Printable(got.mid(i, 60)), qUtf8Printable(want.mid(i, 60)));
}

// The code defaults (recon-snapshot.md §1), as a fresh install reports them.
static TxSafetySnap defaultsSnap()
{
    TxSafetySnap s;
    s.timeoutSec = 600;
    s.swrProtect = true; s.swrLimit = 5.0; s.swrDuringTune = true; s.foldMinPct = 10;
    s.moxDelayMs = 15; s.rfDelayMs = 50; s.spaceMoxDelayMs = 13; s.pttOutDelayMs = 5; s.txStopDelayMs = 10;
    s.maxDrivePct = 100;
    s.attOnTx = true; s.attOnTxDb = 31;
    s.voxThrDbfs = -35; s.voxOpenMs = 10; s.voxHangMs = 300; s.antiVox = true; s.antiVoxDbfs = -45;
    s.spacePtt = true;
    for (auto &c : s.cat) { c.tcp = false; c.port = QString(); c.host = QStringLiteral("127.0.0.1"); c.tcpPort = 60000; }
    s.tci.host = QStringLiteral("127.0.0.1"); s.tci.port = 40001;
    return s;
}

// Every printed value differs from defaultsSnap() and every boolean is
// flipped.  The CAT entries keep leftover fields from the other transport.
static TxSafetySnap everyFieldChangedSnap()
{
    TxSafetySnap s;
    s.timeoutSec = 900; s.timeoutBypass = true; s.inhibit = true;
    s.swrProtect = false; s.swrLimit = 2.5; s.swrDuringTune = false; s.swrAction = 1; s.foldMinPct = 25;
    s.moxDelayMs = 20; s.rfDelayMs = 60; s.spaceMoxDelayMs = 14; s.pttOutDelayMs = 6; s.txStopDelayMs = 11;
    s.pa = true; s.capW = 5.5; s.capArmed = true; s.driveRaw = 128; s.maxDrivePct = 90;
    s.attOnTx = false; s.attOnTxDb = 20;
    s.vox = true; s.voxThrDbfs = -42.25; s.voxOpenMs = 12; s.voxHangMs = 500; s.antiVox = false; s.antiVoxDbfs = -30;
    s.hwPtt = true; s.spacePtt = false; s.split = true; s.rpt = true;
    s.serialPtt = {true, true, QStringLiteral("cu.usbserial-A1")};
    s.serialCw  = {true, true, QStringLiteral("cu.usbserial-B2")};
    s.cat[0] = {true, true, true,  QStringLiteral("cu.stale"),     QStringLiteral("127.0.0.1"), 60001};
    s.cat[1] = {true, true, false, QStringLiteral("cu.usbmodem3"), QStringLiteral("10.0.0.2"),  60000};
    s.cat[2] = {true, true, true,  QStringLiteral("cu.stale"),     QString(),                   60002};
    s.tci = {true, true, QStringLiteral("0.0.0.0"), 50001};
    return s;
}

static const QString kDefaults = QStringLiteral(
    "[txsafety] timeout_s=600 timeout_bypass=0 inhibit=0 swr_protect=1 swr_limit=5.00 swr_tune=1 swr_action=cut fold_min_pct=10 mox_delay_ms=15 rf_delay_ms=50 space_mox_delay_ms=13 ptt_out_delay_ms=5 tx_stop_delay_ms=10 pa=0 cap_w=0.00 cap_armed=0 drive_raw=0 max_drive_pct=100 att_on_tx=1 att_on_tx_db=31 vox=0 vox_thr_dbfs=-35.00 vox_open_ms=10 vox_hang_ms=300 antivox=1 antivox_dbfs=-45.00 hw_ptt=0 space_ptt=1 split=0 rpt=0 serial_ptt_en=0 serial_ptt_run=0 serial_ptt_port=- serial_cw_en=0 serial_cw_run=0 serial_cw_port=- cat1_en=0 cat1_run=0 cat1_bind=serial:- cat2_en=0 cat2_run=0 cat2_bind=serial:- cat3_en=0 cat3_run=0 cat3_bind=serial:- tci_en=0 tci_run=0 tci_bind=127.0.0.1:40001");

static const QString kEveryFieldChanged = QStringLiteral(
    "[txsafety] timeout_s=900 timeout_bypass=1 inhibit=1 swr_protect=0 swr_limit=2.50 swr_tune=0 swr_action=fold fold_min_pct=25 mox_delay_ms=20 rf_delay_ms=60 space_mox_delay_ms=14 ptt_out_delay_ms=6 tx_stop_delay_ms=11 pa=1 cap_w=5.50 cap_armed=1 drive_raw=128 max_drive_pct=90 att_on_tx=0 att_on_tx_db=20 vox=1 vox_thr_dbfs=-42.25 vox_open_ms=12 vox_hang_ms=500 antivox=0 antivox_dbfs=-30.00 hw_ptt=1 space_ptt=0 split=1 rpt=1 serial_ptt_en=1 serial_ptt_run=1 serial_ptt_port=cu.usbserial-A1 serial_cw_en=1 serial_cw_run=1 serial_cw_port=cu.usbserial-B2 cat1_en=1 cat1_run=1 cat1_bind=tcp:127.0.0.1:60001 cat2_en=1 cat2_run=1 cat2_bind=serial:cu.usbmodem3 cat3_en=1 cat3_run=1 cat3_bind=tcp:-:60002 tci_en=1 tci_run=1 tci_bind=0.0.0.0:50001");

static const QString kMixedBools = QStringLiteral(
    "[txsafety] timeout_s=900 timeout_bypass=0 inhibit=1 swr_protect=1 swr_limit=2.50 swr_tune=0 swr_action=fold fold_min_pct=25 mox_delay_ms=20 rf_delay_ms=60 space_mox_delay_ms=14 ptt_out_delay_ms=6 tx_stop_delay_ms=11 pa=1 cap_w=5.50 cap_armed=0 drive_raw=128 max_drive_pct=90 att_on_tx=0 att_on_tx_db=20 vox=1 vox_thr_dbfs=-42.25 vox_open_ms=12 vox_hang_ms=500 antivox=0 antivox_dbfs=-30.00 hw_ptt=0 space_ptt=1 split=1 rpt=0 serial_ptt_en=1 serial_ptt_run=0 serial_ptt_port=cu.usbserial-A1 serial_cw_en=0 serial_cw_run=1 serial_cw_port=cu.usbserial-B2 cat1_en=1 cat1_run=0 cat1_bind=tcp:127.0.0.1:60001 cat2_en=0 cat2_run=1 cat2_bind=serial:cu.usbmodem3 cat3_en=1 cat3_run=0 cat3_bind=tcp:-:60002 tci_en=0 tci_run=1 tci_bind=0.0.0.0:50001");

int main()
{
    std::printf("test_startup_snapshot\n");

    check("defaults", txSafetySnapshotLine(defaultsSnap()), kDefaults);
    check("every_field_changed", txSafetySnapshotLine(everyFieldChangedSnap()), kEveryFieldChanged);

    {
        // Neighbouring booleans set opposite, so a swapped pair fails.
        TxSafetySnap s = everyFieldChangedSnap();
        s.timeoutBypass = false; s.inhibit = true;
        s.swrProtect = true; s.swrDuringTune = false;
        s.capArmed = false;
        s.hwPtt = false; s.spacePtt = true; s.split = true; s.rpt = false;
        s.serialPtt.enabled = true; s.serialPtt.running = false;
        s.serialCw.enabled = false; s.serialCw.running = true;
        s.cat[0].enabled = true;  s.cat[0].running = false;
        s.cat[1].enabled = false; s.cat[1].running = true;
        s.cat[2].enabled = true;  s.cat[2].running = false;
        s.tci.enabled = false; s.tci.running = true;
        check("mixed_bools", txSafetySnapshotLine(s), kMixedBools);
    }

    {
        // A comma-decimal locale must not leak into the numbers.
        const QLocale saved;
        QLocale::setDefault(QLocale(QLocale::German));
        check("german_locale", txSafetySnapshotLine(everyFieldChangedSnap()), kEveryFieldChanged);
        QLocale::setDefault(saved);
    }

    {
        TxSafetySnap s = defaultsSnap();
        s.swrAction = 7;
        const QString line = txSafetySnapshotLine(s);
        check("unknown_swr_action", line.contains(QStringLiteral(" swr_action=7 ")) ? QStringLiteral("ok") : line,
              QStringLiteral("ok"));
    }

    {
        TxSafetySnap s = defaultsSnap();
        s.tci.host = QString();
        s.tci.port = 40001;
        const QString line = txSafetySnapshotLine(s);
        check("empty_tci_host", line.endsWith(QStringLiteral(" tci_bind=-:40001")) ? QStringLiteral("ok") : line,
              QStringLiteral("ok"));
    }

    check("compose", composeSnapshotLine(ComposeSnap{true, true, true, true, true, true, 2}),
          QStringLiteral("[compose] xvtr_registered=1 agc_floor_provider=1 rack_eq=1 rack_speech=1 rack_combinator=1 rack_plate=1 meter_models=2"));
    check("compose_mixed", composeSnapshotLine(ComposeSnap{true, false, true, false, false, true, 3}),
          QStringLiteral("[compose] xvtr_registered=1 agc_floor_provider=0 rack_eq=1 rack_speech=0 rack_combinator=0 rack_plate=1 meter_models=3"));

    std::printf("%s (%d failure%s)\n", g_failures ? "FAILED" : "ok", g_failures, g_failures == 1 ? "" : "s");
    return g_failures ? 1 : 0;
}

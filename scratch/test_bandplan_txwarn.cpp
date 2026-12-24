// Offline test for the transmit out-of-band advisory (src/bandplan.h
// txEmission / txWarning), ported from PanadapterPanel.qml's txWarn binding,
// and for the band-edge and US licence-class edge lists the native console
// draws (BandPlan::edges / classEdges).  No radio, no Prefs file: a BandPlan
// with no Prefs reads as region US.
//   build: cmake --build build --target test_bandplan_txwarn
//   run:   build/test_bandplan_txwarn   (or ctest -R '^bandplan_txwarn$')
#include "bandplan.h"

#include <QString>
#include <QVariantList>
#include <QVariantMap>

#include <cmath>
#include <cstdio>

using lyra::ui::BandPlan;
using lyra::ui::TxEmission;
using lyra::ui::TxWarning;
using lyra::ui::TxWarningInput;

static int g_failures = 0;

static void check(const char *name, bool ok, const QString &detail = QString())
{
    std::printf("  %-44s %s\n", name, ok ? "PASS" : "FAIL");
    if (ok) return;
    ++g_failures;
    if (!detail.isEmpty()) std::printf("    %s\n", qUtf8Printable(detail));
}

static bool near(double a, double b) { return std::fabs(a - b) < 0.5; }

static TxWarningInput usb(double carrierHz)
{
    TxWarningInput in;
    in.carrierHz = carrierHz;
    in.mode = QStringLiteral("USB");
    in.txLowHz = 100;
    in.txHighHz = 2900;
    in.fmDeviationHz = 5000;
    return in;
}

static TxWarning warn(const TxWarningInput &in, const char *region = "US")
{
    return lyra::ui::txWarning(QString::fromLatin1(region), QStringLiteral("AUTO"), in);
}

static void testEmission()
{
    std::printf("txEmission\n");
    TxEmission e = lyra::ui::txEmission(QStringLiteral("cwu"), 7030000, 100, 2900, 5000);
    check("CW is the carrier +/- 150 Hz, any case", near(e.minHz, 7029850) && near(e.maxHz, 7030150));
    e = lyra::ui::txEmission(QStringLiteral("DIGU"), 14074000, 100, 2900, 5000);
    check("USB / DIGU sits above the carrier", near(e.minHz, 14074100) && near(e.maxHz, 14076900));
    e = lyra::ui::txEmission(QStringLiteral("LSB"), 7200000, 100, 2900, 5000);
    check("LSB / DIGL sits below the carrier", near(e.minHz, 7197100) && near(e.maxHz, 7199900));
    e = lyra::ui::txEmission(QStringLiteral("FM"), 29600000, 100, 2900, 5000);
    check("FM is +/- (deviation + 3 kHz)", near(e.minHz, 29592000) && near(e.maxHz, 29608000));
    e = lyra::ui::txEmission(QStringLiteral("AM"), 3885000, 100, 4000, 5000);
    check("AM and the rest are +/- the high edge", near(e.minHz, 3881000) && near(e.maxHz, 3889000));
}

static void testWarning()
{
    std::printf("txWarning\n");
    check("in band: no warning", !warn(usb(14200000)).out());

    TxWarning w = warn(usb(14348000));
    check("USB over the 20 m top edge", w.kind == TxWarning::Kind::OverEdge, w.detail);
    check("  reaches the signal's top", near(w.edgeHz, 14350900));
    check("  says where and which band",
          w.title == QStringLiteral("TX BANDWIDTH OVER THE EDGE")
              && w.detail == QStringLiteral("your USB signal reaches 14.351 MHz — past the 20m edge"),
          w.detail);

    TxWarningInput lsb = usb(7000500);
    lsb.mode = QStringLiteral("lsb");
    w = warn(lsb);
    check("LSB under the 40 m bottom edge", w.kind == TxWarning::Kind::OverEdge && near(w.edgeHz, 6997600),
          w.detail);

    w = warn(usb(10000000));
    check("outside every band", w.kind == TxWarning::Kind::OutOfBand, w.detail);
    check("  names the region",
          w.detail == QStringLiteral("10.000 MHz — outside the US amateur bands"), w.detail);

    check("region NONE never warns", !warn(usb(10000000), "NONE").out());

    TxWarningInput cb = usb(27185000);
    check("CB off: CB is out of band", warn(cb).kind == TxWarning::Kind::OutOfBand);
    cb.cbBandEnabled = true;
    check("CB on: no warning on CB", !warn(cb).out());

    // US 60 m: five 2.8 kHz channels, USB only.
    // A 2.8 kHz signal (100 to 2800 Hz) on channel 1 fits.
    TxWarningInput ch1 = usb(5330500);
    ch1.txHighHz = 2800;
    check("60 m on channel 1: no warning", !warn(ch1).out(), warn(ch1).detail);
    w = warn(usb(5340000));
    check("60 m between channels", w.kind == TxWarning::Kind::OffChannel, w.detail);
    check("  says the band is channel-only",
          w.detail == QStringLiteral("5.3400 MHz — 60m is channel-only; tune to a channel"), w.detail);
    TxWarningInput wide = usb(5330500);
    wide.txHighHz = 3100;
    w = warn(wide);
    check("60 m wider than the channel", w.kind == TxWarning::Kind::TooWide, w.detail);

    // A transverter slot holding the carrier replaces the HF band check.
    TxWarningInput xv = usb(144200000);
    xv.xvtrMatched = true;
    xv.xvtrRfLoHz = 144000000;
    xv.xvtrRfHiHz = 148000000;
    xv.xvtrName = QStringLiteral("2m");
    check("inside the transverter slot: no warning", !warn(xv).out());
    xv.carrierHz = 147999000;
    w = warn(xv);
    check("past the transverter slot", w.kind == TxWarning::Kind::OverXvtrEdge, w.detail);
    check("  names the slot", w.detail.endsWith(QStringLiteral("past the 2m slot")), w.detail);
    xv.xvtrName.clear();
    check("  an unnamed slot reads Xvtr",
          warn(xv).detail.endsWith(QStringLiteral("past the Xvtr slot")));
}

static void testEdges()
{
    std::printf("edges / classEdges\n");
    BandPlan plan(nullptr);   // region US
    const QVariantList edges = plan.edges(14340000, 40000);
    bool top = edges.size() == 1
        && near(edges.first().toMap().value(QStringLiteral("freq")).toDouble(), 14350000)
        && edges.first().toMap().value(QStringLiteral("name")).toString() == QStringLiteral("20m");
    check("20 m top edge in a 40 kHz window", top);
    check("no edge mid-band", plan.edges(14200000, 40000).isEmpty());

    const QVariantList cls = plan.classEdges(14200000, 100000);
    QStringList labels;
    for (const QVariant &v : cls) labels << v.toMap().value(QStringLiteral("label")).toString();
    check("US class edges on 20 m", labels == QStringList({QStringLiteral("EXTRA"), QStringLiteral("ADV"),
                                                           QStringLiteral("GEN")}),
          labels.join(QLatin1Char(',')));
}

static void testSegmentsAndBeacons()
{
    std::printf("segments / ncdxfStation / cbChannels\n");
    BandPlan plan(nullptr);   // region US, no Prefs
    // 160 m "CW/DIG" carries the CW colour key; every segment reports one.
    const QVariantList segs = plan.segments(1900000, 400000);
    bool cwDig = false, allKinds = !segs.isEmpty();
    const QStringList keys = {QStringLiteral("CW"), QStringLiteral("DIG"), QStringLiteral("SSB"),
                              QStringLiteral("FM"), QStringLiteral("MIX"), QStringLiteral("BC")};
    for (const QVariant &v : segs) {
        const QVariantMap m = v.toMap();
        allKinds = allKinds && keys.contains(m.value(QStringLiteral("kind")).toString());
        if (m.value(QStringLiteral("label")).toString() == QStringLiteral("CW/DIG"))
            cwDig = m.value(QStringLiteral("kind")).toString() == QStringLiteral("CW");
    }
    check("every segment reports a colour key", allKinds);
    check("  160 m CW/DIG is keyed CW", cwDig);

    // The beacon frequencies name a station; anything else does not.
    const double beacons[] = {14100000, 18110000, 21150000, 24930000, 28200000};
    bool named = true;
    for (double hz : beacons) named = named && plan.ncdxfStation(hz).contains(QStringLiteral(" \u2014 "));
    check("NCDXF frequencies name a station", named);
    check("  7.074 MHz names none", plan.ncdxfStation(7074000).isEmpty());

    // CB channels need Prefs.cbBandEnabled; with no Prefs there are none.
    check("no CB channels without the setting", plan.cbChannels(27185000, 200000).isEmpty());
    check("no CB strip segment without the setting", plan.segments(27185000, 200000).isEmpty());
}

int main()
{
    testEmission();
    testWarning();
    testEdges();
    testSegmentsAndBeacons();
    std::printf(g_failures ? "%d FAILED\n" : "all passed\n", g_failures);
    return g_failures ? 1 : 0;
}

// "Calibrate this band" saves a band's Full Output only from a reading taken at
// full drive.  Full drive is the drive in use: Tune's own when Tune has one, less
// the digital-mode reduction and the watts cap, and not where the TX Drive slider
// happens to be.  Checked on the real HL2Stream, Prefs, Tune-drive wiring and PA
// Gain page, both while keyed and from the sample held after unkeying.
//
// No radio: no socket is opened and the watts are made up.  Settings are in a
// temporary folder.
//   ctest --test-dir build -R '^pa_calibrate_drive$'

#include "bands.h"
#include "bridge/settings_pages.h"
#include "engine/EngineHostWiring.h"
#include "hl2_stream.h"
#include "prefs.h"
#include "wire/RadioNet.h"

#include <QElapsedTimer>
#include <QGuiApplication>
#include <QSettings>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QVariantMap>

#include <cmath>
#include <cstdio>

using lyra::ipc::HL2Stream;
using lyra::ui::Prefs;
namespace pages = lyra::bridge::settings_pages;

static int checks = 0, failures = 0;
static const char *caseName = "";
#define CHECK(c) do { ++checks; if (!(c)) { \
    std::printf("FAIL [%s] line %d  %s\n", caseName, __LINE__, #c); ++failures; } } while (0)
#define SAME(a, b) do { ++checks; const double x = double(a), y = double(b); if (std::abs(x - y) > 1e-6) { \
    std::printf("FAIL [%s] line %d  %s = %g, want %g\n", caseName, __LINE__, #a, x, y); ++failures; } } while (0)

static void spin(int ms) {
    QElapsedTimer t; t.start();
    do { QCoreApplication::processEvents(QEventLoop::AllEvents, 10); } while (t.elapsed() < ms);
}

constexpr int kUsb = 1, kDigu = 7;            // WDSP mode numbers
constexpr double kOldFullW = 3.0;             // the band's Full Output beforehand
constexpr double kMeterW = 2.0;               // what the operator's meter says

struct Case {
    const char *name;
    int sliderPct;
    int tuneMode;         // Prefs::tuneDriveMode: 0 slider, 1 Tune, 2 Fixed
    int tunePct;
    bool tune;            // keyed with TUN, or with MOX alone
    int mode;
    int digitalPct;       // 0 = the digital-mode reduction is off
    int maxDrivePct;
    double capW;          // 0 = no watts cap
    int wireByte;         // the drive byte sent, which calibrating must not change
    bool full;            // is this a full-drive reading?
};

static const Case kCases[] = {
    {"slider 100, slider tune",       100, 0,  25, true,  kUsb,  0,  100, 0, 255, true},
    {"slider 50, slider tune",         50, 0, 100, true,  kUsb,  0,  100, 0, 137, false},
    {"slider 100, Tune 50",           100, 1,  50, true,  kUsb,  0,  100, 0, 137, false},
    {"slider 50, Tune 100",            50, 1, 100, true,  kUsb,  0,  100, 0, 255, true},
    {"slider 100, Fixed 50",          100, 2,  50, true,  kUsb,  0,  100, 0, 137, false},
    {"slider 50, Fixed 100",           50, 2, 100, true,  kUsb,  0,  100, 0, 255, true},
    {"slider 100, Tune 50, MOX only", 100, 1,  50, false, kUsb,  0,  100, 0, 255, true},
    {"DIGU at 50 %",                  100, 0,  25, true,  kDigu, 50, 100, 0, 135, false},
    {"USB, digital reduction set",    100, 0,  25, true,  kUsb,  50, 100, 0, 255, true},
    {"max drive 50 %",                100, 0,  25, true,  kUsb,  0,   50, 0, 137, false},
    {"held under a watts cap",        100, 0,  25, true,  kUsb,  0,  100, 1.0, -1, false},
};

static void run(HL2Stream &st, Prefs &pr, const pages::Services &s, const Case &c) {
    caseName = c.name;
    // Only the held sample can be used after a capped over: calibrating is
    // refused while the cap is armed.
    const bool capped = c.capW > 0;
    const int band = lyra::paPowerBandIndexForFreq(14200000);
    st.setMaxDrivePct(c.maxDrivePct);
    st.setTxDriveLevel(int(std::lround(c.sliderPct * 255.0 / 100.0)));
    st.setTxMode(c.mode);
    st.setDigitalDrivePct(c.digitalPct ? c.digitalPct : 100);
    st.setDigitalDriveEnabled(c.digitalPct != 0);
    pr.setTuneDriveMode(c.tuneMode);
    pr.setTuneDrivePct(c.tunePct);
    pr.setFixedTuneDrivePct(c.tunePct);
    st.setPwrTrimForBand(band, 1.0);
    st.setFullOutputForBand(band, kOldFullW);
    st.setMaxOutputW(c.capW);
    st.setCapArmed(capped);

    st.setPowerTelemetry(1.0, 0.0);
    if (c.tune) st.setTuneEnabled(true);
    st.requestMox(true);
    spin(900);                                // past the blanking at key-down
    CHECK(st.moxActive());
    CHECK(st.tuneEnabled() == c.tune);
    if (c.wireByte >= 0) SAME(st.txWireDriveByte(), c.wireByte);
    else CHECK(st.txWireDriveByte() < 255);

    if (!capped) {
        const int sent = st.txWireDriveByte();
        CHECK(pages::action(s, "pa.calStatus", {}).toMap().value("fullDrive").toBool() == c.full);
        const QVariantMap r = pages::action(s, "pa.calibrate", kMeterW).toMap();
        CHECK(r.value("result").toString() == "ok");
        CHECK(r.value("fullOutputSet").toBool() == c.full);
        SAME(st.fullOutputForBand(band), c.full ? kMeterW : kOldFullW);
        SAME(st.txWireDriveByte(), sent);
    }

    st.requestMox(false);
    spin(300);
    CHECK(!st.moxActive() && !st.tuneEnabled());
    st.setCapArmed(false);
    st.setMaxOutputW(0);
    st.setPwrTrimForBand(band, 1.0);
    st.setFullOutputForBand(band, kOldFullW);

    CHECK(pages::action(s, "pa.calStatus", {}).toMap().value("capturedFullDrive").toBool() == c.full);
    const QVariantMap r = pages::action(s, "pa.calibrate", kMeterW).toMap();
    CHECK(r.value("result").toString() == "ok");
    CHECK(r.value("fullOutputSet").toBool() == c.full);
    SAME(st.fullOutputForBand(band), c.full ? kMeterW : kOldFullW);
}

int main(int argc, char **argv) {
    setvbuf(stdout, nullptr, _IOLBF, 0);
    qputenv("QT_QPA_PLATFORM", "offscreen");
    QTemporaryDir tmp;
    if (!tmp.isValid()) return 2;
    QStandardPaths::setTestModeEnabled(true);
    QGuiApplication app(argc, argv);
    QCoreApplication::setOrganizationName("LyraTest-PaCalibrate");
    QCoreApplication::setApplicationName("LyraTest-PaCalibrate");
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, tmp.path());
    if (!QSettings().fileName().startsWith(tmp.path())) return 2;

    lyra::wire::prn = new lyra::wire::RadioNet();
    HL2Stream st;
    Prefs pr;
    lyra::engine::wiring::tuneDrive(&st, &pr);
    pages::Services s;
    s.prefs = &pr;
    s.stream = &st;
    st.setRx1FreqHz(14200000);
    st.setTxFreqHz(14200000);
    st.setTxEnabled(true);

    for (const Case &c : kCases) run(st, pr, s, c);

    std::printf("pa_calibrate_drive: %d checks, %d failed\n", checks, failures);
    std::fflush(stdout);
    tmp.remove();
    std::_Exit(failures ? 1 : 0);             // the engine's own quit order is EngineHost's
}

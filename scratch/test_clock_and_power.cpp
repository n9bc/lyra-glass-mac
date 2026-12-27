// Which way the PC clock is off, and the highest rated power that the power meter takes.
// No radio, no network.  Settings are in a temporary folder.
//   ctest --test-dir build -R '^clock_and_power$'

#include "metermodel.h"
#include "timesync.h"

#include <QCoreApplication>
#include <QSettings>
#include <QTemporaryDir>

#include <cmath>
#include <cstdio>

static int failures = 0;
#define CHECK(x) do { if (!(x)) { std::printf("FAIL line %d: %s\n", __LINE__, #x); ++failures; } } while (0)

int main(int argc, char **argv) {
    QTemporaryDir tmp;
    if (!tmp.isValid()) return 2;
    QCoreApplication app(argc, argv);
    QCoreApplication::setOrganizationName("LyraTest-ClockPower");
    QCoreApplication::setApplicationName("LyraTest-ClockPower");
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, tmp.path());
    if (!QSettings().fileName().startsWith(tmp.path())) return 2;

    // True time 100 as it is sent, 0.1 s each way, and 0.2 s in the server.
    const auto off = [](double pcAhead) {
        return lyra::ui::TimeSync::pcAheadSec(100 + pcAhead, 100.1, 100.3, 100.4 + pcAhead);
    };
    CHECK(std::abs(off(0)) < 1e-9);
    CHECK(std::abs(off(5) - 5) < 1e-9);
    CHECK(std::abs(off(-5) + 5) < 1e-9);

    {
        lyra::ui::MeterModel m(nullptr, nullptr);
        m.setPwrRatedMaxW(1000);
        CHECK(m.pwrRatedMaxW() == 1000);
        m.setPwrRatedMaxW(5000);
        CHECK(m.pwrRatedMaxW() == 1500);
        m.setPwrRatedMaxW(0.1);
        CHECK(m.pwrRatedMaxW() == 0.5);
        m.setPwrRatedMaxW(1000);
    }
    lyra::ui::MeterModel again(nullptr, nullptr);         // from the settings
    CHECK(again.pwrRatedMaxW() == 1000);

    std::printf("%s\n", failures ? "FAILED" : "ok");
    return failures ? 1 : 0;
}

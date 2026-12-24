// The S-meter reads the power of a signal, not its largest sample: S9 is 50 uV
// RMS.  Made-up IQ of a known level goes through the real engine and WDSP, and
// is read back with the engine's own sMeterDbm() / sMeterDbmRx2().  WDSP's peak
// and average meters are printed beside it.  No radio, no socket.
//
// Settings and FFT plans are in a temporary folder.
//   ctest --test-dir build/glass -R '^s_meter$'

#include "wdsp_engine.h"
#include "wdsp_native.h"
#include "wire/wdspcalls.h"

#include <QDir>
#include <QFile>
#include <QGuiApplication>
#include <QSettings>
#include <QStandardPaths>
#include <QTemporaryDir>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <functional>
#include <random>
#include <vector>

using lyra::dsp::WdspEngine;

static int failures = 0;

constexpr int    kRate = 96000;
constexpr double kBw   = 2700;
// In WDSP's raw units.  Where S9 (-73 dBm) lands is the calibration's business;
// this only has to be one known level.
constexpr double kS9   = -68.0;

struct Stat {
    double sum = 0, max = -400;
    int n = 0;
    void add(double v) { sum += v; max = std::max(max, v); ++n; }
    double mean() const { return sum / n; }
};

int main(int argc, char **argv) {
    setvbuf(stdout, nullptr, _IOLBF, 0);
    qputenv("QT_QPA_PLATFORM", "offscreen");
    QTemporaryDir tmp;
    if (!tmp.isValid()) return 2;
    const QString realPlans = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
                              + "/N8SDR/Lyra-Glass/fftw/wdspWisdom01";
    QStandardPaths::setTestModeEnabled(true);
    QGuiApplication app(argc, argv);
    QCoreApplication::setOrganizationName("LyraTest-SMeter");
    QCoreApplication::setApplicationName("LyraTest-SMeter");
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, tmp.path());
    if (!QSettings().fileName().startsWith(tmp.path())) return 2;

    lyra::dsp::WdspNative wdsp;
    if (!wdsp.load()) { std::printf("no WDSP library: %s\n", qPrintable(wdsp.loadError())); return 2; }
    lyra::wire::resolve_wdsp_calls();
    // A copy of the FFT plans made before, or the first run plans for minutes.
    QDir().mkpath(tmp.path() + "/fftw");
    QFile::copy(realPlans, tmp.path() + "/fftw/wdspWisdom01");
    QByteArray plans = (tmp.path() + "/fftw/").toLocal8Bit();
    wdsp.api().WDSPwisdom(plans.data());

    WdspEngine we(&wdsp);
    we.setSampleRate(kRate);
    we.setMode("USB"); we.setBandwidth(int(kBw)); we.setFilterLowHz(200);
    we.setModeRx2("USB"); we.setBandwidthRx2(int(kBw));
    if (!we.openRx1() || !we.openRx2()) { std::printf("FAIL the receivers did not open\n"); return 1; }

    std::mt19937 rng(1);
    std::normal_distribution<double> gauss;
    const double s9 = std::pow(10.0, kS9 / 20);
    // Each gives sample i as I and Q.  The radio's spectrum runs the other way round.
    using Source = std::function<void(long, double &, double &)>;
    const Source carrier = [&](long i, double &re, double &im) {
        const double p = -2 * M_PI * 1500 * double(i % kRate) / kRate;
        re = s9 * std::cos(p); im = s9 * std::sin(p);
    };
    // White, so the filter keeps kBw / kRate of its power.
    const double sigma = s9 * std::sqrt(kRate / kBw / 2);
    const Source noise = [&](long, double &re, double &im) { re = sigma * gauss(rng); im = sigma * gauss(rng); };
    // A static crash, twice a second: 0.1 ms, and 20 dB over S9 once it is through the filter.
    const int crash = kRate / 10000;
    const double strike = 10 * s9 * kRate / kBw / crash;
    const Source crashes = [&](long i, double &re, double &im) {
        carrier(i, re, im);
        if (i % (kRate / 2) < crash) re += strike;
    };

    struct Case { const char *name; const Source &make; double mean, max; };   // dB either side of S9, dB over it
    for (const Case &c : {Case{"steady carrier", carrier, 0.3, 0.3},
                          Case{"noise", noise, 0.7, 2.0},
                          Case{"carrier + crashes", crashes, 1.0, 3.0}}) {
        for (const int ch : {0, 2}) {
            Stat peak, avg, meter;
            std::vector<double> iq(2 * 1024);
            for (long i = 0; i < 6 * kRate;) {
                for (size_t k = 0; k < iq.size(); k += 2, ++i) c.make(i, iq[k], iq[k + 1]);
                ch ? we.feedIqRx2(iq.data(), int(iq.size() / 2)) : we.feedIq(iq.data(), int(iq.size() / 2));
                if (i < 2 * kRate) continue;       // the signal before is out of the filter and the average
                peak.add(wdsp.api().GetRXAMeter(ch, 0) - kS9);
                avg.add(wdsp.api().GetRXAMeter(ch, 1) - kS9);
                meter.add((ch ? we.sMeterDbmRx2() : we.sMeterDbm()) - kS9);
            }
            const bool ok = std::abs(meter.mean()) <= c.mean && meter.max <= c.max;
            std::printf("%s  RX%d %-18s dB over S9, mean / highest:  WDSP peak %+5.1f / %+5.1f   "
                        "WDSP average %+5.1f / %+5.1f   S-meter %+5.1f / %+5.1f\n",
                        ok ? "ok  " : "FAIL", ch ? 2 : 1, c.name, peak.mean(), peak.max,
                        avg.mean(), avg.max, meter.mean(), meter.max);
            if (!ok) ++failures;
        }
    }

    we.shutdown();
    std::printf(failures ? "%d FAILED\n" : "s_meter: all passed\n", failures);
    std::fflush(stdout);
    std::_Exit(failures ? 1 : 0);                // the engine's own quit order is EngineHost's
}

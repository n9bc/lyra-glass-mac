// The receive spectrum shows a steady carrier without skirts of its own, and still
// shows the clicks of a keyed one.  Made-up IQ goes through the real engine and
// WDSP, and is read back with the engine's copySpectrum().  Whatever the engine
// asks of SetAnalyzer goes on unchanged, but for the window when Hamming, the one
// before, is measured beside it.  No radio, no socket.
//
// Settings and FFT plans are in a temporary folder.
//   ctest --test-dir build/glass -R '^rx_spectrum_window$'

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
#include <chrono>
#include <cmath>
#include <cstdio>
#include <functional>
#include <random>
#include <thread>
#include <vector>

using lyra::dsp::WdspEngine;

static int failures = 0;
#define CHECK(c) do { if (!(c)) { std::printf("FAIL line %d  %s\n", __LINE__, #c); ++failures; } } while (0)

constexpr int    kRate = 192000, kPix = 4096;
constexpr double kBin  = double(kRate) / kPix;
constexpr double kDb   = -20;                         // the carrier, dBFS
constexpr int    kHamming = 4;

static lyra::dsp::fn_SetAnalyzer_t realSetAnalyzer;
static int forced = 0, asked[3] = {};                 // the window, by analyzer
static void setAnalyzer(int disp, int pixout, int ffts, int typ, int *flp, int sz, int bf, int win,
                        double pi, int ovrlp, int clp, double lo, double hi, int pix, int stitch,
                        int cal, double fmin, double fmax, int maxW) {
    if (disp >= 0 && disp < 3) asked[disp] = win;
    realSetAnalyzer(disp, pixout, ffts, typ, flp, sz, bf, forced ? forced : win, pi, ovrlp, clp,
                    lo, hi, pix, stitch, cal, fmin, fmax, maxW);
}

using Source = std::function<void(long, double &, double &)>;   // sample i as I and Q
using Frame  = std::vector<float>;

static Source tone(double hz, std::function<double(long)> envelope = {}) {
    return [=](long i, double &re, double &im) {
        const double a = std::pow(10.0, kDb / 20) * (envelope ? envelope(i) : 1.0);
        const double p = 2 * M_PI * std::fmod(hz * double(i) / kRate, 1.0);
        re = a * std::cos(p); im = a * std::sin(p);
    };
}

// `n` frames of the display, a sixtieth of a second apart, once the source fills them.
static std::vector<Frame> frames(WdspEngine &we, const Source &make, int n, bool rx2 = false) {
    std::vector<Frame> out;
    std::vector<double> iq(2 * kRate / 60);
    long i = 0;
    for (int f = -6; f < n; ++f) {
        for (size_t k = 0; k < iq.size(); k += 2, ++i) make(i, iq[k], iq[k + 1]);
        const int len = int(iq.size() / 2);
        rx2 ? we.feedIqRx2(iq.data(), len) : we.feedIq(iq.data(), len);
        std::this_thread::sleep_for(std::chrono::milliseconds(4));   // WDSP's own FFT threads
        Frame d(kPix);
        const int got = rx2 ? we.copySpectrumRx2(d.data(), kPix) : we.copySpectrum(d.data(), kPix);
        if (f >= 0 && got == kPix) out.push_back(d);
    }
    return out;
}

static int peakOf(const Frame &f) { return int(std::max_element(f.begin(), f.end()) - f.begin()); }

// The highest that anything is from `fromHz` to `toHz` either side, under the carrier.
static double skirt(const std::vector<Frame> &fs, double fromHz, double toHz) {
    Frame top(kPix, -400);
    for (const Frame &f : fs) for (int k = 0; k < kPix; ++k) top[k] = std::max(top[k], f[k]);
    const int at = peakOf(top);
    double worst = -400;
    for (int k = 0; k < kPix; ++k) {
        const double off = std::abs(k - at) * kBin;
        if (off >= fromHz && off <= toHz) worst = std::max(worst, double(top[k] - top[at]));
    }
    return worst;
}

struct Result { double on, median, p20, steady1k, click500; };

static Result measure(WdspEngine &we, const char *name) {
    Result r{};
    const auto level = [&](double bin) {
        const Frame f = frames(we, tone(bin * kBin), 2).back();
        return double(f[peakOf(f)]) - kDb;
    };
    // WDSP spreads one bin fewer over the points: a point is on its bin at the low edge
    // of the display, and between two of them in the middle, where the dial is.
    const int low = peakOf(frames(we, tone(-1984 * kBin), 2).back()) < kPix / 2 ? -1984 : 1984;
    const int mid = 15;                               // 703 Hz, beside the user's 686
    r.on = level(low);

    // The peak's width: one display point, while the tone moves away from it.
    const int at = peakOf(frames(we, tone(low * kBin), 2).back());
    const auto width = [&](double under) {
        double before = 0, x = 0;
        for (int i = 1; i <= 64; ++i) {
            const double d = frames(we, tone((low + i / 16.0) * kBin), 2).back()[at] - kDb - r.on;
            if (d <= -under) { x = (i - (-under - d) / (before - d)) / 16.0; break; }
            before = d;
        }
        return 2 * x * kBin;
    };
    const double w6 = width(6), w40 = width(40);
    std::printf("%s\n  carrier level on a bin %+.2f dB, halfway between bins %+.2f dB;"
                " near the dial %+.2f and %+.2f dB\n  peak width %.0f Hz at -6 dB, %.0f Hz at -40 dB\n",
                name, r.on, level(low + 0.5), level(mid), level(mid + 0.5), w6, w40);

    std::mt19937 rng(1);
    std::normal_distribution<double> gauss(0, 1e-4);
    std::vector<float> all;
    for (const Frame &f : frames(we, [&](long, double &re, double &im) { re = gauss(rng); im = gauss(rng); }, 150))
        all.insert(all.end(), f.begin(), f.end());
    const auto rank = [&](double p) {
        const auto it = all.begin() + std::ptrdiff_t(p * double(all.size()));
        std::nth_element(all.begin(), it, all.end());
        return double(*it);
    };
    r.median = rank(0.5); r.p20 = rank(0.2);

    // Between bins, where a window's skirts are the highest.
    const auto worst = frames(we, tone((mid - 0.4) * kBin), 40);
    r.steady1k = skirt(worst, 1000, kRate / 4.0);
    // Dits at 21 wpm as the radio shapes them: straight ramps of 4.133 ms.
    const int dit = int(1.2 / 21 * kRate);
    const double ramp = 0.004133 * kRate;
    const auto keyed = frames(we, tone((mid - 0.4) * kBin, [=](long i) {
        const long t = i % (2 * dit);
        return t < dit ? std::min(1.0, t / ramp) : std::max(0.0, 1.0 - (t - dit) / ramp);
    }), 120);
    r.click500 = skirt(keyed, 400, 600);

    std::printf("  noise: median %.2f, 20th percentile %.2f dBFS\n", r.median, r.p20);
    for (const auto &[what, fs] : {std::pair{"steady", &worst}, std::pair{"keyed ", &keyed}})
        std::printf("  %s skirts at 0.5 / 1 / 1.5 / 3 / 7 kHz: %.0f / %.0f / %.0f / %.0f / %.0f dB\n", what,
                    skirt(*fs, 400, 600), skirt(*fs, 900, 1100), skirt(*fs, 1400, 1600),
                    skirt(*fs, 2900, 3100), skirt(*fs, 6900, 7100));
    return r;
}

int main(int argc, char **argv) {
    setvbuf(stdout, nullptr, _IOLBF, 0);
    qputenv("QT_QPA_PLATFORM", "offscreen");
    QTemporaryDir tmp;
    if (!tmp.isValid()) return 2;
    const QString realPlans = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
                              + "/N8SDR/Lyra-Glass/fftw/wdspWisdom01";
    QStandardPaths::setTestModeEnabled(true);
    QGuiApplication app(argc, argv);
    QCoreApplication::setOrganizationName("LyraTest-RxWindow");
    QCoreApplication::setApplicationName("LyraTest-RxWindow");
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
    auto &api = const_cast<lyra::dsp::WdspApi &>(wdsp.api());
    realSetAnalyzer = std::exchange(api.SetAnalyzer, &setAnalyzer);

    WdspEngine we(&wdsp);
    we.setSampleRate(kRate);
    forced = kHamming;
    if (!we.openRx1()) { std::printf("FAIL the receiver did not open\n"); return 1; }
    const Result old = measure(we, "Hamming, as before");
    we.closeRx1();
    forced = 0;
    if (!we.openRx1()) { std::printf("FAIL the receiver did not open again\n"); return 1; }
    const Result now = measure(we, qPrintable(QString("as shipped, window %1").arg(asked[0])));

    CHECK(now.steady1k < -75);                        // a clean carrier looks clean
    CHECK(now.click500 > -50);                        // and real clicks are not hidden
    CHECK(std::abs(now.on) < 0.1);
    CHECK(std::abs(now.median - old.median) < 1.0);
    CHECK(std::abs(now.p20 - old.p20) < 1.0);

    // The second receiver as the first; the transmit display keeps the window it had.
    we.setRx2SpectrumOnOneAdc(true);
    CHECK(we.openRx2());
    const double rx2 = skirt(frames(we, tone(14.6 * kBin), 20, true), 1000, kRate / 4.0);
    std::printf("RX2, window %d: steady skirts from 1 kHz out %.0f dB\n", asked[2], rx2);
    CHECK(rx2 < -75);
    api.TXASetSipMode = nullptr;                      // no transmit channel here to tap
    we.setTxOwnsAnalyzer(true);
    std::printf("transmit, window %d\n", asked[0]);
    CHECK(asked[0] == kHamming);

    we.shutdown();
    std::printf(failures ? "%d FAILED\n" : "rx_spectrum_window: all passed\n", failures);
    std::fflush(stdout);
    std::_Exit(failures ? 1 : 0);                // the engine's own quit order is EngineHost's
}

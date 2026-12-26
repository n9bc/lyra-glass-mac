// Hover to listen (src/wdsp_engine_hover.cpp): the signal under the pointer plays while
// the receiver drops, and mute and transmit win.  Made-up IQ goes through the real
// engine and WDSP at the radio's own pace, on a thread of its own as in the app, and
// what the speakers would get is read back.  No radio, no socket.
//
// Settings and FFT plans are in a temporary folder.
//   ctest --test-dir build/glass -R '^hover_listen$'

#include "engine/EngineHostWiring.h"
#include "hl2_stream.h"
#include "wdsp_engine.h"
#include "wdsp_native.h"
#include "wire/RadioNet.h"
#include "wire/wdspcalls.h"

#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QGuiApplication>
#include <QSettings>
#include <QStandardPaths>
#include <QTemporaryDir>

#include <sys/resource.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <functional>
#include <mutex>
#include <thread>
#include <utility>
#include <vector>

using lyra::dsp::WdspEngine;
using lyra::ipc::HL2Stream;

static int failures = 0;
#define CHECK(c) do { if (!(c)) { std::printf("FAIL line %d  %s\n", __LINE__, #c); ++failures; } } while (0)
#define NEAR(a, b, tol) do { const double x_ = (a), y_ = (b); if (!(std::abs(x_ - y_) <= (tol))) { \
    std::printf("FAIL line %d  %s is %.4g, want %.4g\n", __LINE__, #a, x_, y_); ++failures; } } while (0)

// What keys the radio, set behind the stream's back so that no signal tells of it: the
// radio's own jack, MOX, and CW text's PTT and key.
struct KeyJack {}; struct Mox {}; struct TextPtt {}; struct TextKey {};
template <class Tag, auto P> struct Key { friend std::atomic<bool> &keyOf(HL2Stream &s, Tag) { return s.*P; } };
std::atomic<bool> &keyOf(HL2Stream &, KeyJack);
std::atomic<bool> &keyOf(HL2Stream &, Mox);
std::atomic<bool> &keyOf(HL2Stream &, TextPtt);
std::atomic<bool> &keyOf(HL2Stream &, TextKey);
template struct Key<KeyJack, &HL2Stream::ep6JackKeys_>;
template struct Key<Mox, &HL2Stream::mox_>;
template struct Key<TextPtt, &HL2Stream::cwxPttDown_>;
template struct Key<TextKey, &HL2Stream::cwxKeyDown_>;

// The audio thread's own buffers.  Look only while nothing plays.
struct Pcm {}; struct Duck {};
template <class Tag, auto P> struct Buf { friend std::vector<double> &bufOf(WdspEngine &e, Tag) { return e.*P; } };
std::vector<double> &bufOf(WdspEngine &, Pcm);
std::vector<double> &bufOf(WdspEngine &, Duck);
template struct Buf<Pcm, &WdspEngine::hoverPcm_>;
template struct Buf<Duck, &WdspEngine::hoverDuck_>;

// The two ends of the preview, to be run by hand while the radio is silent, what is
// between them, and the rates.
struct FeedEnd {}; struct MixEnd {}; struct Between {}; struct Rates {};
template <class Tag, auto P> struct Part { friend auto partOf(Tag) { return P; } };
auto partOf(FeedEnd); auto partOf(MixEnd); auto partOf(Between); auto partOf(Rates);
template struct Part<FeedEnd, &WdspEngine::feedHover_>;
template struct Part<MixEnd, &WdspEngine::mixHover_>;
template struct Part<Between, &WdspEngine::hoverRing_>;
template struct Part<Rates, &WdspEngine::cfg_>;

// What happens while WDSP works on a block of the preview's.
static lyra::dsp::fn_fexchange0_t realExchange = nullptr;
static std::function<void()> meanwhile;
static void exchange(int ch, double *in, double *out, int *err) {
    realExchange(ch, in, out, err);
    if (ch == 3 && meanwhile) std::exchange(meanwhile, nullptr)();
}

static void spin(int ms) {
    QElapsedTimer t; t.start();
    while (t.elapsed() < ms) { QCoreApplication::processEvents(); std::this_thread::sleep_for(std::chrono::milliseconds(1)); }
}

// What the speakers get, both sides, and what the recorder and the TCI programs do.
static std::mutex heardMtx;
static std::vector<float> left, right, recorder, tci;
static void clearHeard() { std::lock_guard lk(heardMtx); left.clear(); right.clear(); recorder.clear(); tci.clear(); }
static std::vector<float> took(const std::vector<float> &from = left) { std::lock_guard lk(heardMtx); return from; }

static double level(const std::vector<float> &x, double hz, size_t from, size_t n) {
    if (x.size() < from + n) return -1;
    double re = 0, im = 0, sum = 0;
    for (size_t i = 0; i < n; ++i) {
        const double w = 0.5 - 0.5 * std::cos(2 * M_PI * double(i) / double(n));
        re += w * x[from + i] * std::cos(2 * M_PI * hz * double(i) / 48000);
        im += w * x[from + i] * std::sin(2 * M_PI * hz * double(i) / 48000);
        sum += w;
    }
    return 2 * std::hypot(re, im) / sum;
}
// How loud `hz` is over the next 0.3 s, full scale 1.
static double now(double hz, const std::vector<float> &from = left) {
    clearHeard(); spin(420);
    const auto x = took(from);
    return level(x, hz, x.size() < 14400 ? 0 : x.size() - 14400, 14400);
}
// A steady tone follows from its last two samples.  The most any sample is off by:
// a gap, a repeat or a step in level shows at once.
static double worstBreak(const std::vector<float> &x, double hz) {
    const double c = 2 * std::cos(2 * M_PI * hz / 48000);
    double worst = 0;
    for (size_t i = 2; i < x.size(); ++i) worst = std::max(worst, std::abs(x[i] - c * x[i - 1] + x[i - 2]));
    return worst;
}

// The radio: tones by their distance from the receiver's centre.  The HL2's spectrum is reversed.
struct Tone { double hz, amp; };
static std::mutex airMtx;
static std::vector<Tone> air, air2;                  // the first and the second receiver
static std::atomic<int>  airRate{192000};
static std::atomic<bool> airOn{true}, airQuit{false};

static void radio(WdspEngine *we) {
    using clock = std::chrono::steady_clock;
    auto next = clock::now();
    std::vector<double> iq;
    double t = 0;
    while (!airQuit) {
        const int rate = airRate, n = rate / 500;    // 2 ms
        const auto make = [&](const std::vector<Tone> &tones) {
            iq.assign(size_t(2 * n), 0.0);
            for (const Tone &s : tones)
                for (int i = 0; i < n; ++i) {
                    const double p = -2 * M_PI * std::fmod(s.hz * (t + double(i) / rate), 1.0);
                    iq[size_t(2 * i)] += s.amp * std::cos(p); iq[size_t(2 * i + 1)] += s.amp * std::sin(p);
                }
        };
        std::vector<Tone> one, two;
        { std::lock_guard lk(airMtx); one = air; two = air2; }
        if (airOn) {
            make(one); we->feedIq(iq.data(), n);
            make(two); we->feedIqRx2(iq.data(), n);
        }
        t += double(n) / rate;
        next += std::chrono::milliseconds(2);
        std::this_thread::sleep_until(next);
    }
}
static void setAir(std::vector<Tone> one, std::vector<Tone> two = {}) {
    std::lock_guard lk(airMtx); air = std::move(one); air2 = std::move(two);
}

static double cpuSec() {
    rusage u{}; getrusage(RUSAGE_SELF, &u);
    return double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + (u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6;
}
static double cpuPct() {
    const double c = cpuSec(); QElapsedTimer t; t.start();
    std::this_thread::sleep_for(std::chrono::seconds(3));
    return 100 * (cpuSec() - c) / (double(t.nsecsElapsed()) / 1e9);
}

constexpr double kMain = 700, kThere = 1100, kElse = 1500;       // the pitch of each, in USB
constexpr double kAt = 30000, kOther = -20000;                   // where the other two are

int main(int argc, char **argv) {
    setvbuf(stdout, nullptr, _IOLBF, 0);
    qputenv("QT_QPA_PLATFORM", "offscreen");
    QTemporaryDir tmp;
    if (!tmp.isValid()) return 2;
    const QString realPlans = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
                              + "/N8SDR/Lyra-Glass/fftw/wdspWisdom01";
    QStandardPaths::setTestModeEnabled(true);
    QGuiApplication app(argc, argv);
    QCoreApplication::setOrganizationName("LyraTest-HoverListen");
    QCoreApplication::setApplicationName("LyraTest-HoverListen");
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, tmp.path());
    if (!QSettings().fileName().startsWith(tmp.path())) return 2;

    lyra::wire::prn = new lyra::wire::RadioNet();
    HL2Stream st;
    lyra::dsp::WdspNative wdsp;
    if (!wdsp.load()) { std::printf("no WDSP library: %s\n", qPrintable(wdsp.loadError())); return 2; }
    lyra::wire::resolve_wdsp_calls();
    // A copy of the FFT plans made before, or the first run plans for minutes.
    QDir().mkpath(tmp.path() + "/fftw");
    QFile::copy(realPlans, tmp.path() + "/fftw/wdspWisdom01");
    QByteArray plans = (tmp.path() + "/fftw/").toLocal8Bit();
    wdsp.api().WDSPwisdom(plans.data());

    WdspEngine we(&wdsp);
    lyra::engine::wiring::streamToEngine(&st, &we);
    we.setSampleRate(192000);
    we.setMode("USB"); we.setBandwidth(2700); we.setFilterLowHz(200);
    we.setVolume(0.9);
    we.setRxResumeDelayMs(0);
    we.setRadioAudioSink([](const qint16 *lr, int n) {
        std::lock_guard lk(heardMtx);
        for (int i = 0; i < n; ++i) { left.push_back(lr[2 * i] / 32767.0f); right.push_back(lr[2 * i + 1] / 32767.0f); }
    });
    we.setRxRecordTap([](const double *lr, int n) {
        std::lock_guard lk(heardMtx);
        for (int i = 0; i < n; ++i) recorder.push_back(float(lr[2 * i]));
    });
    QObject::connect(&we, &WdspEngine::tciAudioBlock, &we, [](const QByteArray &b, int) {
        std::lock_guard lk(heardMtx);
        const auto *f = reinterpret_cast<const float *>(b.constData());
        tci.insert(tci.end(), f, f + b.size() / qsizetype(sizeof(float)));
    }, Qt::DirectConnection);
    we.setTciAudioStreaming(true);
    CHECK(we.openRx1());
    setAir({{kMain, 0.01}, {kAt + kThere, 0.01}, {kOther + kElse, 0.01}});
    std::thread feeder(radio, &we);
    spin(1500);

    int changes = 0;
    QObject::connect(&we, &WdspEngine::hoverListeningChanged, &we, [&] { ++changes; });

    unsigned run = 0;
    const auto start = [&](bool sub, double hz) { return we.startHoverListen(sub, hz, ++run); };

    // Off: nothing starts.
    const double was = now(kMain);
    std::printf("main %.4f\n", was);
    CHECK(was > 0.005);
    const double recorded = now(kMain, recorder), sent = now(kMain, tci), vox = we.voxRxAudioRmsLin();
    CHECK(recorded > 0.01); CHECK(sent > 0.01); CHECK(vox > 0.01);
    CHECK(!start(false, kAt)); CHECK(!we.hoverListening());

    // The switch opens the receiver behind the main one's back: no break in its sound.
    clearHeard();
    QElapsedTimer took_; took_.start();
    we.setHoverListenEnabled(true);
    const double openMs = double(took_.nsecsElapsed()) / 1e6;
    spin(600);
    double worst = worstBreak(took(), kMain);
    std::printf("open %.0f ms, worst break %.5f\n", openMs, worst);
    CHECK(took().size() > 24000); CHECK(worst < 0.0005);
    NEAR(now(kMain) / was, 1, 0.001);
    // It brought the audio thread's buffers, for the longest block of any rate (96 kHz).
    const double *const pcmAt = bufOf(we, Pcm{}).data(), *const duckAt = bufOf(we, Duck{}).data();
    CHECK(bufOf(we, Pcm{}).capacity() >= 512); CHECK(bufOf(we, Duck{}).capacity() >= 512);

    const double idle = cpuPct();

    // The signal under the pointer, and the main one low under it.
    clearHeard();
    CHECK(start(false, kAt)); CHECK(we.hoverListening()); CHECK(!we.hoverHeard());
    spin(600); CHECK(we.hoverHeard() == run); CHECK(changes == 2);
    {
        // How long until it is heard, and that the main one waits for it.
        const auto x = took();
        size_t at = 0;
        while (at + 480 < x.size() && level(x, kThere, at, 480) < was / 2) at += 48;
        std::printf("heard after %.0f ms\n", double(at) / 48);
        CHECK(at > 0 && at < 48 * 450);
        if (at > 2400) NEAR(level(x, kMain, at - 2400, 1920) / was, 1, 0.05);
    }
    NEAR(now(kThere) / was, 1, 0.15);
    NEAR(now(kMain) / was, 0.1, 0.01);
    NEAR(now(kElse) / was, 0, 0.002);
    std::printf("CPU %.1f %% before, %.1f %% while listening\n", idle, cpuPct());

    // The recorder and TCI keep the receiver, at its own level and alone.
    NEAR(now(kMain, recorder) / recorded, 1, 0.01); NEAR(now(kThere, recorder) / recorded, 0, 0.002);
    NEAR(now(kMain, tci) / sent, 1, 0.01); NEAR(now(kThere, tci) / sent, 0, 0.002);

    // On to another signal: it follows, with nothing left of the first.
    we.moveHoverListen(kOther); spin(400);
    NEAR(now(kElse) / was, 1, 0.15); NEAR(now(kThere) / was, 0, 0.002); NEAR(now(kMain) / was, 0.1, 0.01);
    CHECK(changes == 2);

    // The end: the operator's own level again, exactly.
    we.stopHoverListen(); CHECK(!we.hoverListening()); CHECK(!we.hoverHeard());
    spin(50); CHECK(changes == 3); clearHeard(); spin(500);
    CHECK(worstBreak(took(), kMain) < 0.0005);
    NEAR(now(kMain) / was, 1, 0.001); NEAR(now(kElse) / was, 0, 0.002);

    // The next one starts with nothing of the last, and a late move starts nothing.
    we.moveHoverListen(kAt); CHECK(!we.hoverListening());
    clearHeard();
    CHECK(start(false, kAt)); spin(900);
    {
        const auto x = took();
        double old = 0;
        for (size_t at = 0; at + 960 < x.size(); at += 480) old = std::max(old, level(x, kElse, at, 960));
        std::printf("of the last one: %.4f\n", old / was);
        CHECK(old / was < 0.05);
    }

    // Another pane begins: what sounded was not its own, and the first one's late stop leaves it be.
    const unsigned first = run;
    CHECK(we.hoverHeard() == first);
    CHECK(start(false, kOther)); CHECK(we.hoverHeard() == 0);
    we.endHoverListen(first); CHECK(we.hoverListening());
    spin(500); CHECK(we.hoverHeard() == run); CHECK(run != first);
    we.endHoverListen(first); CHECK(we.hoverHeard() == run);
    NEAR(now(kElse) / was, 1, 0.15);
    we.endHoverListen(run); CHECK(!we.hoverListening()); CHECK(we.hoverHeard() == 0);
    spin(100); NEAR(now(kMain) / was, 1, 0.01);

    // Anti-VOX counts it: with nothing on the receiver's own frequency, it is all there is to hear.
    we.stopHoverListen();
    setAir({{kAt + kThere, 0.01}}); spin(900);
    const double quiet = we.voxRxAudioRmsLin();
    CHECK(quiet < vox / 20);
    CHECK(start(false, kAt)); spin(900);
    NEAR(we.voxRxAudioRmsLin() / vox, 1, 0.15);
    we.stopHoverListen(); spin(500);
    CHECK(we.voxRxAudioRmsLin() < vox / 20);
    setAir({{kMain, 0.01}, {kAt + kThere, 0.01}, {kOther + kElse, 0.01}}); spin(700);
    NEAR(now(kMain) / was, 1, 0.01);

    // Transmit wins, whatever the automatic mute is set to.
    for (const bool automatic : {true, false}) {
        we.setAutoMuteOnTx(automatic);
        we.stopHoverListen(); CHECK(start(false, kAt)); spin(500);
        CHECK(now(kThere) > was / 2);
        we.setTxMuted(true); CHECK(!we.hoverListening()); spin(30);
        NEAR(now(kThere) / was, 0, 0.001);
        CHECK(!start(false, kAt));
        if (automatic) NEAR(now(kMain), 0, 0.0001);
        we.setTxMuted(false); spin(300);
        CHECK(!we.hoverListening()); NEAR(now(kThere) / was, 0, 0.002);
        spin(500);
    }
    we.setAutoMuteOnTx(true);
    NEAR(now(kMain) / was, 1, 0.01);

    // So does everything the stream says of a key, before the wire keys and on CW too.
    const auto again = [&] { if (!we.hoverListening()) CHECK(start(false, kAt)); };
    again(); emit st.moxIntentPulse(); CHECK(!we.hoverListening());
    again(); emit st.txDisplayActiveChanged(true); CHECK(!we.hoverListening());
    again(); emit st.txDisplayActiveChanged(false); CHECK(we.hoverListening());
    // A key no one has told of, as a paddle at the radio's own jack: the speakers' own thread sees it.
    for (std::atomic<bool> *key : {&keyOf(st, KeyJack{}), &keyOf(st, Mox{}), &keyOf(st, TextPtt{}), &keyOf(st, TextKey{})}) {
        again(); spin(400); CHECK(now(kThere) > was / 2);
        *key = true; spin(40);
        CHECK(!we.hoverListening()); NEAR(now(kThere) / was, 0, 0.002);
        CHECK(!start(false, kAt));
        *key = false;
    }

    // Mute wins.
    again(); spin(300);
    we.setMuted(true); CHECK(!we.hoverListening()); spin(50);
    NEAR(now(kThere), 0, 0.0001); NEAR(now(kMain), 0, 0.0001);
    CHECK(!start(false, kAt));
    we.setMuted(false); spin(50);
    NEAR(now(kMain) / was, 1, 0.01);

    // The volume moved meanwhile is the volume afterwards.
    again(); we.setVolume(0.8); spin(300); we.stopHoverListen(); spin(50);
    const double lower = now(kMain);
    CHECK(lower < was * 0.8); we.setVolume(0.9); NEAR(now(kMain) / was, 1, 0.01);

    // A new mode ends it.  CW: on the carrier, the operator's own pitch, as after a click.
    again(); we.setMode("CWU"); CHECK(!we.hoverListening());
    we.setCwPitchHz(650); we.setBandwidth(250);
    for (const char *mode : {"CWU", "CWL"}) {
        we.setMode(mode);
        const double mk = we.markerOffsetHz();
        NEAR(std::abs(mk), 650, 0);
        setAir({{mk, 0.0001}, {kAt, 0.01}});
        CHECK(start(false, kAt - mk)); spin(500);
        const double here = now(650);
        CHECK(here > was / 2);
        we.stopHoverListen();
        we.setRxShiftHz(kAt - mk); spin(700);        // the main receiver there, under CTUN
        NEAR(here / now(650), 1, 0.2);
        // From there, back to where it was: the pointer counts from the dial.
        setAir({{mk, 0.01}, {kAt, 0.0001}});
        CHECK(start(false, mk - kAt)); spin(500);
        CHECK(now(650) > was / 2);
        we.stopHoverListen(); we.setRxShiftHz(0);
    }
    we.setMode("USB"); we.setBandwidth(2700);
    setAir({{kMain, 0.01}, {kAt + kThere, 0.01}}, {{900, 0.01}, {10000 + kElse, 0.01}});
    // Past the edge of what the radio sends, or with the filter's far side past it, where the
    // other end of the band would play.
    const auto starts = [&](bool sub, double hz) { const bool on = start(sub, hz); we.stopHoverListen(); return on; };
    CHECK(!starts(false, 97000)); CHECK(!starts(false, -97000));
    CHECK(starts(false, 93200)); CHECK(!starts(false, 93400));      // 200 to 2700 Hz above
    CHECK(starts(false, -95900)); CHECK(!starts(false, -96100));
    CHECK(start(false, 90000)); we.moveHoverListen(93200); CHECK(we.hoverListening());
    we.moveHoverListen(93400); CHECK(!we.hoverListening());
    we.setMode("LSB");
    CHECK(starts(false, 93400)); CHECK(starts(false, -93200)); CHECK(!starts(false, -93400));
    we.setMode("USB");
    CHECK(!start(true, 10000));        // no second receiver yet

    // The second receiver's own spectrum, in its own mode, with both receivers low.
    we.setModeRx2("USB"); we.setBandwidthRx2(2700); we.setVolumeRx2(0.9);
    we.setSubEnabled(true); spin(1200);
    const double l = now(kMain), r = now(900, right);
    CHECK(l > was / 2); CHECK(r > was / 2);
    CHECK(start(true, 10000)); spin(500);
    NEAR(now(kElse) / r, 1, 0.2); NEAR(now(kElse, right) / r, 1, 0.2);
    NEAR(now(kMain) / l, 0.1, 0.01); NEAR(now(900, right) / r, 0.1, 0.01);
    we.setMutedRx2(true); CHECK(!we.hoverListening()); CHECK(!start(true, 10000)); we.setMutedRx2(false);
    we.setBandwidthRx2(2400); CHECK(starts(true, 93400)); CHECK(!starts(true, 93700)); CHECK(!starts(false, 93400));
    CHECK(start(true, 10000));
    we.setSubEnabled(false); CHECK(!we.hoverListening());
    spin(600); NEAR(now(kMain) / was, 1, 0.01);

    // The band replay, a new IQ rate, and the switch: each ends it, the receiver is back at its
    // own level, and it works again after.
    again(); we.setBandReplay(true); CHECK(!we.hoverListening()); CHECK(!start(false, kAt)); we.setBandReplay(false);
    spin(700); NEAR(now(kMain) / was, 1, 0.01);
    for (const int rate : {384000, 96000, 192000}) {
        again(); spin(500);
        const bool flowing = rate == 96000;          // once with the radio still sending
        if (!flowing) { airOn = false; spin(20); airRate = rate; }
        we.setSampleRate(rate);
        airRate = rate; airOn = true;
        CHECK(!we.hoverListening()); spin(1200);
        NEAR(now(kMain) / was, 1, 0.01);
        CHECK(start(false, kAt)); spin(500);
        CHECK(now(kThere) > was / 2);
    }
    clearHeard(); took_.restart();
    we.setHoverListenEnabled(false); const double closeMs = double(took_.nsecsElapsed()) / 1e6;
    CHECK(!we.hoverListening()); CHECK(!start(false, kAt));
    spin(60); clearHeard(); spin(500);
    std::printf("close %.0f ms\n", closeMs);
    CHECK(worstBreak(took(), kMain) < 0.0005);
    NEAR(now(kMain) / was, 1, 0.01);
    CHECK(bufOf(we, Pcm{}).data() == pcmAt); CHECK(bufOf(we, Duck{}).data() == duckAt);

    // By hand, with the radio silent: the blocks one by one.
    airOn = false; spin(200);
    {
        auto &cfg = we.*partOf(Rates{});
        const auto &between = we.*partOf(Between{});
        const auto feed = [&] {
            static std::vector<double> iq(size_t(2 * cfg.inSize), 0.001);
            (we.*partOf(FeedEnd{}))(iq.data(), false);
        };
        const auto mix = [&] { (we.*partOf(MixEnd{}))(256); };
        // How much is dropped as left from the last time: two and a half of WDSP's blocks, as
        // long as they last, whatever rate it works at.
        for (const int dspRate : {48000, 96000}) {
            cfg.dspRate = dspRate;
            we.setHoverListenEnabled(true);
            CHECK(start(false, kAt)); mix();
            int blocks = 0;                          // of 256 at 48 kHz
            while (between.available() == 0 && blocks < 100) { feed(); ++blocks; }
            std::printf("at %d Hz: %d blocks dropped\n", dspRate, blocks - 1);
            CHECK(blocks - 1 == 10240 / 256 * 48000 / dspRate);
            if (dspRate == 48000) {
                // The next one begins, and the speakers' side with it, inside a block of this one.
                auto &exchangeNow = const_cast<lyra::dsp::WdspApi &>(wdsp.api()).fexchange0;
                realExchange = std::exchange(exchangeNow, exchange);
                meanwhile = [&] { CHECK(start(false, kOther)); mix(); CHECK(between.available() == 0); };
                feed();
                CHECK(!meanwhile); CHECK(between.available() == 0);
                exchangeNow = realExchange;
            }
            we.setHoverListenEnabled(false);
        }
        cfg.dspRate = 48000;
    }
    airOn = true; spin(700);
    NEAR(now(kMain) / was, 1, 0.01);

    // On and off with the receiver running, then quit while listening.
    for (int i = 0; i < 6; ++i) { we.setHoverListenEnabled(true); again(); spin(40); we.setHoverListenEnabled(false); }
    we.setHoverListenEnabled(true); again(); spin(200);
    airQuit = true; feeder.join();               // as in the app, where the radio stops first
    we.shutdown();
    CHECK(!we.hoverListening()); CHECK(!start(false, kAt));

    std::printf(failures ? "%d FAILED\n" : "hover_listen: all passed\n", failures);
    std::fflush(stdout);
    std::_Exit(failures ? 1 : 0);                // the engine's own quit order is EngineHost's
}

// Band rewind on the real engine, offline: HL2Stream, WdspEngine and Prefs
// with a made-up radio (no socket is ever opened).  Checks that a replay
// refuses every key, writes no word of the radio's, keeps and saves nothing,
// gives everything back on each way out, and that a tone is heard at the
// frequency it was on: live, rewound, and from a saved file.
//
// Settings, FFT plans and recordings are in a temporary folder.
//   ctest --test-dir build/glass -R '^band_replay$'

#include "engine/EngineHostWiring.h"
#include "engine/TxRules.h"
#include "hl2_stream.h"
#include "prefs.h"
#include "recorder/BandReplay.h"
#include "recorder/IqTap.h"
#include "wdsp_engine.h"
#include "wdsp_native.h"
#include "wire/RadioNet.h"
#include "wire/wdspcalls.h"

#include <QGuiApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QSettings>
#include <QStandardPaths>
#include <QTemporaryDir>

#include <cmath>
#include <cstdio>
#include <mutex>
#include <vector>

using lyra::dsp::WdspEngine;
using lyra::ipc::HL2Stream;
using lyra::recorder::BandReplay;
using lyra::recorder::IqTap;
using lyra::ui::Prefs;

static int failures = 0;
#define CHECK(c) do { if (!(c)) { std::printf("FAIL line %d  %s\n", __LINE__, #c); ++failures; } } while (0)
#define SAME(a, b) do { const auto x = (a); const auto y = (b); if (!(x == y)) { \
    std::printf("FAIL line %d  %s = %lld, want %lld\n", __LINE__, #a, (long long)x, (long long)y); ++failures; } } while (0)

// The stream only says it runs once a radio answers; here nothing may be sent.
template <auto M> struct Open { friend std::atomic<bool> &runningOf(HL2Stream &s) { return s.*M; } };
std::atomic<bool> &runningOf(HL2Stream &);
template struct Open<&HL2Stream::running_>;
// The keyer's own last writes, past every gate.
template <auto K, auto P> struct Keys { friend void keyDown(HL2Stream &s) { (s.*K)(true); (s.*P)(true); } };
void keyDown(HL2Stream &);
template struct Keys<&HL2Stream::setCwxKey, &HL2Stream::setCwxPtt>;

static void spin(int ms) {
    QElapsedTimer t; t.start();
    do { QCoreApplication::processEvents(QEventLoop::AllEvents, 10); } while (t.elapsed() < ms);
}

// Every word of the radio's that a dial, band or key moves.
static std::vector<int> words() {
    std::vector<int> w;
    auto *p = lyra::wire::prn;
    for (auto &r : p->rx) w.push_back(r.frequency);
    for (auto &t : p->tx) { w.push_back(t.frequency); w.push_back(t.cwx); w.push_back(t.cwx_ptt); }
    w.push_back(p->oc_output); w.push_back(p->oc_output_extras);
    return w;
}
static QMap<QString, QVariant> settings() {
    QSettings s; s.sync();
    QMap<QString, QVariant> m;
    for (const QString &k : s.allKeys()) m.insert(k, s.value(k));
    return m;
}

struct Rig {
    HL2Stream *st; WdspEngine *we; Prefs *pr; BandReplay *br;
    double tone = 0, phase = 0;

    // The HL2's spectrum runs the other way round.  As the router sink does it.
    void radio(double seconds, bool toEngine) {
        const int rate = pr->sampleRate(), n = 126;
        const double w = -2 * M_PI * (tone - double(st->rx1HardwareHz())) / rate;
        std::vector<double> iq(size_t(2 * n));
        for (int64_t left = int64_t(seconds * rate); left > 0; left -= n) {
            for (int i = 0; i < n; ++i, phase += w) {
                iq[size_t(2 * i)] = 0.01 * std::cos(phase); iq[size_t(2 * i + 1)] = 0.01 * std::sin(phase);
            }
            phase = std::fmod(phase, 2 * M_PI);
            BandReplay::feedRadio(n, iq.data());
            if (toEngine && !IqTap::instance().radioHeld()) we->feedIq(iq.data(), n);
        }
    }
};

static std::mutex heardMtx;
static std::vector<float> heard;
static bool tciSilent = true;
static double pitch(bool clear = true) {     // the strongest tone of the last half second
    std::lock_guard lk(heardMtx);
    const size_t n = 24000;
    if (heard.size() < n) return -1;
    const float *x = heard.data() + heard.size() - n;
    double best = 0, at = 0;
    for (double f = 100; f <= 5000; f += 4) {
        double re = 0, im = 0;
        for (size_t i = 0; i < n; ++i) { re += x[i] * std::cos(2 * M_PI * f * double(i) / 48000); im += x[i] * std::sin(2 * M_PI * f * double(i) / 48000); }
        if (re * re + im * im > best) { best = re * re + im * im; at = f; }
    }
    if (clear) heard.clear();
    return best > 1e-6 ? at : -1;
}
#define PITCH(want) do { const double g = pitch(); if (std::abs(g - (want)) > 6) { \
    std::printf("FAIL line %d  heard %.0f Hz, want %.0f\n", __LINE__, g, double(want)); ++failures; } } while (0)

int main(int argc, char **argv) {
    setvbuf(stdout, nullptr, _IOLBF, 0);
    qputenv("QT_QPA_PLATFORM", "offscreen");
    QTemporaryDir tmp;
    if (!tmp.isValid()) return 2;
    const QString realPlans = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
                              + "/N8SDR/Lyra-Glass/fftw/wdspWisdom01";
    QStandardPaths::setTestModeEnabled(true);
    QGuiApplication app(argc, argv);
    QCoreApplication::setOrganizationName("LyraTest-BandReplay");
    QCoreApplication::setApplicationName("LyraTest-BandReplay");
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, tmp.path());
    if (!QSettings().fileName().startsWith(tmp.path())) return 2;
    const QString dir = tmp.path() + "/IQ";
    QDir().mkpath(tmp.path() + "/fftw");

    // In the app's order: the stream before the DSP calls are resolved.
    lyra::wire::prn = new lyra::wire::RadioNet();
    HL2Stream st;
    lyra::dsp::WdspNative wdsp;
    if (!wdsp.load()) { std::printf("no WDSP library: %s\n", qPrintable(wdsp.loadError())); return 2; }
    lyra::wire::resolve_wdsp_calls();
    // A copy of the FFT plans made before, or the first run plans for minutes.
    QFile::copy(realPlans, tmp.path() + "/fftw/wdspWisdom01");
    QByteArray plans = (tmp.path() + "/fftw/").toLocal8Bit();
    wdsp.api().WDSPwisdom(plans.data());

    WdspEngine we(&wdsp);
    Prefs pr;
    lyra::engine::wiring::streamToEngine(&st, &we);
    QObject::connect(&pr, &Prefs::modeChanged, &we, [&] { we.setMode(pr.mode()); we.setBandwidth(pr.rxBandwidth()); });
    pr.setSampleRate(96000); st.setSampleRate(96000); we.setSampleRate(96000);
    pr.setMode("USB"); pr.setRxBandwidth(2700); pr.setFilterLow(200);
    we.setMode("USB"); we.setBandwidth(2700); we.setFilterLowHz(200);
    st.setRx1FreqHz(14200000);
    st.setTxEnabled(true);
    st.setDiversityCapable(true);                // or its switch does nothing anyway
    CHECK(we.openRx1());
    we.setConsoleAudioStreaming(true);
    we.setTciAudioStreaming(true);
    const auto hear = [](const QByteArray &b, int) {
        std::lock_guard lk(heardMtx);
        const auto *f = reinterpret_cast<const float *>(b.constData());
        heard.insert(heard.end(), f, f + b.size() / 4);
    };
    QObject::connect(&we, &WdspEngine::consoleReplayBlock, &we, hear, Qt::DirectConnection);
    QObject::connect(&we, &WdspEngine::tciAudioBlock, &we, [&](const QByteArray &b, int r) {
        if (!we.bandReplay()) { hear(b, r); return; }
        for (char c : b) if (c) tciSilent = false;
    }, Qt::DirectConnection);

    BandReplay br(&st, &we, &pr, dir);
    QStringList said, savedAs;
    QObject::connect(&br, &BandReplay::message, &br, [&](const QString &m) { said << m; });
    QObject::connect(&br, &BandReplay::saved, &br, [&](const QString &p) { savedAs << p; });
    Rig rig{&st, &we, &pr, &br};
    rig.tone = 14201500;

    CHECK(!br.rewind(15));                       // not on, no radio
    br.setEnabled(true);
    runningOf(st).store(true); emit st.runningChanged();
    spin(400);
    CHECK(br.available());
    CHECK(!br.rewind(15)); CHECK(!br.active()); // nothing yet

    // Live, for the sense of the spectrum: 1500 Hz above the dial.
    rig.radio(2, true); PITCH(1500);

    int dialMoves = 0, modeMoves = 0;
    QObject::connect(&st, &HL2Stream::rx1FreqChanged, &st, [&] { ++dialMoves; });
    QObject::connect(&st, &HL2Stream::ctuneChanged, &st, [&] { ++dialMoves; });
    QObject::connect(&pr, &Prefs::modeChanged, &st, [&] { ++modeMoves; });

    for (const bool ctun : {false, true}) {
        std::printf("-- CTUN %s\n", ctun ? "on" : "off");
        st.setRx1FreqHz(ctun ? 14190000 : 14200000);
        st.setCtuneEnabled(ctun);
        st.setRx1FreqHz(14200000);               // CTUN: 10 kHz off the centre
        SAME(st.rx1HardwareHz(), ctun ? 14190000 : 14200000);
        rig.radio(8, false);
        const auto w0 = words(); const auto s0 = settings();
        const quint32 dial = st.rx1FreqHz(), centre = st.ctuneCenterHz();
        const double lo = we.passbandLowHz(), hi = we.passbandHighHz();
        dialMoves = modeMoves = 0;

        CHECK(br.rewind(6)); CHECK(br.active() && !br.fromFile());
        CHECK(st.bandReplayOn());
        SAME(br.dialHz(), qint64(dial));
        CHECK(std::abs(br.timeline().back - 6) < 0.3);
        CHECK(br.tune(14200500)); spin(1300); PITCH(1000);
        CHECK(br.tune(14200000)); spin(900); PITCH(1500);
        CHECK(!br.tune(14300000)); SAME(br.dialHz(), 14200000);
        br.setMode("LSB"); CHECK(br.tune(14202500)); spin(900); PITCH(1000);
        br.setBandwidth(1800); br.setFilterLow(0);
        // What TCI tells about the receiver is still the live one.
        SAME(we.livePassbandLowHz(), lo); SAME(we.livePassbandHighHz(), hi);
        CHECK(we.passbandLowHz() != lo);

        // Whoever else moves the receiver is refused.
        st.setRx1FreqHz(7100000); st.setVfoBHz(7100000); st.setRx2FreqHz(7100000); st.setTxFreqHz(7100000);
        st.setCtuneEnabled(!ctun); st.setCtuneCenterHz(7100000); st.setRitEnabled(true); st.setRitOffsetHz(500);
        st.setXitEnabled(true); st.setSplitEnabled(true); st.setSubEnabled(true); st.setFocusedRx(2);
        st.setDiversityArmed(true); CHECK(!st.diversityArmed());
        CHECK(st.txBlocksBandJump(7100000));
        pr.setMode("CWU");

        // No key gets through, from anywhere.
        said.clear();
        using Src = lyra::engine::txrules::Source;
        for (int i = 0; i <= int(Src::WaterfallId); ++i) {
            st.requestMox(true, HL2Stream::PttSource::Manual, Src(i)); spin(60);
            CHECK(!st.moxActive() && !st.txDisplayActive());
        }
        CHECK(said.contains("Transmit is off while the band replays. Click Live first."));
        st.requestMoxFromHwPtt(true); st.setTuneEnabled(true); st.setTwoToneEnabled(true); st.setNoiseEnabled(true);
        st.setTxMode(4); st.cwTypeAhead("E"); keyDown(st);
        spin(150);
        CHECK(!st.moxActive() && !st.txDisplayActive() && !st.tuneEnabled() && !st.twoToneEnabled() && !st.noiseEnabled());
        SAME(int(lyra::wire::prn->cw.cw_enable), 0);
        CHECK(words() == w0);
        CHECK(settings() == s0);
        SAME(st.rx1FreqHz(), dial); SAME(st.ctuneCenterHz(), centre);
        SAME(dialMoves + modeMoves, 0);

        br.goLive();
        CHECK(!br.active() && !st.bandReplayOn() && !IqTap::instance().radioHeld());
        SAME(st.rx1FreqHz(), dial); SAME(st.ctuneCenterHz(), centre); SAME(st.ctuneEnabled(), ctun);
        CHECK(!st.ritEnabled() && !st.splitEnabled() && !st.subEnabled());
        CHECK(pr.mode() == "USB" && we.mode() == "USB");
        SAME(we.bandwidth(), 2700); SAME(we.filterLowHz(), 200); SAME(we.sampleRate(), 96000);
        CHECK(words() == w0); CHECK(settings() == s0); SAME(dialMoves + modeMoves, 0);
        spin(400);                               // the last of the replay is out of the mixer
        rig.radio(2, true); PITCH(rig.tone - dial);
        CHECK(tciSilent);

        // Save it, move the radio elsewhere, play the file.
        savedAs.clear();
        CHECK(br.save(5)); for (int i = 0; i < 100 && savedAs.isEmpty(); ++i) spin(50);
        CHECK(savedAs.size() == 1 && savedAs.value(0).startsWith(dir));
        st.setRx1FreqHz(7030000); pr.setMode("CWU");
        if (ctun) st.setCtuneCenterHz(7030000);
        const auto w1 = words(); const auto s1 = settings();
        CHECK(br.openFile(savedAs.value(0))); CHECK(br.fromFile());
        SAME(br.dialHz(), qint64(dial)); CHECK(br.mode() == "USB");
        SAME(br.centreHz(), ctun ? 14190000 : 14200000);
        br.tune(14200700); spin(1400); PITCH(800);
        CHECK(words() == w1);
        // To the end of the file, which is live by itself.
        br.seek(br.timeline().length - 0.3); spin(1200);
        CHECK(!br.active()); CHECK(pr.mode() == "CWU" && we.mode() == "CWU");
        SAME(st.rx1FreqHz(), 7030000);
        CHECK(words() == w1); CHECK(settings() == s1);
        pr.setMode("USB"); st.setCtuneEnabled(false);
    }

    // A file at another rate; then the radio's rate changes in a replay.
    pr.setSampleRate(192000); st.setSampleRate(192000); we.setSampleRate(192000);
    spin(400); CHECK(br.historySec() < 0.1);
    st.setRx1FreqHz(14200000);
    CHECK(br.openFile(savedAs.value(0))); SAME(we.sampleRate(), 96000);
    SAME(we.liveSampleRate(), 192000);
    we.setSampleRate(384000); SAME(we.sampleRate(), 96000);
    br.tune(14200500); spin(1300); PITCH(1000);
    br.goLive(); SAME(we.sampleRate(), 192000);
    rig.radio(2, true); PITCH(1500);
    CHECK(br.rewind(1));
    pr.setSampleRate(96000); CHECK(!br.active()); SAME(we.sampleRate(), 192000);
    st.setSampleRate(96000); we.setSampleRate(96000); SAME(we.sampleRate(), 96000);

    // A damaged sidecar: a dial the recording doesn't hold opens at its centre.
    {
        QFile js(savedAs.value(0) + ".json");
        CHECK(js.open(QIODevice::ReadOnly)); const QByteArray good = js.readAll(); js.close();
        const auto put = [&](const QByteArray &b) { CHECK(js.open(QIODevice::WriteOnly)); js.write(b); js.close(); };
        put(QByteArray(good).replace("14200000", "7000000"));
        spin(400);
        CHECK(br.openFile(savedAs.value(0)));
        SAME(br.centreHz(), 14190000); SAME(br.dialHz(), 14190000);
        br.goLive();
        put(good);
    }

    // Skipping past now is live; so is a radio that is gone, and quitting.
    spin(400); rig.radio(4, false);
    CHECK(br.rewind(3)); br.skip(-1); CHECK(br.active()); CHECK(br.timeline().back > 3); br.skip(60); CHECK(!br.active());
    // Keying first: no rewind.
    CHECK(br.rewind(3)); runningOf(st).store(false); emit st.runningChanged();
    CHECK(!br.active() && !st.bandReplayOn()); CHECK(!br.available());
    runningOf(st).store(true); emit st.runningChanged(); spin(400); rig.radio(4, false);
    savedAs.clear(); CHECK(br.rewind(3)); CHECK(br.save(3)); br.shutdown();
    CHECK(!br.active() && !st.bandReplayOn()); SAME(QDir(dir).entryList({"*.wav"}, QDir::Files).size(), 3);
    SAME(QDir(dir).entryList(QDir::Files).size(), 6);

    runningOf(st).store(false);
    we.shutdown();
    std::printf(failures ? "%d FAILED\n" : "band_replay: all passed\n", failures);
    std::fflush(stdout);
    std::_Exit(failures ? 1 : 0);                // the engine's own quit order is EngineHost's
}

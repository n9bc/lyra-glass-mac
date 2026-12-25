// Tune's own drive (its slider, or the fixed value) is held by the same limits
// as the TX Drive slider: the max drive limit and the high-SWR fold.  On the real HL2Stream, Prefs and Tune-drive wiring;
// what is checked is the drive byte sent.
//
// No radio: no socket is opened and the watts are made up.  Settings are in a
// temporary folder.
//   ctest --test-dir build -R '^tune_drive_limits'

#include "bandmemory.h"
#include "bands.h"
#include "engine/EngineHostWiring.h"
#include "hl2_stream.h"
#include "prefs.h"
#include "wire/CMaster.h"
#include "wire/RadioNet.h"
#include "wire/TxGain.h"

#include <QElapsedTimer>
#include <QGuiApplication>
#include <QSettings>
#include <QStandardPaths>
#include <QTemporaryDir>

#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <thread>
#include <vector>

using lyra::ipc::HL2Stream;
using lyra::ui::Prefs;

static int checks = 0, failures = 0;
static const char *caseName = "";
#define CHECK(c) do { ++checks; if (!(c)) { \
    std::printf("FAIL [%s] line %d  %s\n", caseName, __LINE__, #c); ++failures; } } while (0)
#define SAME(a, b) do { ++checks; const int x = int(a), y = int(b); if (x != y) { \
    std::printf("FAIL [%s] line %d  %s = %d, want %d\n", caseName, __LINE__, #a, x, y); ++failures; } } while (0)

static void spin(int ms) {
    QElapsedTimer t; t.start();
    do { QCoreApplication::processEvents(QEventLoop::AllEvents, 10); } while (t.elapsed() < ms);
}

// The byte sent at a neutral PA gain: full from 93.75 % up.
constexpr int kByte100 = 255, kByte50 = 137, kByte25 = 68;

static int raw(int pct) { return int(std::lround(pct * 255.0 / 100.0)); }

static void keyTune(HL2Stream &st) {
    st.setTuneEnabled(true);
    st.requestMox(true);
    spin(150);
    CHECK(st.moxActive() && st.tuneEnabled());
}
static void unkey(HL2Stream &st) {
    st.requestMox(false);
    spin(250);
    CHECK(!st.moxActive() && !st.tuneEnabled());
}

// The max drive limit.
static void limit(HL2Stream &st, Prefs &pr) {
    st.setPowerTelemetry(1.0, 0.0);
    for (const int mode : {1, 2}) {
        caseName = mode == 1 ? "limit, Tune slider" : "limit, Fixed drive";
        const auto set = [&](int pct) { if (mode == 1) pr.setTuneDrivePct(pct); else pr.setFixedTuneDrivePct(pct); };
        const auto stored = [&] { return mode == 1 ? pr.tuneDrivePct() : pr.fixedTuneDrivePct(); };
        pr.setTuneDriveMode(mode);
        set(100);
        st.setMaxDrivePct(100);
        st.setTxDriveLevel(raw(20));          // under every limit here
        st.setMaxDrivePct(50);

        keyTune(st);
        SAME(st.txWireDriveByte(), kByte50);
        SAME(st.driveInUseRaw(), 128);
        SAME(stored(), 100);
        set(25); SAME(st.txWireDriveByte(), kByte25);     // under the limit: as set
        set(90); SAME(st.txWireDriveByte(), kByte50);     // past it: held
        SAME(stored(), 90);
        unkey(st);

        // The limit comes down with the carrier up.
        st.setMaxDrivePct(100);
        set(100);
        keyTune(st);
        SAME(st.txWireDriveByte(), kByte100);
        st.setMaxDrivePct(25); SAME(st.txWireDriveByte(), kByte25);
        SAME(st.txDriveLevel(), raw(20)); SAME(stored(), 100);
        unkey(st);
        st.setMaxDrivePct(100);
    }
}

// High SWR with the protection set to Fold: each step halves the drive in use.
constexpr double kFwdW = 1.2, kBadRevW = 0.9;    // about 14:1
constexpr int kByteFold1 = 135, kByteFold2 = 67; // raw 255 -> 127 -> 63

struct FoldWatch {
    HL2Stream &st;
    int acts = 0, sentAfter = -1;                // what was sent once it acted
    QMetaObject::Connection c;
    ~FoldWatch() { QObject::disconnect(c); }
    explicit FoldWatch(HL2Stream &s) : st(s) {
        c = QObject::connect(&st, &HL2Stream::swrProtectCut, &st, [this] {
            ++acts;
            sentAfter = st.txWireDriveByte();
            st.setPowerTelemetry(kFwdW, 0.0);    // one step at a time
        });
    }
    // The SWR goes bad until the protection acts; what was sent just before.
    int badSwr() {
        const int before = acts;
        int sent = st.txWireDriveByte();
        st.setPowerTelemetry(kFwdW, kBadRevW);
        for (int i = 0; i < 100 && acts == before; ++i) { sent = st.txWireDriveByte(); spin(10); }
        SAME(acts, before + 1);
        return sent;
    }
};

static int storedSlider() {                      // what the next key-down gets
    QSettings s;
    for (const QString &k : s.allKeys()) if (k.endsWith("tx/driveLevel")) return s.value(k).toInt();
    return -1;
}

static void foldSetup(HL2Stream &st, Prefs &pr, int mode, int sliderPct, int tunePct) {
    pr.setTuneDriveMode(mode);
    pr.setTuneDrivePct(tunePct);
    pr.setFixedTuneDrivePct(tunePct);
    st.setTxDriveLevel(raw(sliderPct));
    st.setSwrProtectEnabled(true);
    st.setSwrProtectDuringTune(true);
    st.setSwrProtectAction(1);
    st.setFoldMinDrivePct(10);
    st.setPowerTelemetry(kFwdW, 0.0);
}

static void fold(HL2Stream &st, Prefs &pr) {
    FoldWatch w(st);
    struct { const char *name; int mode, slider; } own[] = {
        {"fold, Tune slider, TX Drive 100", 1, 100}, {"fold, Fixed drive, TX Drive 20", 2, 20}};
    for (const auto &c : own) {
        caseName = c.name;
        const auto set = [&](int pct) { if (c.mode == 1) pr.setTuneDrivePct(pct); else pr.setFixedTuneDrivePct(pct); };
        foldSetup(st, pr, c.mode, c.slider, 100);
        keyTune(st);
        SAME(w.badSwr(), kByte100);
        SAME(w.sentAfter, kByteFold1);
        SAME(st.driveInUseRaw(), 127);           // no full-power reading now
        CHECK(st.txDriveLevel() <= raw(c.slider));

        set(90);  CHECK(st.txWireDriveByte() <= kByteFold1);
        set(25);  CHECK(st.txWireDriveByte() <= kByte25);    // down still works
        set(100); SAME(st.txWireDriveByte(), kByteFold1);    // back up: held
        w.badSwr();
        SAME(w.sentAfter, kByteFold2);

        // Tune off with MOX still on.
        st.setTuneEnabled(false);
        CHECK(st.moxActive() && st.txWireDriveByte() <= kByteFold2);
        SAME(storedSlider(), raw(c.slider));
        st.requestMox(false); spin(250);

        // The next key-down has it all back.
        keyTune(st);
        SAME(st.txWireDriveByte(), kByte100);
        SAME(st.txDriveLevel(), raw(c.slider));
        unkey(st);
    }

    caseName = "fold, Tune follows TX Drive";
    foldSetup(st, pr, 0, 100, 25);
    keyTune(st);
    SAME(w.badSwr(), kByte100); SAME(w.sentAfter, kByteFold1);
    unkey(st);
    keyTune(st); SAME(st.txWireDriveByte(), kByte100); unkey(st);

    caseName = "fold, at the floor";             // still bad there: cut
    foldSetup(st, pr, 1, 20, 100);
    st.setFoldMinDrivePct(60);                   // raw 153
    keyTune(st);
    w.badSwr(); CHECK(st.moxActive()); SAME(st.driveInUseRaw(), 153);
    w.badSwr(); spin(250); CHECK(!st.moxActive());

    caseName = "fold, off during Tune";
    foldSetup(st, pr, 1, 20, 100);
    st.setSwrProtectDuringTune(false);
    keyTune(st);
    st.setPowerTelemetry(kFwdW, kBadRevW);
    const int acts = w.acts;
    spin(700);
    SAME(w.acts, acts); SAME(st.txWireDriveByte(), kByte100);
    st.setPowerTelemetry(kFwdW, 0.0);
    unkey(st);
}

// The drive in use at first and after each fold, until TX is cut.
static std::vector<int> foldsToCut(HL2Stream &st) {
    std::vector<int> drive{st.driveInUseRaw()}, byte{st.txWireDriveByte()};
    const auto c = QObject::connect(&st, &HL2Stream::swrProtectCut, &st, [&] {
        drive.push_back(st.driveInUseRaw());
        byte.push_back(st.txWireDriveByte());
    });
    st.setPowerTelemetry(kFwdW, kBadRevW);
    for (int i = 0; i < 400 && st.moxActive(); ++i) spin(10);
    QObject::disconnect(c);
    CHECK(!st.moxActive());
    st.setPowerTelemetry(kFwdW, 0.0);
    spin(250);
    drive.pop_back(); byte.pop_back();           // the last act is the cut
    for (size_t i = 1; i < byte.size(); ++i) CHECK(byte[i] < byte[i - 1]);   // less on the air each time
    return drive;
}
static void sameFolds(const std::vector<int> &got, const std::vector<int> &want) {
    for (size_t i = 0; i < got.size(); ++i) std::printf("%s%d", i ? " -> " : "info: drive ", got[i]);
    std::printf(" -> cut [%s]\n", caseName);
    CHECK(got == want);
}

static void keyMox(HL2Stream &st) {
    st.requestMox(true);
    spin(150);
    CHECK(st.moxActive() && !st.tuneEnabled());
}

static void armCap(HL2Stream &st, double fullW, double capW) {
    keyMox(st);                                  // ends the last case's fold before the cap is on
    st.requestMox(false); spin(250);
    const int band = lyra::paPowerBandIndexForFreq(14200000);
    st.setFullOutputForBand(band, fullW);
    st.clearCapLearnForBand(band);
    st.setMaxOutputW(capW);
    st.setCapArmed(true);
}
static void disarmCap(HL2Stream &st) { st.setCapArmed(false); st.setMaxOutputW(0); }

// A fold starts from the drive on the air, whatever holds that under the slider.
static void foldInUse(HL2Stream &st, Prefs &pr) {
    caseName = "fold from MOX, no cap";
    foldSetup(st, pr, 0, 100, 25);
    keyMox(st);
    sameFolds(foldsToCut(st), {255, 127, 63, 31, 25});

    caseName = "fold from MOX, cap armed";       // 1 W of 5 W: 114 of 255
    armCap(st, 5.0, 1.0);
    keyMox(st);
    sameFolds(foldsToCut(st), {114, 57, 28, 25});
    keyMox(st); SAME(st.driveInUseRaw(), 114);
    st.requestMox(false); spin(250);

    caseName = "watts cap fold";                 // over it at the predicted drive
    foldSetup(st, pr, 0, 100, 25);
    keyMox(st);
    {
        FoldWatch w(st);
        SAME(st.driveInUseRaw(), 114);
        st.setPowerTelemetry(1.4, 0.0);
        for (int i = 0; i < 100 && !w.acts; ++i) spin(10);
        SAME(w.acts, 1);
        SAME(st.driveInUseRaw(), 57);
        CHECK(st.swrProtectReason().startsWith("PWR"));
    }
    st.requestMox(false); spin(250);
    disarmCap(st);

    caseName = "fold from MOX, max drive 50";
    st.setMaxDrivePct(50);
    keyMox(st);
    sameFolds(foldsToCut(st), {128, 64, 32, 25});
    caseName = "fold in own Tune, max drive 50";
    foldSetup(st, pr, 1, 20, 100);
    keyTune(st);
    sameFolds(foldsToCut(st), {128, 64, 32, 25});
    st.setMaxDrivePct(100);

    caseName = "fold in own Tune, cap armed";
    foldSetup(st, pr, 1, 100, 100);
    armCap(st, 5.0, 5.0 * 0.04);                 // 20 %: 51, and the watts are over it: no learning
    keyTune(st);
    { const int before = st.driveInUseRaw(); const auto d = foldsToCut(st);
      CHECK(before > 25 && before <= 51); SAME(d.at(1), std::max(25, d.at(0) / 2)); SAME(d.size(), 2); }
    disarmCap(st);

    caseName = "fold in own Tune, already at the floor";
    foldSetup(st, pr, 1, 100, 10);
    keyTune(st);
    sameFolds(foldsToCut(st), {26, 25});
    pr.setTuneDrivePct(9);
    keyTune(st);
    sameFolds(foldsToCut(st), {23});

    caseName = "fold with the digital cut";
    foldSetup(st, pr, 0, 100, 25);
    st.setTxMode(7);
    st.setDigitalDrivePct(50);
    st.setDigitalDriveEnabled(true);
    keyMox(st);
    sameFolds(foldsToCut(st), {127, 63, 31, 25});
    st.setDigitalDriveEnabled(false);
    st.setTxMode(1);
}

// A spike shorter than the dwell neither folds nor cuts.
static void foldSpike(HL2Stream &st, Prefs &pr) {
    for (const bool capped : {false, true}) {
        caseName = capped ? "spike, cap armed" : "spike, no cap";
        foldSetup(st, pr, 0, 100, 25);
        if (capped) armCap(st, 5.0, 1.0);
        keyMox(st);
        spin(300);
        FoldWatch w(st);
        const int byte = st.txWireDriveByte();
        for (int i = 0; i < 5; ++i) {
            st.setPowerTelemetry(kFwdW, kBadRevW); spin(100);
            st.setPowerTelemetry(kFwdW, 0.0);      spin(120);
            if (!capped) continue;
            st.setPowerTelemetry(1.4, 0.0);        spin(100);
            st.setPowerTelemetry(kFwdW, 0.0);      spin(120);
        }
        SAME(w.acts, 0); SAME(st.txWireDriveByte(), byte); CHECK(st.moxActive());
        st.requestMox(false); spin(250);
        if (capped) disarmCap(st);
    }
}

// The slider moved while folded: it is what the next key-down gets, but it can't
// put the power up on this one.
static void foldSlider(HL2Stream &st, Prefs &pr) {
    for (const bool capped : {false, true}) {
        caseName = capped ? "slider while folded, cap armed" : "slider while folded";
        foldSetup(st, pr, 0, 100, 25);
        if (capped) armCap(st, 5.0, 1.0);
        keyMox(st);
        const int full = st.driveInUseRaw();
        FoldWatch w(st);
        w.badSwr();
        const int folded = st.txWireDriveByte();
        SAME(st.driveInUseRaw(), full / 2);
        st.setTxDriveLevel(raw(90));  SAME(st.txWireDriveByte(), folded);
        SAME(st.txDriveLevel(), raw(90)); SAME(storedSlider(), raw(90));
        st.setTxDriveLevel(raw(10));  SAME(st.driveInUseRaw(), raw(10));   // down still works
        st.setTxDriveLevel(raw(100)); SAME(st.txWireDriveByte(), folded);
        st.requestMox(false); spin(250);
        keyMox(st);
        SAME(st.driveInUseRaw(), full);
        st.requestMox(false); spin(250);
        if (capped) disarmCap(st);
    }

    // Tune learns the band's ceiling from the watts, but not from a folded carrier.
    const int band = lyra::paPowerBandIndexForFreq(14200000);
    for (const double fwd : {1.2, 3.95, 4.2}) {  // under the 4 W cap, at it, over it
        caseName = "learning while folded";
        foldSetup(st, pr, 0, 100, 25);
        armCap(st, 5.0, 4.0);
        keyTune(st);
        FoldWatch w(st);
        w.badSwr();
        const int folded = st.txWireDriveByte();
        const auto ceil = [] {
            QSettings s;
            for (const QString &k : s.allKeys())
                if (k.endsWith("capCeilRaw") && s.value(k).toInt() > 0) return s.value(k).toInt();
            return -1;
        };
        st.setTxDriveLevel(raw(100));
        const int before = ceil();
        CHECK(before > 0 && !st.capTunedForBand(band));
        st.setPowerTelemetry(fwd, 0.0);
        spin(1500);
        SAME(ceil(), before);
        CHECK(!st.capTunedForBand(band));
        SAME(st.txWireDriveByte(), folded);
        unkey(st);
        disarmCap(st);
    }
}

// A fold is for the carrier that is up: no setting is saved from it, and every
// one is as it was on the next key-down.  BandMemory is on the stream as in Lyra.
static void foldSaved(HL2Stream &st, Prefs &pr) {
    const auto keyOf = [](const char *band, const char *what) {
        return QStringLiteral("band_mem/%1/%2").arg(QLatin1String(band), QLatin1String(what)); };
    const auto saved = [&](const char *band, const char *what = "txDrive") {
        return QSettings().value(keyOf(band, what), -1).toInt(); };
    const auto off = [&] { st.requestMox(false); spin(250); };
    caseName = "band memory";
    keyMox(st); off();                           // no fold left over
    lyra::ui::BandMemory bm(&pr, &st);
    SAME(st.txDriveLevel(), 0);                  // a band it doesn't know yet
    st.setTxDriveLevel(raw(40)); SAME(saved("20m"), raw(40));

    for (const bool ownTune : {false, true}) {
        caseName = ownTune ? "fold in own Tune, saved" : "fold, saved";
        foldSetup(st, pr, ownTune, 100, 80);
        SAME(saved("20m"), 255); SAME(saved("20m", "tuneDrive"), 80);
        if (ownTune) keyTune(st); else keyMox(st);
        FoldWatch w(st);
        w.badSwr(); w.badSwr();
        CHECK(st.txDriveLevel() < 64);           // the readout shows the fold
        // What quitting or crashing now leaves for the next start.
        SAME(storedSlider(), 255); SAME(saved("20m"), 255);
        SAME(saved("20m", "tuneDrive"), 80); SAME(pr.tuneDrivePct(), 80);
        off();
        SAME(storedSlider(), 255); SAME(saved("20m"), 255);
        keyMox(st);
        SAME(st.txDriveLevel(), 255); SAME(st.driveInUseRaw(), 255);
        SAME(storedSlider(), 255); SAME(saved("20m"), 255);
        off();
    }

    caseName = "fold, saved, cap armed";         // the cap holds what is sent, not the setting
    foldSetup(st, pr, 0, 100, 25);
    armCap(st, 5.0, 1.0);
    keyMox(st);
    { FoldWatch w(st); w.badSwr(); }
    off();
    keyMox(st);
    SAME(st.txDriveLevel(), 255); SAME(st.driveInUseRaw(), 114);
    SAME(storedSlider(), 255); SAME(saved("20m"), 255);
    off();
    disarmCap(st);

    caseName = "band change after a fold";
    QSettings().setValue(keyOf("40m", "txDrive"), 127);   // just what the fold shows
    keyMox(st);
    { FoldWatch w(st); w.badSwr(); }
    off();
    SAME(st.txDriveLevel(), 127);
    st.setRx1FreqHz(7200000);
    SAME(st.txDriveLevel(), 127); SAME(storedSlider(), 127);
    SAME(saved("20m"), 255); SAME(saved("40m"), 127);
    keyMox(st);
    SAME(st.driveInUseRaw(), 127);               // 40 m's own, not 20 m's
    { FoldWatch w(st); w.badSwr(); }
    off();
    st.setRx1FreqHz(21200000);                   // a new band starts at nothing
    SAME(st.txDriveLevel(), 0); SAME(storedSlider(), 0);
    keyMox(st); SAME(st.txWireDriveByte(), 0); off();
    st.setRx1FreqHz(14200000);
    SAME(st.txDriveLevel(), 255); SAME(saved("40m"), 127);

    caseName = "split, band change while folded";   // VFO A may move; its band's drive comes with it
    QSettings().setValue(keyOf("40m", "txDrive"), 255);
    st.setVfoBHz(14250000);
    st.setSplitEnabled(true);
    keyMox(st);
    {
        FoldWatch w(st);
        w.badSwr();
        const int folded = st.txWireDriveByte();
        st.setRx1FreqHz(7200000);
        CHECK(st.moxActive() && st.rx1FreqHz() == 7200000);
        SAME(st.txWireDriveByte(), folded); SAME(st.driveInUseRaw(), 127);
        st.setRx1FreqHz(14200000);
        SAME(st.txWireDriveByte(), folded);
        SAME(saved("20m"), 255); SAME(saved("40m"), 255); SAME(storedSlider(), 255);
    }
    off();
    st.setSplitEnabled(false);

    caseName = "slider set to the folded drive"; // the operator's now, so it is kept
    keyMox(st);
    { FoldWatch w(st); w.badSwr(); }
    st.setTxDriveLevel(127);
    SAME(storedSlider(), 127); SAME(saved("20m"), 127);
    off();
    keyMox(st); SAME(st.driveInUseRaw(), 127); off();
}

// The most that went toward the radio while this looked: the drive byte all the
// time, and that with the fine gain at every signal.
struct MostSent {
    HL2Stream &st;
    std::atomic<int> byte{0};
    std::atomic<bool> stop{false};
    double gain = 0.0;
    std::vector<QMetaObject::Connection> c;
    std::thread t;
    void look() {
        const int b = st.txWireDriveByte();
        for (int was = byte; b > was && !byte.compare_exchange_weak(was, b); ) {}
    }
    void lookAll() { look(); gain = std::max(gain, lyra::wire::pcm->xmtr[0].pgain->Igain); }
    explicit MostSent(HL2Stream &s) : st(s) {
        const auto on = [this](auto signal) { c.push_back(QObject::connect(&st, signal, &st, [this] { lookAll(); })); };
        on(&HL2Stream::tuneEnabledChanged);
        on(&HL2Stream::tuneDriveOverrideChanged);
        on(&HL2Stream::txDriveLevelChanged);
        on(&HL2Stream::swrProtectTrippedChanged);
        on(&HL2Stream::swrProtectReasonChanged);
        on(&HL2Stream::txAnalyzerOffsetChanged);
        on(&HL2Stream::capStatusChanged);
        on(&HL2Stream::capLimitingChanged);
        lookAll();
        t = std::thread([this] { while (!stop) look(); });
    }
    ~MostSent() {
        stop = true; t.join();
        for (const auto &one : c) QObject::disconnect(one);
    }
};

// Tune pressed, and let go, under a MOX that has folded: the fold stays, whatever
// Tune's drive is.  Only the next key-down ends it.
static void foldTuneUnderMox(HL2Stream &st, Prefs &pr) {
    lyra::wire::pcm->xmtr[0].pgain = lyra::wire::create_txgain(1, 0, 64, nullptr, nullptr, 0.0, 0.0, 0, 0);
    keyMox(st); st.requestMox(false); spin(250);   // no fold left over
    struct { const char *name; int mode, tunePct; bool watts; } cases[] = {
        {"Tune under folded MOX, follows TX Drive", 0, 25, false},
        {"Tune under folded MOX, Tune slider", 1, 100, false},
        {"Tune under folded MOX, Fixed drive", 2, 100, false},
        {"Tune under folded MOX, less than the fold", 1, 12, false},
        {"Tune under MOX folded by the watts cap", 1, 100, true}};
    for (const auto &c : cases) {
        caseName = c.name;
        foldSetup(st, pr, c.mode, 100, c.tunePct);
        if (c.watts) armCap(st, 5.0, 1.0);
        keyMox(st);
        const int full = st.txWireDriveByte();
        FoldWatch w(st);
        if (c.watts) {
            st.setPowerTelemetry(1.4, 0.0);
            for (int i = 0; i < 100 && !w.acts; ++i) spin(10);
            SAME(w.acts, 1);
        } else {
            w.badSwr();
        }
        const int folded = st.txWireDriveByte();
        const QString why = st.swrProtectReason();
        CHECK(folded < full && !why.isEmpty());
        {
            MostSent most(st);
            const double foldedGain = most.gain;
            CHECK(foldedGain > 0.0 && foldedGain < 1.0);
            st.setTuneEnabled(true);             // the button: Tune, then MOX, which is on
            st.requestMox(true);
            spin(600);
            CHECK(st.moxActive() && st.tuneEnabled());
            CHECK(st.txWireDriveByte() > 0);
            if (c.mode == 1 && c.tunePct < 25) SAME(st.driveInUseRaw(), raw(c.tunePct));
            else                               SAME(st.txWireDriveByte(), folded);
            // It still acts as it did, and says so.
            CHECK(st.swrProtectTripped() && st.swrProtectReason() == why);
            if (c.mode == 1) { pr.setTuneDrivePct(90); spin(50); }
            st.setTxDriveLevel(raw(95));         // for the next key-down
            spin(50);
            st.setTuneEnabled(false);
            spin(300);
            CHECK(st.moxActive() && !st.tuneEnabled());
            SAME(st.txWireDriveByte(), folded);
            st.setTuneEnabled(true);             // and once more
            spin(100);
            st.setTuneEnabled(false);
            spin(100);
            most.lookAll();
            CHECK(most.gain <= foldedGain);
            SAME(most.byte, folded);
        }
        SAME(w.acts, 1);
        st.requestMox(false); spin(250);
        keyMox(st);
        SAME(st.txWireDriveByte(), full);        // a fresh key-down has it back
        CHECK(!st.swrProtectTripped() && st.swrProtectReason().isEmpty());
        st.requestMox(false); spin(250);
        if (c.watts) disarmCap(st);
    }

    caseName = "Tune under folded MOX, still bad";  // the next step is from the fold
    foldSetup(st, pr, 1, 100, 100);
    keyMox(st);
    { FoldWatch w(st); w.badSwr(); }
    st.setTuneEnabled(true);
    sameFolds(foldsToCut(st), {127, 63, 31, 25});
}

// The same with the watts cap armed, while Tune is learning the band's ceiling.
static void foldCapped(HL2Stream &st, Prefs &pr) {
    FoldWatch w(st);
    const int band = lyra::paPowerBandIndexForFreq(14200000);
    for (const int mode : {1, 0}) {
        caseName = mode ? "fold while capped, Tune slider" : "fold while capped, Tune follows TX Drive";
        foldSetup(st, pr, mode, 100, 100);
        st.setFullOutputForBand(band, 5.0);
        st.clearCapLearnForBand(band);
        st.setMaxOutputW(4.0);
        st.setCapArmed(true);
        keyTune(st);
        const int before = w.badSwr();
        CHECK(before < kByte100 && w.sentAfter < before);
        const int folded = w.sentAfter;
        for (int i = 0; i < 20; ++i) { spin(30); if (st.txWireDriveByte() > folded) break; }
        CHECK(st.txWireDriveByte() <= folded);
        unkey(st);
        keyTune(st);
        CHECK(st.txWireDriveByte() > folded);    // the next key-down has it back
        unkey(st);
        SAME(storedSlider(), raw(100));
        st.setCapArmed(false);
        st.setMaxOutputW(0);
    }
}

int main(int argc, char **argv) {
    setvbuf(stdout, nullptr, _IOLBF, 0);
    qputenv("QT_QPA_PLATFORM", "offscreen");
    QTemporaryDir tmp;
    if (!tmp.isValid() || argc != 2) return 2;
    QStandardPaths::setTestModeEnabled(true);
    QGuiApplication app(argc, argv);
    QCoreApplication::setOrganizationName("LyraTest-TuneDrive");
    QCoreApplication::setApplicationName("LyraTest-TuneDrive");
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, tmp.path());
    if (!QSettings().fileName().startsWith(tmp.path())) return 2;

    lyra::wire::prn = new lyra::wire::RadioNet();
    HL2Stream st;
    Prefs pr;
    lyra::engine::wiring::tuneDrive(&st, &pr);
    st.setRx1FreqHz(14200000);
    st.setTxFreqHz(14200000);
    st.setTxMode(1);                          // USB
    st.setTxEnabled(true);

    if (!std::strcmp(argv[1], "limit")) limit(st, pr);
    else if (!std::strcmp(argv[1], "fold")) {
        fold(st, pr);
        foldInUse(st, pr);
        foldSpike(st, pr);
        foldSaved(st, pr);
    } else if (!std::strcmp(argv[1], "fold-capped")) {
        foldCapped(st, pr);
        foldSlider(st, pr);
        foldTuneUnderMox(st, pr);
    }
    else return 2;

    std::printf("tune_drive_limits %s: %d checks, %d failed\n", argv[1], checks, failures);
    std::fflush(stdout);
    tmp.remove();
    std::_Exit(failures ? 1 : 0);             // the engine's own quit order is EngineHost's
}

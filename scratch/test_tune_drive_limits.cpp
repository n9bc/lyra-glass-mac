// Tune's own drive (its slider, or the fixed value) is held by the same limits
// as the TX Drive slider: the max drive limit and the high-SWR fold.  On the real HL2Stream, Prefs and Tune-drive wiring;
// what is checked is the drive byte sent.
//
// No radio: no socket is opened and the watts are made up.  Settings are in a
// temporary folder.
//   ctest --test-dir build -R '^tune_drive_limits'

#include "bands.h"
#include "engine/EngineHostWiring.h"
#include "hl2_stream.h"
#include "prefs.h"
#include "wire/RadioNet.h"

#include <QElapsedTimer>
#include <QGuiApplication>
#include <QSettings>
#include <QStandardPaths>
#include <QTemporaryDir>

#include <cmath>
#include <cstdio>
#include <cstring>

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
    explicit FoldWatch(HL2Stream &s) : st(s) {
        QObject::connect(&st, &HL2Stream::swrProtectCut, &st, [this] {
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
    else if (!std::strcmp(argv[1], "fold")) fold(st, pr);
    else if (!std::strcmp(argv[1], "fold-capped")) foldCapped(st, pr);
    else return 2;

    std::printf("tune_drive_limits %s: %d checks, %d failed\n", argv[1], checks, failures);
    std::fflush(stdout);
    tmp.remove();
    std::_Exit(failures ? 1 : 0);             // the engine's own quit order is EngineHost's
}

// In CW the radio keys itself, from its KEY jack or from host text sent as cwx
// bits, without the host raising MOX.  SWR protection and the TX time limit have
// to hold there too.  On the real HL2Stream and CwKeyer, against a small
// simulated radio; what is checked is the latched SWR reason, txTimeoutFired and
// whether the radio still makes RF.
//
// With TX off, TX Inhibit on or another lock, nothing at the radio transmits: not
// the KEY jack, not the foot switch, not text.  Allowed again, a key that is still
// down has to be let go first, and until then MOX, Tune and the rest are refused too:
// the radio sends a full carrier for a key that is down under MOX.
//
// No radio: no socket is opened and the watts are made up.  Settings are in a
// temporary folder.
//   ctest --test-dir build -R '^cw_protection'

#include "hl2_stream.h"
#include "engine/TxController.h"
#include "tx/CwKeyer.h"
#include "wire/Ep6RecvThread.h"
#include "wire/ForceCandC.h"
#include "wire/FrameComposer.h"
#include "wire/MetisFrame.h"
#include "wire/RadioNet.h"
#include "wire/RbpFilter.h"
#include "xvtrslots.h"

#include <QElapsedTimer>
#include <QGuiApplication>
#include <QSettings>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QThread>
#include <QTimer>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <deque>
#include <functional>
#include <memory>
#include <string>
#include <thread>
#include <utility>
#include <vector>

using lyra::ipc::HL2Stream;

static int checks = 0, failures = 0;
static const char *caseName = "";
#define CHECK(c) do { ++checks; if (!(c)) { \
    std::printf("FAIL [%s] line %d  %s\n", caseName, __LINE__, #c); ++failures; } } while (0)
#define SAME(a, b) do { ++checks; const int x = int(a), y = int(b); if (x != y) { \
    std::printf("FAIL [%s] line %d  %s = %d, want %d\n", caseName, __LINE__, #a, x, y); ++failures; } } while (0)

// The stream only says it runs once a radio answers, and only open() starts
// the 50 ms key-line poll.  The time limit's floor is 60 s, so it is shortened
// behind the setter.  The CW watch's timer is slowed to stand for a busy main
// thread, which can't be made busy here: the simulated radio runs on it too.
// The sample rate is set behind its setter, which refuses 48 kHz.
template <auto R, auto T, auto S, auto W, auto B, auto L, auto K, auto M> struct Open {
    friend QTimer *limitOf(HL2Stream &s) { return s.*L; }
    friend std::atomic<bool> &runningOf(HL2Stream &s) { return s.*R; }
    friend QTimer &pollOf(HL2Stream &s) { return s.*T; }
    friend int &timeoutSecOf(HL2Stream &s) { return s.*S; }
    friend QTimer &watchOf(HL2Stream &s) { return s.*W; }
    friend std::unique_ptr<lyra::tx::CwKeyer> &keyerOf(HL2Stream &s) { return s.*K; }
    friend std::atomic<bool> &mayKeyOf(HL2Stream &s) { return s.*M; }
    friend std::atomic<std::uint8_t> &rateBitsOf(HL2Stream &s) { return s.*B; }
};
std::atomic<bool> &runningOf(HL2Stream &);
QTimer &pollOf(HL2Stream &);
int &timeoutSecOf(HL2Stream &);
QTimer &watchOf(HL2Stream &);
std::unique_ptr<lyra::tx::CwKeyer> &keyerOf(HL2Stream &);
std::atomic<bool> &mayKeyOf(HL2Stream &);
std::atomic<std::uint8_t> &rateBitsOf(HL2Stream &);
QTimer *limitOf(HL2Stream &);                         // the running time limit
template struct Open<&HL2Stream::running_, &HL2Stream::hwPttTimer_, &HL2Stream::txTimeoutSec_,
                     &HL2Stream::cwWatchTimer_, &HL2Stream::sampleRateBits_,
                     &HL2Stream::txSafetyTimer_, &HL2Stream::cwKeyer_,
                     &HL2Stream::cwMayKey_>;

// What open() tells the radio around START, without a socket.
template <auto F> struct Starter {
    friend bool startRadioOf(HL2Stream &s, const std::function<bool()> &start) { return (s.*F)(start); }
};
bool startRadioOf(HL2Stream &, const std::function<bool()> &start);
template struct Starter<&HL2Stream::startRadio_>;

// open() starts Auto LNA's 100 ms loop too.
template <auto T> struct AutoLna {
    friend QTimer &autoLnaOf(HL2Stream &s) { return s.*T; }
};
QTimer &autoLnaOf(HL2Stream &);
template struct AutoLna<&HL2Stream::autoLnaTimer_>;

// In place of wire/MetisFrame.cpp: the datagrams the app composes come here, and
// not one of them leaves the program.
static std::function<void(const std::uint8_t *)> wireOut;
namespace lyra::wire {
void metis_wire_bind(int, std::uint32_t) {}
int metis_write_frame(int, const std::uint8_t *payload) { if (wireOut) wireOut(payload); return 1024; }
std::uint32_t metis_out_seq_num() { return 0; }
int metis_socket_fd() { return -1; }
std::uint32_t metis_radio_ip_be() { return 0; }
}

// The key line and the power readings arrive in the radio's status headers, so
// they are given that way, to the stream's own receiver (never started).
template <auto F> struct Header {
    friend void statusHeader(lyra::wire::Ep6RecvThread &t, const uint8_t cc[5]) { (t.*F)(cc); }
};
void statusHeader(lyra::wire::Ep6RecvThread &, const uint8_t cc[5]);
template struct Header<&lyra::wire::Ep6RecvThread::decode_status_header>;

// For the one case with a thread of its own: it takes the place of the receiver's,
// so that close() stops and joins it as it does the real one.
template <auto T, auto R, auto S> struct Receiver {
    friend std::unique_ptr<std::thread> &threadOf(lyra::wire::Ep6RecvThread &t) { return t.*T; }
    friend std::atomic<bool> &receivingOf(lyra::wire::Ep6RecvThread &t) { return t.*R; }
    friend std::atomic<bool> &stopAskedOf(lyra::wire::Ep6RecvThread &t) { return t.*S; }
};
std::unique_ptr<std::thread> &threadOf(lyra::wire::Ep6RecvThread &);
std::atomic<bool> &receivingOf(lyra::wire::Ep6RecvThread &);
std::atomic<bool> &stopAskedOf(lyra::wire::Ep6RecvThread &);
template struct Receiver<&lyra::wire::Ep6RecvThread::thread_, &lyra::wire::Ep6RecvThread::running_,
                         &lyra::wire::Ep6RecvThread::stop_request_>;

static void spin(int ms) {
    QElapsedTimer t; t.start();
    do { QCoreApplication::processEvents(QEventLoop::AllEvents, 5); } while (t.elapsed() < ms);
}

// ---- The simulated radio --------------------------------------------------

struct Element { int ms; bool down; };

// "PARIS " at `wpm`: element, character and word gaps of 1, 3 and 7 dits.
static std::vector<Element> paris(int wpm) {
    const int dit = 1200 / wpm;
    std::vector<Element> e;
    for (const char *ch : {".--.", ".-", ".-.", "..", "..."}) {
        for (const char *m = ch; *m; ++m) {
            e.push_back({*m == '.' ? dit : 3 * dit, true});
            e.push_back({dit, false});
        }
        e.back().ms = 3 * dit;
    }
    e.back().ms = 7 * dit;
    return e;
}

// The shortest elements, with nothing longer between them.
static std::vector<Element> dits(int wpm) {
    return {{1200 / wpm, true}, {1200 / wpm, false}};
}

// It runs on its own time, `ms`, which only its frames move on: what it sends is
// the same however late this Mac's timers are.
struct Radio {
    static constexpr double kFwdW = 3.0;
    static constexpr double kErrMs = 4.0;   // how long an edge or a late reading is wrong
    bool jack = false;              // the key in the KEY jack is down: the tip
    bool dash = false;              // or its ring, a dash paddle: no status bit of its own
    bool foot = false;              // foot switch on the PTT line
    bool lineStuck = false;         // a unit whose PTT line reads high at rest
    bool frames = true;             // the link: false, and nothing arrives
    int acksIn8 = 0;                // of 8 status headers, how many are an ACK instead
    bool badAcks = false;           // what they carry reads as bad SWR and a held key
    int lostIn8 = 0;                // and of 8 packets, how many are lost
    unsigned dice = 1;              // the same every time
    bool lost = false, half = false;   // this packet; its second frame is next
    double swr = 1.2;
    bool overload = false;          // the converter clips
    // The readings as an element starts and as it ends say the opposite.
    enum class Edge { True, LooksBad, LooksGood } edge = Edge::True;
    enum class Late { None, Fwd, Rev } late = Late::None;   // one reading behind the other
    std::deque<std::pair<int, int>> sent;   // forward and reverse, the last kErrMs
    bool rf = false;
    int rfSamples = 0;              // cycles with RF on
    int relayMoves = 0;             // cycles with tr_disable set
    double ms = 0, owedMs = 0, rfOnMs = 0, patternMs = 0;
    double hangMs = 0, downMs = -1e9;   // CW hang on the PTT line; when a key was last down
    QElapsedTimer wall;
    int tickMs = 5;                 // about this much arrives in one bunch
    HL2Stream *stream = nullptr;
    lyra::wire::Ep6RecvThread *ep6 = nullptr;
    bool ditsOnly = false;
    std::vector<Element> pattern;   // keyed by hand when not empty
    QTimer tick;

    // Wired, the radio knows only what the frames told it, in the order they came: a
    // datagram every 2.6 ms from the app's own composer.  Otherwise it reads the
    // app's bits, as if every frame came at once.
    static constexpr double kDatagramMs = 126 / 48.0;
    bool wired = false;
    struct { bool run = true, pa = false, mox = false, cw = false; } told;
    double nextMs = 0;              // when the next datagram is due
    double moxOffMs = -1e9;         // the MOX bit went off
    double keyRfMs = -1e9;          // a key at the radio was last on the air
    int keyRf = 0;                  // cycles with that, a full carrier
    void hear(const std::uint8_t *payload) {
        for (int half = 0; half < 2; ++half) {
            const std::uint8_t *cc = payload + 512 * half + 3;
            const bool mox = cc[0] & 1;
            if (told.mox && !mox) moxOffMs = ms;
            told.mox = mox;
            const int address = (cc[0] >> 1) & 0x3f;
            if (address == 0x09) told.pa = (cc[2] & 0x08) != 0;
            if (address == 0x0f) told.cw = (cc[1] & 1) != 0;
        }
    }
    void wire() {
        static const char silence[1008] = {};
        for (HANDLE &h : lyra::wire::prn->hobbuffsRun) if (!h) h = ::CreateSemaphore(nullptr, 0, 1, nullptr);
        wireOut = [this](const std::uint8_t *p) { hear(p); };
        for (int i = 0; i < 20; ++i) lyra::wire::write_main_loop_hl2(silence);   // one round
        nextMs = ms;
        wired = true;
    }

    // THE GATEWARE RULE.  Correct it here if the gateware says otherwise.
    //   KEY jack: key down AND the PA enable bit.  cw_enable does not matter, nor
    //   the mode, nor MOX: a key that is down under MOX makes the same full carrier
    //   (radio.v, PTTTX to CWTX).
    //   Host text: cwx AND cw_enable AND the PA enable bit.
    //   Host MOX outside CW: a carrier, with the PA enable bit.
    //   The PTT line reads high while the CW keyer keys (either source) and for
    //   its hang after that, or while the foot switch is down, PA or not.
    // Returns the key and line bits of the status headers.
    int gateware() {
        auto *p = lyra::wire::prn;
        static const char silence[1008] = {};
        for (; wired && nextMs <= ms; nextMs += kDatagramMs) lyra::wire::write_main_loop_hl2(silence);
        const bool pa = wired ? told.run && told.pa : (lyra::wire::ApolloTuner & 0x08) != 0;
        const bool key = jack || dash;
        const bool textKey = p->tx[0].cwx && (wired ? told.cw : bool(p->cw.cw_enable));
        const bool moxCarrier = (wired ? told.mox : bool(lyra::wire::XmitBit)) && txMode != 3 && txMode != 4;
        rf = pa && (key || textKey || moxCarrier);
        if (pa && key) { ++keyRf; keyRfMs = ms; }
        if (key || textKey) downMs = ms;
        const bool line = ms - downMs <= hangMs || foot || lineStuck;
        if (lyra::wire::ApolloFilt) ++relayMoves;
        return (jack ? 4 : 0) | (line ? 1 : 0);
    }
    int roll8() { dice = dice * 1103515245u + 12345u; return int(dice >> 16) % 8; }
    // One status header: its class with the bits, then two 16-bit words.  A packet
    // carries two.  An answer to a command (bit 7) comes in the place of one, with
    // data of its own: here what would be full power, none of it reflected, or with
    // `badAcks` all of it, and any key bits.
    void header(int c0, int a, int b) {
        if (!half) lost = roll8() < lostIn8;
        half = !half;
        const bool ack = roll8() < acksIn8;
        if (lost) return;
        if (ack) {
            c0 = 0x80 | (c0 & 0x78) | (badAcks ? roll8() : 0);
            a = (c0 & 0x10) && !badAcks ? 0 : 0x0fff;
            b = 0x0fff;
        }
        const uint8_t cc[5] = {uint8_t(c0), uint8_t(a >> 8), uint8_t(a), uint8_t(b >> 8), uint8_t(b)};
        statusHeader(*ep6, cc);
    }
    int txMode = 1;                 // WDSP: USB 1, CWL 3, CWU 4

    static int rawFor(double w) {   // inverse of the HL2 coupler formula
        return w > 0 ? int(std::lround(std::sqrt(w * 1.5) * 4095.0 / 3.3 + 6.0)) : 0;
    }

    // One cycle of the four status headers, `cycleMs` long.
    void cycle(double cycleMs) {
        ms += cycleMs;
        double left = 1e9;                            // of this element
        if (!pattern.empty()) {
            int total = 0;
            for (const auto &e : pattern) total += e.ms;
            double at = std::fmod(ms - patternMs, double(total));
            for (const auto &e : pattern) {
                if (at < e.ms) { jack = e.down; left = e.ms - at; break; }
                at -= e.ms;
            }
        }
        const bool before = rf;
        const int bits = gateware();
        if (rf && !before) rfOnMs = ms;
        const bool atEdge = rf && (ms - rfOnMs < kErrMs || left <= kErrMs);
        const double now = edge == Edge::True || !atEdge ? swr : edge == Edge::LooksBad ? 50.0 : 1.0;
        const double rho = (now - 1.0) / (now + 1.0);
        sent.emplace_back(rf ? rawFor(kFwdW) : 0, rf ? rawFor(kFwdW * rho * rho) : 0);
        while (sent.size() > size_t(kErrMs / cycleMs) + 1) sent.pop_front();
        if (frames) {                                 // overload, forward, reverse, supply
            header(0x00 | bits, overload ? 0x0100 : 0, 0);
            header(0x08 | bits, 0, (late == Late::Fwd ? sent.front() : sent.back()).first);
            header(0x10 | bits, (late == Late::Rev ? sent.front() : sent.back()).second, 0);
            header(0x18 | bits, 0, 0);
        }
        if (rf) ++rfSamples;
    }
    // The frames of the next `forMs`, all at once.  A frame carries 19 samples of
    // each of the four receivers.
    void run(double forMs) {
        const double cycleMs = 4 * 19 * 1000.0 / (48000 << rateBitsOf(*stream).load());
        for (owedMs += forMs; owedMs >= cycleMs; owedMs -= cycleMs) cycle(cycleMs);
    }

    void bunches(int everyMs) { tickMs = everyMs; tick.setInterval(everyMs); }
    void start(HL2Stream &st) {
        stream = &st;
        ep6 = &st.ep6Thread();
        run(600);                                     // at rest since connecting
        tick.setTimerType(Qt::PreciseTimer);
        tick.setInterval(tickMs);
        // A late tick brings what the radio sent meanwhile, but no more than a
        // little: the tests that block this thread send what they mean to.
        QObject::connect(&tick, &QTimer::timeout, &st, [this] {
            run(std::min(wall.nsecsElapsed() / 1e6, std::max(50.0, 2.0 * tickMs)));
            wall.start();
        });
        wall.start();
        tick.start();
    }
    void key(bool down) { pattern.clear(); jack = down; }
    void keyByHand(int wpm) { pattern = ditsOnly ? dits(wpm) : paris(wpm); patternMs = ms; }
    // Cycles with RF on during the next `forMs`.
    int rfDuring(int forMs) { const int a = rfSamples; spin(forMs); return rfSamples - a; }
};

// ---------------------------------------------------------------------------

struct Rig {
    HL2Stream &st;
    Radio &radio;
    int timeouts = 0;
    void mode(int m) { radio.txMode = m; st.setTxMode(m); }
};

constexpr int kUsb = 1, kCwu = 4;
// Up for longer than a paddle's gap (250 ms, and a 50 ms look): the key is let go.
constexpr int kUpMs = 400;

static void sendText(Rig &r, int wpm) {
    r.st.setCwKeyerSpeedWpm(wpm);
    QString text;
    for (int i = 0; i < 40; ++i) text += QStringLiteral("PARIS ");
    r.st.sendCw(text);
}

// Bad SWR in CW: the protection has to latch a reason, and the RF has to stop
// and stay stopped while the sending goes on.
static void badSwr(Rig &r, bool text, int wpm) {
    r.mode(kCwu);
    r.radio.swr = 10.0;
    if (text) sendText(r, wpm); else r.radio.keyByHand(wpm);
    const double from = r.radio.ms;                   // the radio's time, not this Mac's
    QElapsedTimer t; t.start();
    while (r.st.swrProtectReason().isEmpty() && r.radio.ms - from < 3000 && t.elapsed() < 20000) spin(10);
    std::printf("info: waited %.0f ms, reason '%s', RF cycles %d\n", r.radio.ms - from,
                r.st.swrProtectReason().toUtf8().constData(), r.radio.rfSamples);
    CHECK(r.radio.rfSamples > 0);                     // it did key
    CHECK(!r.st.swrProtectReason().isEmpty());
    spin(700);                                        // time to unkey
    const int after = r.radio.rfDuring(3000);
    std::printf("info: RF cycles in the 3 s after: %d\n", after);
    SAME(after, 0);
}

static void goodSwr(Rig &r, bool text, int wpm) {
    r.mode(kCwu);
    r.radio.swr = 1.2;
    if (text) sendText(r, wpm); else r.radio.keyByHand(wpm);
    bool tripped = false;
    QElapsedTimer t; t.start();
    while (t.elapsed() < 6000) { spin(20); tripped = tripped || !r.st.swrProtectReason().isEmpty(); }
    CHECK(!tripped);
    SAME(r.timeouts, 0);
    CHECK(r.radio.rfDuring(1500) > 0);                // still on the air
}

// The time limit, shortened to 3 s.
constexpr int kLimitSec = 3;
static void expectTimeout(Rig &r, QElapsedTimer &t) {
    while (!r.timeouts && t.elapsed() < (kLimitSec + 3) * 1000) spin(10);
    std::printf("info: waited %lld ms, txTimeoutFired %d time(s)\n", (long long)t.elapsed(), r.timeouts);
    CHECK(r.radio.rfSamples > 0);
    CHECK(r.timeouts > 0);
    CHECK(t.elapsed() >= kLimitSec * 1000 - 300);     // not early
    spin(700);
    const int after = r.radio.rfDuring(2000);
    std::printf("info: RF cycles in the 2 s after: %d\n", after);
    SAME(after, 0);
}

static void timeLimit(Rig &r, const std::string &how) {
    timeoutSecOf(r.st) = kLimitSec;
    QElapsedTimer t;
    if (how == "mox") {                               // control for the short limit
        r.mode(kUsb);
        t.start();
        r.st.requestMox(true);
        expectTimeout(r, t);
        CHECK(!r.st.moxActive());
        return;
    }
    r.mode(kCwu);
    t.start();
    if (how == "held") r.radio.key(true);
    else if (how == "text") sendText(r, 25);
    else r.radio.keyByHand(25);
    expectTimeout(r, t);
}

// ---- TX off, and the other locks ------------------------------------------

constexpr int kDigu = 7;
static bool paBit() { return (lyra::wire::ApolloTuner & 0x08) != 0; }

#define REFUSED(want) do { ++checks; if (r.st.keyRefusedText() != QLatin1String(want)) { \
    std::printf("FAIL [%s] line %d  refused '%s'\n", caseName, __LINE__, \
                r.st.keyRefusedText().toUtf8().constData()); ++failures; } } while (0)

static const char *const kHeldText = "Release the key or foot switch, then press it again.";
static const char *const kKeyDownText = "A key is held down at the radio. Release it or check its cable.";

// The TX switch, TX Inhibit or a recording converting, whichever the case is about.
enum class By { TxOff, Inhibit, Convert };
struct Block {
    Rig &r;
    By by;
    const char *why() const {
        return by == By::TxOff ? "TX is off. Turn it on to transmit."
             : by == By::Inhibit ? "TX Inhibit is on. Turn it off to transmit."
             : "A recording is converting to MP4. Wait for it to finish.";
    }
    void operator()(bool on) const {
        if (by == By::TxOff) r.st.setTxEnabled(!on);
        else if (by == By::Inhibit) r.st.setTxInhibit(on);
        else r.st.setConvertLockout(on);
    }
};

static void keyJackBlocked(Rig &r, By by) {
    const Block block{r, by};
    const std::string name = caseName;
    timeoutSecOf(r.st) = kLimitSec;                   // a key that is blocked runs no limit
    r.st.setCwHangDelayMs(0);
    for (const int mode : {kCwu, kUsb, kDigu}) {
        const std::string in = name + ", mode " + std::to_string(mode);
        caseName = in.c_str();
        r.mode(mode);
        r.radio.relayMoves = 0;
        spin(300);
        REFUSED("");

        block(true);                                  // then the key
        spin(200);
        REFUSED("");
        r.radio.key(true);
        SAME(r.radio.rfDuring((kLimitSec + 1) * 1000), 0);
        REFUSED(block.why());
        r.radio.keyByHand(25);
        SAME(r.radio.rfDuring(700), 0);
        r.radio.key(false);
        spin(500);
        block(false);
        REFUSED("");
        CHECK(paBit());                               // at once: the key is up

        r.radio.key(true);                            // while the key is down
        CHECK(r.radio.rfDuring(500) > 0);
        block(true);
        CHECK(!paBit());
        spin(100);
        SAME(r.radio.rfDuring(1000), 0);
        block(false);                                 // and it is still down
        REFUSED(kHeldText);
        SAME(r.radio.rfDuring(1000), 0);
        r.radio.key(false);
        spin(100);
        CHECK(!paBit());                              // a paddle's gap is not yet a release
        spin(400);
        CHECK(paBit());
        REFUSED("");
        r.radio.key(true);
        CHECK(r.radio.rfDuring(500) > 0);
        r.radio.key(false);
        spin(2500);
        SAME(r.radio.relayMoves, 0);                  // never the T/R relay's bit
    }
    caseName = "blocked, then into CW";
    r.mode(kUsb);
    block(true);
    spin(300);
    r.mode(kCwu);
    r.radio.key(true);
    SAME(r.radio.rfDuring(1000), 0);
    r.radio.key(false);
    spin(300);
    block(false);
    SAME(r.timeouts, 0);
}

static void footBlocked(Rig &r, By by) {
    const Block block{r, by};
    const std::string name = caseName;
    r.st.setHwPttEnabled(true);
    for (const int mode : {kUsb, kDigu, kCwu}) {
        const std::string in = name + ", mode " + std::to_string(mode);
        caseName = in.c_str();
        const bool keys = mode != kCwu;               // in CW the switch only holds the line
        r.mode(mode);
        spin(300);
        block(true);
        spin(200);
        r.radio.foot = true;
        spin(500);
        CHECK(!r.st.moxActive());                     // the press alone still reads as an intent
        SAME(r.radio.rfDuring(300), 0);
        REFUSED(block.why());
        block(false);                                 // allowed with the foot still down
        REFUSED(kHeldText);
        spin(700);
        CHECK(!r.st.moxActive());
        SAME(r.radio.rfDuring(300), 0);
        r.radio.foot = false;
        spin(kUpMs);
        CHECK(!r.st.keyIntentOrMox());
        r.radio.foot = true;                          // pressed again
        spin(400);
        CHECK(r.st.moxActive() == keys);
        CHECK((r.radio.rfDuring(300) > 0) == keys);
        if (keys) REFUSED("");
        block(true);                                  // blocked while keyed
        spin(300);
        CHECK(!r.st.moxActive());
        SAME(r.radio.rfDuring(500), 0);
        block(false);
        spin(500);
        CHECK(!r.st.moxActive());
        SAME(r.radio.rfDuring(500), 0);
        r.radio.foot = false;
        spin(500);
        REFUSED("");
        CHECK(paBit());
    }
}

// Text from every place that takes any, asked for and already going out.
static void textBlocked(Rig &r, By by) {
    const Block block{r, by};
    r.mode(kCwu);
    r.st.setCwKeyerSpeedWpm(25);
    int staged = 0;
    QObject::connect(&r.st, &HL2Stream::cwTypeAheadTextChanged, &r.st,
        [&](const QString &sent, const QString &waiting) { if (!sent.isEmpty() || !waiting.isEmpty()) ++staged; });
    const std::vector<std::function<void()>> ask = {
        [&] { r.st.cwTypeAhead("PARIS PARIS"); },
        [&] { r.st.cwQueueMessage("CQ TEST ", "N0CALL", " "); },
        [&] { r.st.cwCorrectCallsign("N0CALL"); },
        [&] { r.st.sendCw("PARIS PARIS"); },
    };
    for (size_t i = 0; i < ask.size(); ++i) {
        std::printf("info: way %d\n", int(i));
        block(true);
        REFUSED("");
        staged = 0;
        ask[i]();
        REFUSED(block.why());
        CHECK(!r.st.cwKeyerBusy());
        SAME(r.radio.rfDuring(700), 0);
        CHECK(!r.st.cwKeyerBusy() && !r.st.cwKeyingActive());
        SAME(staged, 0);
        block(false);                                 // it isn't kept for later
        REFUSED("");
        SAME(r.radio.rfDuring(1000), 0);

        if (i == 2) continue;                         // it only changes what is queued
        if (i == 1) r.st.setCwTerminal(true);         // PTT stays up between messages
        ask[i]();
        CHECK(r.radio.rfDuring(700) > 0);
        if (i) r.st.cwQueueMessage("TU ", "N0CALL", "");
        block(true);
        spin(100);
        CHECK(!r.st.cwKeyerBusy());
        SAME(r.radio.rfDuring(500), 0);
        block(false);
        SAME(r.radio.rfDuring(1500), 0);
        CHECK(!r.st.cwKeyerBusy());
        SAME(lyra::wire::prn->tx[0].cwx_ptt, 0);
        r.st.setCwTerminal(false);
        spin(1500);
    }
    SAME(r.timeouts, 0);
}

// Ten letters typed while refused: told once, in the log and on the screen.
static void typingRefused(Rig &r) {
    r.mode(kCwu);
    int lines = 0, shown = 0, replay = 0;
    QObject::connect(&r.st, &HL2Stream::logLine, &r.st, [&](const QString &l) { if (l.contains("BLOCKED")) ++lines; });
    QObject::connect(&r.st, &HL2Stream::keyRefusedTextChanged, &r.st, [&] { ++shown; });
    QObject::connect(&r.st, &HL2Stream::bandReplayRefused, &r.st, [&] { ++replay; });
    const auto type = [&] { for (const char c : std::string("PARISPARIS")) { r.st.cwTypeAhead(QString(QChar(c))); spin(20); } };
    for (const By by : {By::TxOff, By::Inhibit, By::Convert}) {
        const Block block{r, by};
        lines = shown = 0;
        block(true);
        type();
        SAME(lines, 1);
        SAME(shown, 1);
        REFUSED(block.why());
        block(false);
        SAME(shown, 2);                               // gone again
        SAME(r.radio.rfDuring(700), 0);
    }
    lines = 0;
    CHECK(r.st.beginBandReplay());
    type();
    SAME(lines, 1);
    SAME(replay, 1);
    r.st.endBandReplay();
    SAME(r.radio.rfDuring(700), 0);
    type();
    CHECK(r.radio.rfDuring(700) > 0);
}

// Text that gets past every gate, as from a path still to be written, straight into
// the keyer: the last check stops it, and what is queued doesn't wait for TX on.
static void lastCheck(Rig &r) {
    r.mode(kCwu);
    r.st.sendCw("E");                                 // makes the keyer
    spin(2500);
    auto &keyer = *keyerOf(r.st);
    for (const By by : {By::TxOff, By::Inhibit, By::Convert}) {
        const Block block{r, by};
        for (int way = 0; way < 3; ++way) {
            block(true);
            std::atomic<int> ups{0};
            r.st.setCwEdgeHook([&ups](bool key, bool ptt) { if (key || ptt) ++ups; });   // keyer's thread
            if (way == 0) keyer.send("PARIS PARIS PARIS", 25);
            else if (way == 1) keyer.queueMessage("CQ TEST ", "N0CALL", " TEST", 25);
            else for (const char c : std::string("PARISPARIS")) keyer.pushChar(c, 25);
            SAME(r.radio.rfDuring(500), 0);
            SAME(lyra::wire::prn->tx[0].cwx_ptt, 0);
            CHECK(!keyer.busy());
            r.st.applyRemoteCw(true, true);           // and with no keyer at all
            SAME(lyra::wire::prn->tx[0].cwx, 0);
            SAME(lyra::wire::prn->tx[0].cwx_ptt, 0);
            r.st.applyRemoteCw(false, false);
            r.st.setCwEdgeHook({});
            SAME(ups, 0);
            block(false);
            SAME(r.radio.rfDuring(1500), 0);          // gone, not kept
        }
    }
    // Allowed again and sent in the same moment, many times: never refused.  With the
    // radio silent, or its line would still read down from the text before.
    r.radio.tick.stop();
    int sent = 0;
    for (int i = 0; i < 200; ++i) {
        r.st.setTxEnabled(false);
        r.st.setTxEnabled(true);
        std::atomic<bool> up{false};
        r.st.setCwEdgeHook([&up](bool key, bool) { if (key) up = true; });
        if (i & 1) r.st.cwQueueMessage("", "E", ""); else r.st.cwTypeAhead("E");
        QElapsedTimer t; t.start();
        while (!up && t.elapsed() < 1000) QThread::usleep(200);   // the main thread is busy
        if (up) ++sent;
        r.st.setCwEdgeHook({});
        while (keyer.busy() && t.elapsed() < 2000) spin(1);
    }
    SAME(sent, 200);
}

// Morse from the edges the keyer makes: when each came and which way.
struct Edges {
    std::vector<std::pair<double, bool>> list;        // the keyer's thread writes
    std::chrono::steady_clock::time_point from;
    bool was = false;
    void listen(HL2Stream &st) {
        from = std::chrono::steady_clock::now();
        st.setCwEdgeHook([this](bool key, bool) {
            if (key == was) return;
            was = key;
            list.emplace_back(std::chrono::duration<double, std::milli>(
                std::chrono::steady_clock::now() - from).count(), key);
        });
    }
};
static void untilSent(Rig &r) {
    QElapsedTimer t; t.start();
    while (!r.st.cwKeyerBusy() && t.elapsed() < 2000) spin(1);
    while (r.st.cwKeyerBusy() && t.elapsed() < 20000) spin(1);
    r.st.setCwEdgeHook({});
}

// A call that is corrected while its message goes out.
static void correctCall(Rig &r) {
    r.mode(kCwu);
    r.st.setCwKeyerSpeedWpm(40);
    QString sent;
    QObject::connect(&r.st, &HL2Stream::cwCallsignSent, &r.st, [&](const QString &s) { sent = s; });
    Edges e;
    e.listen(r.st);
    r.st.cwQueueMessage("CQ TEST ", "N0CALL", " K");
    spin(500);
    CHECK(r.st.cwKeyerBusy());
    r.st.cwCorrectCallsign("EE");
    untilSent(r);
    spin(50);
    CHECK(sent == "EE");
    SAME(e.list.size() / 2, 4 + 4 + 1 + 1 + 3 + 1 + 1 + 1 + 3);   // CQ TEST EE K
    REFUSED("");
}

// Typed text with TX on, against the exact lengths of its elements.
static void typedTiming(Rig &r) {
    r.mode(kCwu);
    r.st.setCwKeyerSpeedWpm(25);                      // 48 ms dits
    Edges e;
    e.listen(r.st);
    for (const char c : std::string("PARIS")) r.st.cwTypeAhead(QString(QChar(c)));
    untilSent(r);
    std::vector<double> want;                         // up and down edges, from the first
    double at = 0;
    for (const auto &el : paris(25)) { if (el.down) { want.push_back(at); want.push_back(at + el.ms); } at += el.ms; }
    SAME(e.list.size(), want.size());
    if (e.list.size() != want.size()) return;
    std::vector<double> off;
    for (size_t i = 0; i < want.size(); ++i) off.push_back(e.list[i].first - e.list[0].first - want[i]);
    // A busy Mac wakes late, but that never adds up from element to element.
    const auto middle = [&off](size_t from) {
        std::vector<double> half(off.begin() + from, off.begin() + from + off.size() / 2);
        std::sort(half.begin(), half.end());
        return half[half.size() / 2];
    };
    const double early = middle(0), late = middle(off.size() / 2);
    const auto [least, most] = std::minmax_element(off.begin(), off.end());
    std::printf("info: 28 edges off by %.2f to %.2f ms, first half %.2f, second %.2f\n", *least, *most, early, late);
    CHECK(std::abs(late - early) < 5.0);
    CHECK(*least > -15.0 && *most < 15.0);
}

// Allowed again with the key down: MOX, Tune and text would put the key on the air
// with them, so they wait for the release too.
static void heldRefuses(Rig &r) {
    r.mode(kUsb);
    r.radio.key(true);
    spin(300);
    r.st.setTxEnabled(false);
    r.st.setTxEnabled(true);
    r.st.requestMox(true);
    spin(300);
    CHECK(!r.st.moxActive());
    SAME(r.radio.rfDuring(300), 0);
    REFUSED(kKeyDownText);
    CHECK(!r.st.keyDownAllowed(lyra::engine::txrules::Source::Tci));
    r.mode(kCwu);
    r.st.sendCw("PARIS");
    r.st.cwTypeAhead("PARIS");
    SAME(r.radio.rfDuring(700), 0);
    CHECK(!r.st.cwKeyerBusy());
    r.st.setTxEnabled(false);                         // off and on doesn't get around it
    r.st.setTxEnabled(true);
    SAME(r.radio.rfDuring(500), 0);
    REFUSED(kHeldText);
    r.st.setTxEnabled(false);                         // the reason follows what is in the way
    REFUSED("TX is off. Turn it on to transmit.");
    r.st.setTxInhibit(true);
    REFUSED("TX Inhibit is on. Turn it off to transmit.");
    r.st.setTxInhibit(false);
    REFUSED("TX is off. Turn it on to transmit.");
    r.st.setTxEnabled(true);
    r.radio.key(false);
    spin(500);
    REFUSED("");
    r.st.sendCw("PARIS");
    CHECK(r.radio.rfDuring(700) > 0);
    r.st.abortCw();
    spin(2500);
    r.mode(kUsb);
    r.st.requestMox(true);
    spin(300);
    CHECK(r.st.moxActive());
    CHECK(r.radio.rfDuring(300) > 0);
}

// The line reads high at rest: that alone is no held key, and TX on has to give CW and
// MOX back at once.  (With the key's tip down as well: stuck-held.)
static void stuckBlocked(Rig &r) {
    r.st.setTxEnabled(false);
    spin(1200);
    r.mode(kCwu);
    r.radio.keyByHand(25);
    SAME(r.radio.rfDuring(1000), 0);
    r.radio.key(false);
    spin(kUpMs);
    r.st.setTxEnabled(true);
    REFUSED("");
    CHECK(paBit());
    r.radio.keyByHand(25);
    CHECK(r.radio.rfDuring(500) > 0);
    r.radio.key(false);
    r.st.setTxInhibit(true);
    spin(kUpMs);
    r.st.setTxInhibit(false);
    r.st.sendCw("PARIS");
    CHECK(r.radio.rfDuring(700) > 0);
    r.st.abortCw();
    spin(2500);
    r.mode(kUsb);
    r.st.setTxEnabled(false);
    r.st.setTxEnabled(true);
    r.st.requestMox(true);
    spin(300);
    CHECK(r.st.moxActive());
    CHECK(r.radio.rfDuring(300) > 0);
}

// The operator's own PA switch, through all of it.
static void paSwitchKept(Rig &r) {
    const auto stored = [] {
        QSettings s;
        for (const QString &k : s.allKeys()) if (k.endsWith("tx/paEnabled")) return s.value(k).toBool();
        return false;
    };
    r.mode(kCwu);
    for (const bool pa : {false, true, false}) {
        r.st.setPaEnabled(pa);
        r.st.setTxEnabled(false);
        CHECK(!paBit());
        CHECK(r.st.paEnabled() == pa && stored() == pa);
        SAME(lyra::wire::ApolloFilt, pa ? 0 : 4);
        r.st.setRx1FreqHz(7030000);                    // each of these writes the PA bit
        r.st.setRx1FreqHz(14030000);
        CHECK(!paBit());
        r.st.setPaEnabled(!pa);                       // and the switch itself, meanwhile
        CHECK(!paBit() && r.st.paEnabled() == !pa && stored() == !pa);
        r.st.setPaEnabled(pa);
        r.st.setTxEnabled(true);
        spin(100);
        CHECK(paBit() == pa && r.st.paEnabled() == pa && stored() == pa);
        SAME(lyra::wire::ApolloFilt, pa ? 0 : 4);
        r.radio.key(true);
        CHECK((r.radio.rfDuring(500) > 0) == pa);
        r.radio.key(false);
        spin(500);
    }
}

// What the radio is told before the first status header, and all along after that,
// when the link comes up: with TX off, and with a key held since before it went.
static void reconnect(Rig &r, bool frames = true);
static void blockedReconnect(Rig &r) {
    r.mode(kCwu);
    r.radio.key(true);
    spin(300);
    r.st.setTxEnabled(false);
    spin(200);
    lyra::wire::ApolloTuner = 0x08;                   // whatever was there before
    reconnect(r, false);
    r.st.setRx1FreqHz(14035000);                       // as open() does, it writes the PA bit
    CHECK(!paBit());
    r.radio.frames = true;
    SAME(r.radio.rfDuring(1500), 0);
    r.st.setTxEnabled(true);                          // still held, and never seen low
    REFUSED(kHeldText);
    SAME(r.radio.rfDuring(1500), 0);
    reconnect(r);                                     // again, now while it is waited for
    SAME(r.radio.rfDuring(2000), 0);
    REFUSED(kHeldText);
    r.radio.key(false);
    spin(700);
    CHECK(paBit());
    REFUSED("");
    r.radio.key(true);
    CHECK(r.radio.rfDuring(500) > 0);
    r.radio.key(false);
    spin(500);

    // A line that has stuck since looks the same; TX off and on frees it.
    r.radio.lineStuck = true;
    spin(200);
    r.st.setTxEnabled(false);
    reconnect(r);
    spin(1500);
    r.st.setTxEnabled(true);
    REFUSED(kHeldText);
    r.st.setTxEnabled(false);
    r.st.setTxEnabled(true);
    REFUSED("");
    r.radio.keyByHand(25);
    CHECK(r.radio.rfDuring(500) > 0);
}

// The link is silent: a key that was down still is, as far as anyone knows.
static void blockedSilent(Rig &r) {
    r.mode(kCwu);
    r.radio.key(true);
    spin(300);
    r.st.setTxEnabled(false);
    r.radio.frames = false;
    r.st.setTxEnabled(true);
    spin(3000);
    CHECK(!paBit());
    r.radio.key(false);
    r.radio.frames = true;
    spin(500);
    CHECK(paBit());
}

// TX Inhibit from the settings, with nothing pressed yet in this run.
static void startupInhibit(Rig &r) {
    CHECK(r.st.txInhibit());
    CHECK(!paBit() && r.st.paEnabled());
    r.mode(kCwu);
    r.radio.key(true);
    SAME(r.radio.rfDuring(1000), 0);
    SAME(r.radio.rfSamples, 0);
}

// The other locks hold the KEY jack too, in a mode where the radio's own keyer is
// off as well as in CW.
static void otherLocks(Rig &r) {
    lyra::ui::XvtrSlots xvtrs(&r.st, nullptr);
    const std::string name = caseName;
    const auto slot = [&](bool rxOnly) { xvtrs.setSlot(0, true, "2m", 144e6, 148e6, 116e6, 0, false, rxOnly); };
    slot(false);
    struct Lock { const char *what; double hz; const char *why; std::function<void(bool)> set; };
    const std::vector<Lock> locks = {
        {"convert", 14030000, "A recording is converting to MP4. Wait for it to finish.",
         [&](bool on) { r.st.setConvertLockout(on); }},
        {"RX-only slot", 144300000, "This transverter is set to receive only.", slot},
        {"11 m", 27100000, "11 m is receive only.", [&](bool on) { r.st.setElevenRxOnly(on); }},
        {"replay", 14030000, "", [&](bool on) { if (on) CHECK(r.st.beginBandReplay()); else r.st.endBandReplay(); }},
    };
    int told = 0;
    QObject::connect(&r.st, &HL2Stream::bandReplayRefused, &r.st, [&](bool keying) { if (keying) ++told; });
    for (const auto &lock : locks) {
        for (const int mode : {kUsb, kCwu}) {
            const std::string in = name + ", " + lock.what + ", mode " + std::to_string(mode);
            caseName = in.c_str();
            r.mode(mode);
            r.st.setRx1FreqHz(quint32(lock.hz));
            spin(300);
            told = 0;
            lock.set(true);
            CHECK(!paBit());
            r.radio.key(true);
            SAME(r.radio.rfDuring(700), 0);
            REFUSED(lock.why);
            CHECK((told == 1) == (std::string(lock.what) == "replay"));
            lock.set(false);
            REFUSED(kHeldText);
            SAME(r.radio.rfDuring(500), 0);
            r.radio.key(false);
            spin(500);
            CHECK(paBit());
            REFUSED("");
            r.radio.key(true);
            CHECK(r.radio.rfDuring(300) > 0);
            r.radio.key(false);
            spin(2500);
        }
    }
    caseName = "other-locks, tuning off 11 m";
    // Tuning away from 11 m gives TX back as well.
    r.st.setElevenRxOnly(true);
    r.st.setRx1FreqHz(27100000);
    CHECK(!paBit());
    r.st.requestMox(true);
    REFUSED("11 m is receive only.");
    r.st.setRx1FreqHz(14030000);
    CHECK(paBit());
    REFUSED("");
    r.st.setXvtrSlots(nullptr);
}

// Blocked in the first moments of a key-down, before MOX is on the wire: no RF,
// and Tune isn't left armed for the next MOX.
static void blockedEarly(Rig &r) {
    r.mode(kUsb);
    for (const By by : {By::TxOff, By::Inhibit}) {
        const Block block{r, by};
        r.st.setTuneEnabled(true);
        r.st.requestMox(true);
        block(true);
        SAME(r.radio.rfDuring(500), 0);
        CHECK(!r.st.moxActive() && !r.st.keyIntentOrMox());
        CHECK(!r.st.tuneEnabled());
        block(false);
        SAME(r.radio.rfDuring(500), 0);
        CHECK(!r.st.moxActive());
        r.st.requestMox(true);
        spin(300);
        CHECK(r.st.moxActive() && r.radio.rfDuring(300) > 0);
        block(true);                                  // and in full transmit
        spin(300);
        CHECK(!r.st.moxActive() && !paBit());
        block(false);
        CHECK(paBit());
    }
}

// Protocol 2 has no hold: there every key goes through MOX, and the gate is enough.
static void p2Blocked(Rig &r) {
    r.radio.tick.stop();
    r.st.setP2DrivePath(true);
    r.st.setP2CwHost(true);
    for (const int mode : {kUsb, kCwu}) {
        for (const By by : {By::TxOff, By::Inhibit}) {
            const Block block{r, by};
            r.mode(mode);
            block(true);
            CHECK(paBit());                           // not this radio's
            r.st.requestMoxFromHwPtt(true);           // the radio's PTT, as its reader sends it
            spin(200);
            CHECK(!r.st.moxActive());
            REFUSED(block.why());
            r.st.requestMoxFromHwPtt(false);
            r.st.sendCw("PARIS");
            r.st.cwQueueMessage("TU ", "N0CALL", "");
            r.st.cwTypeAhead("E");
            spin(300);
            CHECK(!r.st.moxActive() && !r.st.cwKeyerBusy());
            block(false);
            REFUSED("");
            r.st.requestMoxFromHwPtt(true);
            spin(200);
            CHECK(r.st.moxActive());
            block(true);                              // while it is pressed
            spin(300);
            CHECK(!r.st.moxActive());
            block(false);
            spin(300);
            CHECK(!r.st.moxActive());
            r.st.requestMoxFromHwPtt(false);
            spin(100);
        }
    }
    r.st.setTxEnabled(false);                         // back on an HL2 the hold is due
    r.st.setP2CwHost(false);
    r.st.setP2DrivePath(false);
    CHECK(!paBit());
}

// ---- After a trip ---------------------------------------------------------

constexpr int kCwl = 3;
static bool tripped(Rig &r) { return !r.st.swrProtectReason().isEmpty(); }

// Bad SWR on the paddle until the protection cuts.
static void trip(Rig &r) {
    r.mode(kCwu);
    r.radio.swr = 10.0;
    r.radio.keyByHand(25);
    QElapsedTimer t; t.start();
    while (!tripped(r) && t.elapsed() < 5000) spin(10);
    CHECK(tripped(r));
    spin(300);
    SAME(r.radio.rfDuring(1000), 0);
}

static void liftAfterQuiet(Rig &r) {
    trip(r);
    r.radio.key(false);
    r.radio.swr = 1.2;
    spin(1000);                                       // too soon: the same sending
    r.radio.keyByHand(25);
    SAME(r.radio.rfDuring(1000), 0);
    CHECK(tripped(r));
    r.radio.key(false);
    spin(2500);
    CHECK(tripped(r));                                // still says why it stopped
    r.radio.keyByHand(25);
    CHECK(r.radio.rfDuring(1000) > 0);
    CHECK(!tripped(r));
    CHECK(r.radio.rfDuring(2000) > 0);
}

static void sendAgain(Rig &r) {
    badSwr(r, true, 25);
    r.radio.swr = 1.2;
    sendText(r, 25);
    CHECK(r.radio.rfDuring(1000) > 0);
    CHECK(!tripped(r));
    CHECK(r.radio.rfDuring(1500) > 0);
}

// The line never reads low, so only the operator can say that keying stopped.
// (In the stuck-* cases it is stuck from the start.)
static void stuckLine(Rig &r) {
    trip(r);
    r.radio.key(false);
    r.radio.swr = 1.2;
    spin(3000);
    r.radio.keyByHand(25);
    SAME(r.radio.rfDuring(1000), 0);
    r.radio.key(false);
    spin(kUpMs);
    r.mode(kCwl);
    spin(100);
    r.radio.keyByHand(25);
    CHECK(r.radio.rfDuring(1000) > 0);
    CHECK(!tripped(r));

    // The TX switch does it too.
    r.radio.key(false);
    spin(2500);
    trip(r);
    r.radio.key(false);
    r.radio.swr = 1.2;
    spin(kUpMs);
    r.st.setTxEnabled(false);
    r.st.setTxEnabled(true);
    spin(100);
    r.radio.keyByHand(25);
    CHECK(r.radio.rfDuring(1000) > 0);
}

static void settingsKept(Rig &r) {
    const auto stored = [] {
        QSettings s;
        for (const QString &k : s.allKeys()) if (k.endsWith("tx/paEnabled")) return s.value(k).toBool();
        return false;
    };
    CHECK(paBit() && stored());
    r.radio.relayMoves = 0;
    trip(r);
    CHECK(!paBit());
    r.st.setRx1FreqHz(14035000);                       // each of these writes the PA bit
    r.st.setRx1FreqHz(7030000);
    spin(100);
    CHECK(!paBit());
    CHECK(r.st.paEnabled() && stored());
    r.radio.key(false);
    spin(2500);
    CHECK(paBit());
    SAME(r.radio.relayMoves, 0);                      // no hot-switching
}

static void moxAfterTrip(Rig &r) {
    trip(r);
    r.radio.key(false);
    r.radio.swr = 1.2;
    r.mode(kUsb);
    spin(kUpMs);
    r.st.requestMox(true);
    spin(300);
    CHECK(r.st.moxActive());
    CHECK(r.radio.rfDuring(500) > 0);
    CHECK(!tripped(r));
    r.st.requestMox(false);
    spin(2500);

    // With the key still down no MOX: it would be the key's carrier.
    trip(r);
    r.radio.key(true);
    r.radio.swr = 1.2;
    r.mode(kUsb);
    SAME(r.radio.rfDuring(300), 0);
    r.st.requestMox(true);
    SAME(r.radio.rfDuring(800), 0);
    CHECK(!r.st.moxActive());
    REFUSED(kKeyDownText);
    r.st.requestMox(false);
    r.radio.key(false);
    spin(400);
    REFUSED("");
    r.st.requestMox(true);
    spin(300);
    CHECK(r.st.moxActive() && r.radio.rfDuring(300) > 0);
}

// ---- Queued messages, as the contest keys send them -----------------------

static void queueTen(Rig &r, int wpm) {
    r.st.setCwKeyerSpeedWpm(wpm);
    for (int i = 0; i < 10; ++i) r.st.cwQueueMessage("CQ TEST ", "N0CALL", " ");
}

// The first of ten messages stops all ten, also one that is queued and text that
// is typed as the stop comes.  Then a new message, and the paddle, work again.
static void queueSwr(Rig &r) {
    r.mode(kCwu);
    r.radio.swr = 10.0;
    const auto c = QObject::connect(&r.st, &HL2Stream::swrProtectCut, &r.st, [&r] {
        r.st.cwQueueMessage("LATE ", "N0CALL", "");
        r.st.cwTypeAhead("LATE");
        r.st.sendCw("LATE");
    });
    queueTen(r, 25);
    r.st.cwTypeAhead("PARIS");
    const double from = r.radio.ms;
    while (!tripped(r) && r.radio.ms - from < 3000) spin(5);
    CHECK(tripped(r) && r.radio.rfSamples > 0);
    r.st.cwQueueMessage("LATE ", "N0CALL", "");       // and one just after it
    spin(200);
    CHECK(!r.st.cwKeyerBusy());
    r.radio.swr = 1.2;
    SAME(r.radio.rfDuring(3500), 0);                  // past where the stop lifts
    CHECK(paBit() || r.radio.lineStuck);
    CHECK(!r.st.cwKeyerBusy());
    QObject::disconnect(c);

    r.st.cwQueueMessage("TU ", "N0CALL", "");
    CHECK(r.radio.rfDuring(1000) > 0);
    CHECK(!tripped(r));
    r.st.abortCw();
    spin(500);
    r.radio.keyByHand(25);
    CHECK(r.radio.rfDuring(1000) > 0);
}

// Ten messages are one sending: its limit comes once, on time, and ends them all.
static void queueLimit(Rig &r) {
    timeoutSecOf(r.st) = kLimitSec;
    r.mode(kCwu);
    r.st.setCwKeyerSpeedWpm(40);                      // each 0.6 s, far under the limit
    QElapsedTimer t; t.start();
    for (int i = 0; i < 10; ++i) r.st.cwQueueMessage("TU ", "", "");
    expectTimeout(r, t);
    CHECK(!r.st.cwKeyerBusy());
    spin(1000);
    SAME(r.timeouts, 1);
}

// The keyer holds the transmitter between messages (TCI's terminal mode): longer
// than the quiet time, and still the same sending.
static void queuePause(Rig &r) {
    timeoutSecOf(r.st) = 6;
    r.mode(kCwu);
    r.st.setCwKeyerSpeedWpm(40);
    r.st.setCwTerminal(true);
    QElapsedTimer t; t.start();
    r.st.cwQueueMessage("", "E", "");
    spin(2700);
    CHECK(r.st.cwKeyerBusy());
    r.st.cwQueueMessage("", "E", "");
    while (!r.timeouts && t.elapsed() < 9000) spin(10);
    SAME(r.timeouts, 1);
    CHECK(t.elapsed() >= 5700 && t.elapsed() < 7500);   // from the first, not the second
    r.st.setCwTerminal(false);
}

// The longest gaps there are: words at the slowest speed, by the keyer (set to
// 1 wpm it sends at 5) and by hand at 5.
static void slowest(Rig &r, bool text) {
    timeoutSecOf(r.st) = 6;
    r.mode(kCwu);
    QElapsedTimer t; t.start();
    if (text) {
        r.st.setCwKeyerSpeedWpm(1);
        r.st.sendCw("E E E E E E E E");
    } else {
        r.radio.pattern = {{240, true}, {7 * 240, false}};
        r.radio.patternMs = r.radio.ms;
    }
    while (!r.timeouts && t.elapsed() < 9000) spin(10);
    std::printf("info: waited %lld ms\n", (long long)t.elapsed());
    SAME(r.timeouts, 1);
    CHECK(t.elapsed() >= 5700 && t.elapsed() < 7500);
}

// Calls with 2.5 s of listening in between don't add up, also with the longest
// CW hang, which keeps the key line high for a second of it.
static void contestGaps(Rig &r) {
    timeoutSecOf(r.st) = 4;
    r.st.setCwHangDelayMs(1000);
    r.radio.hangMs = 1000;
    r.st.setCwKeyerSpeedWpm(40);
    r.mode(kCwu);
    for (int i = 0; i < 5; ++i) {
        r.st.cwQueueMessage("TU", "", "");
        CHECK(r.radio.rfDuring(200) > 0);
        QElapsedTimer t; t.start();
        while (r.st.cwKeyerBusy() && t.elapsed() < 5000) spin(5);
        spin(2500);
    }
    SAME(r.timeouts, 0);
    // With less than the quiet time in between they do: one over.
    for (int i = 0; i < 6 && !r.timeouts; ++i) {
        r.st.cwQueueMessage("TU", "", "");
        QElapsedTimer t; t.start();
        while (r.st.cwKeyerBusy() && t.elapsed() < 5000) spin(5);
        spin(1000);
    }
    SAME(r.timeouts, 1);
}

// Whenever the console says that CW is keying, the time limit runs.  (That can be
// up to one look of the watch before it.)
static void overStart(Rig &r) {
    int ups = 0;
    QObject::connect(&r.st, &HL2Stream::cwKeyingActiveChanged, &r.st, [&](bool on) {
        if (!on) return;
        ++ups;
        QTimer::singleShot(50, &r.st, [&r] { CHECK(limitOf(r.st)->isActive()); });
    });
    r.mode(kCwu);
    CHECK(!limitOf(r.st)->isActive());
    r.st.cwQueueMessage("", "E", "");
    CHECK(limitOf(r.st)->isActive());                 // from the request on
    spin(3500);
    CHECK(!limitOf(r.st)->isActive());
    r.st.cwTypeAhead("E");
    spin(3500);
    r.radio.keyByHand(25);
    spin(1000);
    CHECK(limitOf(r.st)->isActive());
    r.radio.key(false);
    spin(3500);
    CHECK(!limitOf(r.st)->isActive());
    CHECK(ups >= 3);
    const int inCw = ups;
    // The signal says nothing outside CW; the KEY jack keys there too.
    r.mode(kUsb);
    r.radio.key(true);
    spin(500);
    CHECK(limitOf(r.st)->isActive());
    SAME(ups, inCw);
    r.radio.key(false);
    spin(3500);
    CHECK(!limitOf(r.st)->isActive());
}

// ---- What the operator is told --------------------------------------------

#define SHOWS(want) do { ++checks; if (r.st.cwStopText() != QLatin1String(want)) { \
    std::printf("FAIL [%s] line %d  text '%s'\n", caseName, __LINE__, \
                r.st.cwStopText().toUtf8().constData()); ++failures; } } while (0)

static const char *const kStuckText =
    "CW is stopped and the key still reads as pressed. Release it or check its cable.";

static void textSwr(Rig &r) {
    std::vector<QString> told;
    QObject::connect(&r.st, &HL2Stream::cwStopTextChanged, &r.st, [&told](const QString &s) { told.push_back(s); });
    SHOWS("");
    trip(r);
    const QString light = r.st.swrProtectReason();    // the light's own stays short
    CHECK(light.startsWith("SWR ") && light.endsWith(":1") && light.size() < 12);
    const QByteArray want = ("Stopped: " + light + ". Check the antenna, then key again.").toUtf8();
    SHOWS(want.constData());
    r.radio.key(true);                                // still held, and a message sent
    r.st.cwQueueMessage("TU ", "N0CALL", "");
    SHOWS(want.constData());                           // too soon to blame the key
    spin(2500);
    r.st.cwQueueMessage("TU ", "N0CALL", "");
    SHOWS(kStuckText);
    r.radio.key(false);
    spin(2500);
    SHOWS("");
    CHECK(r.st.swrProtectReason() == light);
    SAME(told.size(), 3);
}

static void textLimit(Rig &r) {
    timeoutSecOf(r.st) = kLimitSec;
    r.mode(kCwu);
    QElapsedTimer t; t.start();
    r.radio.key(true);
    expectTimeout(r, t);
    SHOWS("Stopped: transmit time limit reached. Release the key, then key again.");
    r.radio.key(false);
    spin(2500);
    SHOWS("");
    r.st.cwQueueMessage("TU ", "N0CALL", "");
    CHECK(r.radio.rfDuring(500) > 0);
    SHOWS("");
}

// A stop's text stays while its key is held, MOX refused over it included, and goes
// as MOX is let by.
static void textMox(Rig &r) {
    trip(r);
    const QByteArray why = r.st.cwStopText().toUtf8();
    CHECK(why.startsWith("Stopped: SWR "));
    r.radio.key(true);
    r.radio.swr = 1.2;
    r.mode(kUsb);
    SHOWS(why.constData());
    r.st.requestMox(true);
    SHOWS(why.constData());
    REFUSED(kKeyDownText);
    spin(300);
    CHECK(!r.st.moxActive() && !paBit());
    SHOWS(why.constData());
    r.st.requestMox(false);
    r.radio.key(false);
    spin(400);
    REFUSED("");
    SHOWS(why.constData());                           // the key's own 2 s go on
    r.st.requestMox(true);
    SHOWS("");
    spin(300);
    CHECK(r.st.moxActive() && r.radio.rfDuring(300) > 0);
    r.st.requestMox(false);
    spin(300);
    CHECK(!r.st.moxActive() && paBit());
    SHOWS("");
}

// Where the line can't show that the key is up, keying again does nothing: the
// text names what does.
static void stuckText(Rig &r) {
    const auto txOffOn = [&] {
        r.radio.key(false);
        r.radio.swr = 1.2;
        spin(300);
        r.st.setTxEnabled(false);
        r.st.setTxEnabled(true);
        SHOWS("");
        r.radio.keyByHand(25);
        CHECK(r.radio.rfDuring(500) > 0);
        r.radio.key(false);
        spin(2500);
    };
    trip(r);
    SHOWS(("Stopped: " + r.st.swrProtectReason() + ". Check the antenna, then turn TX off and on.")
             .toUtf8().constData());
    txOffOn();
    timeoutSecOf(r.st) = kLimitSec;
    r.radio.key(true);
    QElapsedTimer t; t.start();
    expectTimeout(r, t);
    SHOWS("Stopped: transmit time limit reached. Turn TX off and on to key again.");
    txOffOn();
}

// Voice on such a unit, with no key anywhere: the stop is only on suspicion, and
// the next MOX has to work at once.
static void stuckVoice(Rig &r) {
    r.mode(kUsb);
    spin(200);
    for (int i = 0; i < 3; ++i) {
        r.radio.swr = 10.0;
        r.st.requestMox(true);
        QElapsedTimer t; t.start();
        while (!tripped(r) && t.elapsed() < 5000) spin(5);
        CHECK(tripped(r) && r.radio.rfSamples > 0);
        while (r.st.moxActive() && t.elapsed() < 6000) spin(1);
        CHECK(!r.st.moxActive());
        r.radio.swr = 1.2;
        r.st.requestMox(true);
        CHECK(paBit() && !r.st.cwStopText().startsWith("Stopped"));
        spin(100);
        CHECK(r.st.moxActive() && !tripped(r));
        CHECK(r.radio.rfDuring(500) > 0);
        r.st.requestMox(false);
        spin(300);
        CHECK(paBit());                               // and nothing is left of it
        SHOWS("");
    }
}

// The keyer is free again when its text ends, not when the over does.
static void busyEnd(Rig &r) {
    r.mode(kCwu);
    r.st.setCwKeyerSpeedWpm(25);
    for (int i = 0; i < 2; ++i) {
        if (i) r.st.cwQueueMessage("", "PARIS", ""); else r.st.sendCw("PARIS");
        QElapsedTimer t; t.start();
        while (!r.st.cwKeyerBusy() && t.elapsed() < 1000) spin(1);
        CHECK(r.st.cwKeyerBusy());
        double lastRf = r.radio.ms;
        while (r.st.cwKeyerBusy() && t.elapsed() < 6000) { spin(1); if (r.radio.rf) lastRf = r.radio.ms; }
        std::printf("info: free %.0f ms after the last element\n", r.radio.ms - lastRf);
        CHECK(t.elapsed() > 1500);                    // PARIS takes 2.1 s
        CHECK(r.radio.ms - lastRf < 500);             // typed-ahead text waits 3 dits more
        CHECK(limitOf(r.st)->isActive());             // the over goes on for its 2 s
        spin(1000);
        CHECK(!r.st.cwKeyerBusy() && limitOf(r.st)->isActive());
        spin(2000);
        CHECK(!limitOf(r.st)->isActive());
    }
}

// ---- Text cut short -------------------------------------------------------

// Text is on the air.
static void textRunning(Rig &r) {
    sendText(r, 25);
    CHECK(r.radio.rfDuring(700) > 0);
    CHECK(r.st.cwKeyerBusy());
}

// The rest of it is gone, and nothing is left over: no over, no hold.
static void textGone(Rig &r) {
    spin(300);
    CHECK(!r.st.cwKeyerBusy() && !r.st.cwKeyingActive());
    SAME(lyra::wire::prn->tx[0].cwx_ptt, 0);
    spin(2300);
    CHECK(!limitOf(r.st)->isActive() && paBit());
    SAME(r.timeouts, 0);
}

// Leaving CW with text going out: the rest must not wait for CW to come back.
static void leaveCw(Rig &r) {
    r.mode(kCwu);
    textRunning(r);
    r.mode(kCwl);                                     // still CW: it goes on
    CHECK(r.radio.rfDuring(700) > 0);
    CHECK(r.st.cwKeyerBusy());
    r.mode(kUsb);
    spin(100);
    SAME(r.radio.rfDuring(500), 0);
    r.mode(kCwu);
    SAME(r.radio.rfDuring(1500), 0);
    textGone(r);

    // Typed ahead, and queued just before.
    r.st.cwTypeAhead("PARIS PARIS PARIS PARIS");
    CHECK(r.radio.rfDuring(700) > 0);
    r.st.cwQueueMessage("CQ TEST ", "N0CALL", "");
    r.mode(kUsb);
    spin(200);
    r.mode(kCwu);
    SAME(r.radio.rfDuring(1500), 0);
    textGone(r);

    textRunning(r);                                   // new text is all right
    r.st.abortCw();
}

// The same after a stop: neither the stop nor its text outlives the key.
static void leaveCwStopped(Rig &r) {
    trip(r);
    r.mode(kUsb);                                     // the paddle goes on
    CHECK(!paBit() && !r.st.cwStopText().isEmpty());
    SAME(r.radio.rfDuring(500), 0);
    r.radio.key(false);
    r.radio.swr = 1.2;
    spin(2500);
    CHECK(paBit());
    SHOWS("");
    r.mode(kCwu);
    r.radio.keyByHand(25);
    CHECK(r.radio.rfDuring(500) > 0);
    CHECK(!tripped(r));
}

// 11 m made receive only with text going out there.
static void elevenText(Rig &r) {
    r.st.setRx1FreqHz(27100000);
    r.mode(kCwu);
    textRunning(r);
    r.st.setElevenRxOnly(true);
    spin(100);
    SAME(r.radio.rfDuring(500), 0);
    r.st.setElevenRxOnly(false);
    SAME(r.radio.rfDuring(1500), 0);
    textGone(r);
    textRunning(r);
    r.st.abortCw();
    spin(2500);

    // And tuned to by the dial, with the text going out and with the key down.  (A
    // jump is refused while transmitting.)
    r.st.setElevenRxOnly(true);
    r.st.setRx1FreqHz(26950000);
    r.mode(kCwu);
    textRunning(r);
    r.st.setRx1FreqHz(26956000);
    CHECK(r.st.txBlockedOnEleven() && !paBit());
    spin(100);
    SAME(r.radio.rfDuring(500), 0);
    r.st.setRx1FreqHz(26950000);
    SAME(r.radio.rfDuring(1500), 0);
    textGone(r);
    r.radio.key(true);
    CHECK(r.radio.rfDuring(300) > 0);
    r.st.setRx1FreqHz(26956000);
    CHECK(r.st.txBlockedOnEleven() && !paBit());
    spin(100);
    SAME(r.radio.rfDuring(500), 0);
    r.st.setRx1FreqHz(26950000);                      // back with it still down
    SAME(r.radio.rfDuring(500), 0);
    r.radio.key(false);
    spin(500);
    textRunning(r);
    r.st.abortCw();
}

// Protocol 2, where text raises MOX and keys a carrier of the host's.
static void p2Text(Rig &r) {
    r.radio.tick.stop();                              // it is the other radio's
    int tone = -1;
    HL2Stream::TxControl tx;
    tx.setCwCarrier = [&tone](int t) { tone = t; };
    r.st.registerTxControl(tx);
    r.st.setP2CwHost(true);
    r.mode(kCwu);
    spin(100);
    const auto running = [&] {
        sendText(r, 25);
        spin(500);
        CHECK(r.st.moxActive() && r.st.cwKeyerBusy() && tone >= 0);
    };
    const auto gone = [&](int ms) {
        spin(300);
        CHECK(!r.st.moxActive() && !r.st.cwKeyerBusy());
        SAME(tone, -1);
        spin(ms);
        CHECK(!r.st.moxActive() && !r.st.cwKeyerBusy());
        SAME(tone, -1);
    };
    running();                                        // MOX is the text's own
    r.st.requestMox(false);
    gone(1500);

    r.st.requestMox(true);                            // and here the operator's
    spin(200);
    running();
    r.st.requestMox(false);
    gone(1500);

    running();                                        // leaving CW
    r.mode(kUsb);
    gone(500);
    r.mode(kCwu);
    gone(1000);

    // The end of one message is not MOX off: the next one goes out whole.
    r.st.setCwKeyerSpeedWpm(40);
    for (int i = 0; i < 20; ++i) {
        r.st.sendCw("E");
        QElapsedTimer t; t.start();
        while (!r.st.cwKeyerBusy() && t.elapsed() < 1000) spin(1);
        while (r.st.cwKeyerBusy() && t.elapsed() < 2000) spin(1);
        spin(i * 3);
        r.st.sendCw("PARIS");
        t.start();
        while (!r.st.cwKeyerBusy() && t.elapsed() < 1000) spin(1);
        spin(300);
        CHECK(r.st.moxActive() && r.st.cwKeyerBusy());
        while (r.st.cwKeyerBusy() && t.elapsed() < 5000) spin(1);
        CHECK(t.elapsed() > 1000);                    // PARIS takes 1.3 s
        spin(100);
    }

    timeoutSecOf(r.st) = kLimitSec;                   // the time limit takes MOX away
    running();
    QElapsedTimer t; t.start();
    while (!r.timeouts && t.elapsed() < (kLimitSec + 3) * 1000) spin(5);
    SAME(r.timeouts, 1);
    gone(1500);
    SAME(r.timeouts, 1);
    timeoutSecOf(r.st) = 600;

    running();                                        // the link closes
    r.st.setP2CwHost(false);
    gone(500);
    r.st.setP2CwHost(true);
    gone(1000);
}

// MOX refused as a text begins, on Protocol 2: the text ends there, instead of
// playing on unheard, and the next one is whole.  In terminal mode one run takes in
// all that is typed for 30 s.  The gates before this one are held open.
static void p2Refused(Rig &r) {
    r.radio.tick.stop();
    int tone = -1;
    HL2Stream::TxControl tx;
    tx.setCwCarrier = [&tone](int t) { tone = t; };
    r.st.registerTxControl(tx);
    r.st.setP2CwHost(true);
    r.mode(kCwu);
    r.st.setCwKeyerSpeedWpm(25);
    r.st.sendCw("E");                                 // makes the keyer
    spin(1500);
    const auto open = QObject::connect(&r.st, &HL2Stream::keyRefusedTextChanged, &r.st,
                                       [&r] { mayKeyOf(r.st) = true; });
    for (const bool terminal : {false, true}) {
        r.st.setCwTerminal(terminal);
        r.st.setTxEnabled(false);
        mayKeyOf(r.st) = true;
        keyerOf(r.st)->queueMessage("CQ TEST ", "N0CALL", "", 25);
        spin(400);
        CHECK(!r.st.moxActive() && !r.st.cwKeyerBusy());
        SAME(tone, -1);
        r.st.setTxEnabled(true);
        spin(300);
        CHECK(!r.st.moxActive() && !r.st.cwKeyerBusy());
        r.st.cwTypeAhead("PARIS");
        spin(500);
        CHECK(r.st.moxActive() && r.st.cwKeyerBusy() && tone >= 0);
        r.st.abortCw();
        spin(500);
        CHECK(!r.st.moxActive());
    }
    QObject::disconnect(open);
}

// ---- Fold -----------------------------------------------------------------

static void fold(Rig &r, bool floor) {
    r.st.setTxDriveLevel(255);
    r.st.setFoldMinDrivePct(10);
    r.st.setSwrProtectAction(1);
    const int full = r.st.txWireDriveByte();
    int acts = 0;
    QObject::connect(&r.st, &HL2Stream::swrProtectCut, &r.st, [&] {
        ++acts;
        if (!floor) r.radio.swr = 1.2;                // one step was enough
    });
    r.mode(kCwu);
    r.radio.swr = 10.0;
    r.radio.keyByHand(25);
    spin(floor ? 6000 : 2000);
    std::printf("info: fold acted %d time(s), drive byte %d of %d\n", acts, r.st.txWireDriveByte(), full);
    CHECK(tripped(r));
    CHECK(r.st.txWireDriveByte() < full);
    if (floor) {                                      // still bad there: cut
        CHECK(acts > 2);
        SAME(r.radio.rfDuring(1000), 0);
        r.radio.swr = 1.2;
    } else {
        SAME(acts, 1);
        CHECK(r.radio.rfDuring(1000) > 0);            // on the air with less power
    }
    r.radio.key(false);
    spin(2500);
    r.radio.keyByHand(25);
    CHECK(r.radio.rfDuring(1000) > 0);
    SAME(r.st.txWireDriveByte(), full);
    CHECK(!tripped(r));
}

// ---- The time limit, more -------------------------------------------------

static void limitAcrossOvers(Rig &r) {
    timeoutSecOf(r.st) = kLimitSec;
    r.mode(kCwu);
    for (int i = 0; i < 4; ++i) {
        r.radio.keyByHand(25);
        CHECK(r.radio.rfDuring(700) > 0);
        r.radio.key(false);
        spin(3000);
    }
    SAME(r.timeouts, 0);
}

static void limitBypassed(Rig &r) {
    timeoutSecOf(r.st) = kLimitSec;
    r.st.setTxTimeoutBypass(true);
    r.mode(kCwu);
    r.radio.key(true);
    spin((kLimitSec + 2) * 1000);
    SAME(r.timeouts, 0);
    CHECK(r.radio.rfDuring(300) > 0);
    r.st.setTxTimeoutBypass(false);                   // a full limit from here
    QElapsedTimer t; t.start();
    expectTimeout(r, t);
}

// ---- False trips ----------------------------------------------------------

static void edgeGlitches(Rig &r, int wpm) {
    r.radio.edge = Radio::Edge::LooksBad;
    goodSwr(r, false, wpm);
}

// Dits only, which leave the least to go by, with one thing made hard: the main
// thread looks only every `n` ms ("slow"), the frames arrive `n` ms at a time
// ("burst"), or the sample rate is `n` kHz ("rate").  "swr" has to trip, "dits",
// a good antenna with false edges, must not.
static bool hardDits(Rig &r, const std::string &how, int n, const std::string &what, int wpm) {
    if (what != "swr" && what != "dits") return false;
    if (how == "slow") watchOf(r.st).setInterval(n);
    else if (how == "burst") r.radio.bunches(n);
    else if (how == "rate") rateBitsOf(r.st) = n == 48 ? 0 : n == 96 ? 1 : n == 192 ? 2 : 3;
    else return false;
    r.radio.ditsOnly = true;
    if (what == "swr") badSwr(r, false, wpm); else edgeGlitches(r, wpm);
    return true;
}

// The other way round: a bad antenna that looks good at both edges.
static void edgesLookGood(Rig &r, int wpm) {
    r.radio.edge = Radio::Edge::LooksGood;
    badSwr(r, false, wpm);
}

// The same at one edge, from two readings that aren't of the same moment.
static void lateReading(Rig &r, Radio::Late late, int wpm) {
    r.radio.late = late;
    badSwr(r, false, wpm);
}

// MOX on in CW with the key also down: unkeying alone leaves the key's RF.
static void moxAndKey(Rig &r) {
    r.mode(kCwu);
    spin(100);
    r.radio.swr = 10.0;
    r.st.requestMox(true);
    spin(10);
    r.radio.key(true);
    QElapsedTimer t; t.start();
    while (!tripped(r) && t.elapsed() < 5000) spin(5);
    CHECK(tripped(r) && r.radio.rfSamples > 0);
    spin(200);                                        // the unkey sequence
    SAME(r.radio.rfDuring(1500), 0);
    CHECK(!r.st.moxActive() && tripped(r));
}

// The paddle under MOX: none of its elements is as long as the dwell.
static void moxAndPaddle(Rig &r) {
    r.mode(kCwu);
    spin(100);
    r.radio.swr = 10.0;
    r.st.requestMox(true);
    QElapsedTimer t; t.start();
    while (!r.st.moxActive() && t.elapsed() < 1000) spin(5);
    CHECK(r.st.moxActive());
    r.radio.keyByHand(25);
    t.start();
    while (!tripped(r) && t.elapsed() < 5000) spin(5);
    std::printf("info: waited %lld ms\n", (long long)t.elapsed());
    CHECK(tripped(r) && r.radio.rfSamples > 0);
    spin(200);                                        // the unkey sequence
    SAME(r.radio.rfDuring(1500), 0);
    CHECK(!r.st.moxActive() && tripped(r));
}

// The line can't say that a key is down, so the key that outlasts MOX is stopped
// on suspicion; and whatever the operator does next allows CW again at once.
static void stuckMoxKey(Rig &r) {
    moxAndKey(r);
    CHECK(!paBit());
    r.radio.key(false);
    r.radio.swr = 1.2;
    spin(kUpMs);
    CHECK(!paBit());                                  // only the operator lifts it
    r.st.requestMox(true);
    spin(300);
    CHECK(r.st.moxActive() && paBit() && !tripped(r));
    r.st.requestMox(false);
    spin(500);
    CHECK(!r.st.moxActive() && paBit());
    r.radio.keyByHand(25);
    CHECK(r.radio.rfDuring(500) > 0);
    r.radio.key(false);
    spin(2500);

    moxAndKey(r);
    r.radio.key(false);
    r.radio.swr = 1.2;
    spin(kUpMs);
    r.mode(kCwl);
    CHECK(paBit());
    r.radio.keyByHand(25);
    CHECK(r.radio.rfDuring(500) > 0);
}

static void stuckTimeout(Rig &r) {
    timeoutSecOf(r.st) = kLimitSec;
    r.mode(kUsb);
    QElapsedTimer t; t.start();
    r.st.requestMox(true);
    spin(500);
    r.radio.key(true);
    expectTimeout(r, t);
    CHECK(!r.st.moxActive() && !paBit());
    r.radio.key(false);
    spin(kUpMs);
    r.st.requestMox(true);
    spin(300);
    CHECK(r.st.moxActive());
    CHECK(r.radio.rfDuring(500) > 0);
    r.st.requestMox(false);
    spin(500);
    CHECK(!r.st.moxActive() && paBit());              // nothing is left of the stop
}

// One low header isn't trust: with it the stuck line would read as a held key,
// and a mode change wouldn't lift the stop.
static void stuckGlitch(Rig &r) {
    trip(r);
    r.radio.key(false);
    r.radio.swr = 1.2;
    r.radio.lineStuck = false;
    r.radio.run(5);
    r.radio.lineStuck = true;
    spin(2500);
    CHECK(!paBit());                                  // nor is the key up for 2 s
    r.mode(kCwl);
    CHECK(paBit());
    r.radio.keyByHand(25);
    CHECK(r.radio.rfDuring(500) > 0);

    // Low for good is: then the stop lifts by itself.
    r.radio.key(false);
    spin(2500);
    trip(r);
    r.radio.key(false);
    r.radio.lineStuck = false;
    spin(3500);
    CHECK(paBit());
}

// The watts cap at its fold floor under MOX in CW: the key must not go on after it.
static void wattsKey(Rig &r) {
    r.st.setTxDriveLevel(255);
    r.st.setFoldMinDrivePct(10);
    r.st.setMaxOutputW(1.0);                          // the radio makes 3 W at any drive
    r.st.setCapArmed(true);
    r.mode(kCwu);
    spin(100);
    r.st.requestMox(true);
    spin(300);
    CHECK(r.st.moxActive());
    r.radio.key(true);
    QElapsedTimer t; t.start();
    while (r.st.moxActive() && t.elapsed() < 10000) spin(5);
    std::printf("info: waited %lld ms, reason '%s'\n", (long long)t.elapsed(),
                r.st.swrProtectReason().toUtf8().constData());
    CHECK(!r.st.moxActive() && r.st.swrProtectReason().startsWith("PWR"));
    CHECK(r.radio.rfSamples > 0);
    spin(200);
    SAME(r.radio.rfDuring(1500), 0);
    const bool stuck = r.radio.lineStuck;
    SHOWS(("Stopped: " + r.st.swrProtectReason().mid(4) + " is over your Max cap. Lower the drive, then "
          + (stuck ? "turn TX off and on." : "key again.")).toUtf8().constData());
    r.radio.key(false);
    spin(2500);
    if (stuck) {
        CHECK(!paBit());
        r.st.setTxEnabled(false);
        r.st.setTxEnabled(true);
    }
    CHECK(paBit());
    SHOWS("");
}

// A message queued under MOX as the limit comes, before the keyer has begun on
// it: not busy yet, and still it mustn't go out after the unkey.
static void moxQueue(Rig &r) {
    timeoutSecOf(r.st) = kLimitSec;
    r.mode(kCwu);
    spin(100);
    r.st.requestMox(true);
    QElapsedTimer t; t.start();
    while (!r.st.moxActive() && t.elapsed() < 1000) spin(5);
    r.st.cwQueueMessage("", "E", "");                 // makes the keyer
    spin(500);
    CHECK(!r.st.cwKeyerBusy());
    limitOf(r.st)->stop();
    spin(2200);                                       // the key line is long quiet
    r.st.cwQueueMessage("CQ TEST ", "N0CALL", "");
    emit r.st.txTimeoutFired();                       // what the limit does, at once
    r.st.requestMox(false);
    spin(300);
    CHECK(!r.st.moxActive() && !r.st.cwKeyerBusy());
    SAME(r.radio.rfDuring(2500), 0);
    r.st.cwQueueMessage("CQ TEST ", "N0CALL", "");
    CHECK(r.radio.rfDuring(1000) > 0);
}

// Under MOX both SWR checks see a held key.  Each fold is for its own dwell.
static void moxFold(Rig &r) {
    r.st.setTxDriveLevel(255);
    r.st.setFoldMinDrivePct(10);
    r.st.setSwrProtectAction(1);
    r.mode(kCwu);
    spin(100);
    std::vector<qint64> acts;
    QElapsedTimer t; t.start();
    const auto c = QObject::connect(&r.st, &HL2Stream::swrProtectCut, &r.st, [&] { acts.push_back(t.elapsed()); });
    r.radio.swr = 10.0;
    r.st.requestMox(true);
    r.radio.key(true);
    spin(2500);
    QObject::disconnect(c);
    CHECK(acts.size() >= 3);
    for (size_t i = 1; i < acts.size(); ++i) {
        std::printf("info: act %d after %lld ms\n", int(i), (long long)(acts[i] - acts[i - 1]));
        CHECK(acts[i] - acts[i - 1] >= 150);
    }
}

// A key that is still down when MOX is stopped, outside CW: the jack keys there too.
static void moxUsbKey(Rig &r) {
    timeoutSecOf(r.st) = kLimitSec;
    r.mode(kUsb);
    spin(200);
    QElapsedTimer t; t.start();
    r.st.requestMox(true);
    spin(500);
    r.radio.key(true);
    expectTimeout(r, t);
    CHECK(!r.st.moxActive());
    r.st.requestMox(true);                            // not over a key that is down
    SAME(r.radio.rfDuring(800), 0);
    CHECK(!r.st.moxActive());
    REFUSED(kKeyDownText);
    r.st.requestMox(false);
    r.radio.key(false);
    spin(2500);
    REFUSED("");
    CHECK(paBit());
}

// A foot switch that is still closed after a timeout has only to be let go.
static void footTimeout(Rig &r) {
    timeoutSecOf(r.st) = kLimitSec;
    r.mode(kUsb);
    r.st.setHwPttEnabled(true);
    spin(200);
    QElapsedTimer t; t.start();
    r.radio.foot = true;
    expectTimeout(r, t);
    CHECK(!r.st.moxActive());
    r.radio.foot = false;
    spin(kUpMs);
    r.radio.foot = true;
    spin(300);
    CHECK(r.st.moxActive());
    CHECK(r.radio.rfDuring(500) > 0);
    r.radio.foot = false;
    spin(2800);
    CHECK(!r.st.moxActive() && paBit());
}

// MOX tapped with the key held, let go before TX is up: the over that goes on
// under the key begins just before MOX reports off, and keeps its time limit.
static void moxTap(Rig &r) {
    timeoutSecOf(r.st) = kLimitSec;
    r.mode(kCwu);
    r.radio.key(true);
    spin(300);
    QElapsedTimer t;
    for (int i = 0; i < 5; ++i) {
        r.st.requestMox(true);
        t.start();
        while (!lyra::wire::XmitBit && t.elapsed() < 500) spin(1);
        CHECK(lyra::wire::XmitBit && !r.st.moxActive());
        t.start();
        r.st.requestMox(false);
        spin(300);
    }
    SAME(r.timeouts, 0);
    expectTimeout(r, t);
}

// ---- The link -------------------------------------------------------------

static void linkSilent(Rig &r) {
    r.mode(kCwu);
    r.radio.key(true);
    spin(500);
    r.radio.swr = 10.0;                               // its last reading is a bad one
    r.radio.run(5);
    r.radio.frames = false;
    spin(3000);
    CHECK(!tripped(r));

    // Nor does silence say that the key is up.
    r.radio.frames = true;
    trip(r);
    r.radio.frames = false;
    r.radio.key(false);
    spin(3000);
    CHECK(!paBit());
    r.radio.frames = true;
    spin(2500);
    CHECK(paBit());
}

// close(), then what open() does about the key line, without its socket.
static void reconnect(Rig &r, bool frames) {
    r.radio.frames = false;
    r.st.close();
    SAME(lyra::wire::prn->tx[0].fwd_power, 0);
    SAME(lyra::wire::prn->tx[0].rev_power, 0);
    lyra::wire::ep6_reset_status_key_bits();
    runningOf(r.st) = true;
    pollOf(r.st).start();
    r.radio.frames = frames;
}

// An over that began from an old reading would show as a timeout.
static void oldReadings(Rig &r) {
    timeoutSecOf(r.st) = kLimitSec;
    r.mode(kCwu);
    r.radio.key(true);
    spin(500);
    CHECK(lyra::wire::prn->tx[0].fwd_power > 0);
    reconnect(r, false);
    r.radio.key(false);
    spin((kLimitSec + 1) * 1000);
    SAME(r.timeouts, 0);
    lyra::wire::prn->tx[0].fwd_power = Radio::rawFor(Radio::kFwdW);   // also when one is left
    spin((kLimitSec + 1) * 1000);
    SAME(r.timeouts, 0);
    r.radio.frames = true;
    r.radio.keyByHand(25);
    CHECK(r.radio.rfDuring(500) > 0);
    SAME(r.timeouts, 0);
}

// The line has read low, and then sticks: the same as a held key.
static void lineSticks(Rig &r) {
    const auto txOffOn = [&] { r.st.setTxEnabled(false); r.st.setTxEnabled(true); spin(100); };
    const auto rfByHand = [&] {
        r.radio.keyByHand(25);
        const int n = r.radio.rfDuring(1000);
        r.radio.key(false);
        spin(kUpMs);
        return n;
    };
    trip(r);
    r.radio.lineStuck = true;
    r.radio.key(false);
    r.radio.swr = 1.2;
    spin(3000);
    SAME(rfByHand(), 0);
    txOffOn();
    SAME(rfByHand(), 0);
    reconnect(r);
    spin(300);
    SAME(rfByHand(), 0);                              // the link can come back by itself
    txOffOn();
    CHECK(rfByHand() > 0);
    CHECK(!tripped(r));
}

static void typeWhileStopped(Rig &r) {
    trip(r);                                          // and keying on
    int staged = 0;
    const auto c = QObject::connect(&r.st, &HL2Stream::cwTypeAheadTextChanged, &r.st,
        [&](const QString &sent, const QString &waiting) { if (!sent.isEmpty() || !waiting.isEmpty()) ++staged; });
    r.st.cwTypeAhead("PARIS");
    spin(500);
    SAME(staged, 0);
    CHECK(!r.st.cwKeyerBusy());
    SAME(r.radio.rfDuring(500), 0);
    r.radio.key(false);
    r.radio.swr = 1.2;
    spin(2500);
    r.st.cwTypeAhead("PARIS");
    CHECK(r.radio.rfDuring(1500) > 0);
    CHECK(staged > 0);
    QObject::disconnect(c);
}

// The main thread hangs.  What the radio sent meanwhile decides, not how long it was.
static void stalledThread(Rig &r) {
    r.mode(kCwu);
    r.radio.key(true);
    spin(600);
    // Nothing arrives during it, and the last reading is a bad one.
    for (int i = 0; i < 4; ++i) {
        r.radio.swr = 10.0;
        r.radio.run(20);
        QThread::msleep(600);
        r.radio.run(20);
        r.radio.swr = 1.2;
        spin(100);
    }
    CHECK(!tripped(r));
    // The frames go on: bad for less than the dwell each time.
    for (int i = 0; i < 4; ++i) {
        r.radio.swr = 10.0;
        r.radio.run(150);
        r.radio.swr = 1.2;
        r.radio.run(50);
    }
    spin(100);
    CHECK(!tripped(r));
    // For longer, and good again before the main thread is back: it still counts.
    r.radio.swr = 10.0;
    r.radio.run(300);
    r.radio.swr = 1.2;
    r.radio.run(300);
    spin(100);
    CHECK(tripped(r));
    SAME(r.radio.rfDuring(500), 0);
}

// What was counted for an old limit, or before the protection went off, trips nothing.
static void oldCounts(Rig &r) {
    r.mode(kCwu);
    r.radio.key(true);
    spin(600);
    r.radio.swr = 7.0;
    r.radio.run(300);                                 // a full dwell, not acted on yet
    r.st.setSwrProtectLimit(10.0);
    spin(500);
    CHECK(!tripped(r));
    r.st.setSwrProtectLimit(5.0);
    r.radio.run(300);
    r.st.setSwrProtectEnabled(false);
    spin(500);
    CHECK(!tripped(r));
    r.radio.swr = 1.2;
    r.st.setSwrProtectEnabled(true);
    spin(500);
    CHECK(!tripped(r));
}

// The headers come from a thread of their own, as in the app, a few times faster
// than the radio's, while this one changes the limit, folds, cuts and closes.  A
// key is down for good.  A bad antenna (7:1) always has to be found while the limit
// is 5, and never once it is 10 or the link is closed, however close the two are.
static void threads(Rig &r) {
    r.radio.tick.stop();
    auto &ep6 = r.st.ep6Thread();
    std::atomic<double> sentMs{0};
    const auto receive = [&] {
        stopAskedOf(ep6) = false;
        receivingOf(ep6) = true;
        threadOf(ep6) = std::make_unique<std::thread>([&ep6, &sentMs] {
            const double rho = (7.0 - 1.0) / (7.0 + 1.0);
            const int fwd = Radio::rawFor(Radio::kFwdW), rev = Radio::rawFor(Radio::kFwdW * rho * rho);
            const uint8_t cc[4][5] = {{0x05, 0, 0, 0, 0},
                                      {0x0d, 0, 0, uint8_t(fwd >> 8), uint8_t(fwd)},
                                      {0x15, uint8_t(rev >> 8), uint8_t(rev), 0, 0},
                                      {0x1d, 0, 0, 0, 0}};
            while (!stopAskedOf(ep6)) {
                for (int i = 0; i < 8; ++i) {
                    for (const auto &header : cc) statusHeader(ep6, header);
                    sentMs = sentMs + 4 * 19 / 192.0;
                }
                std::this_thread::sleep_for(std::chrono::milliseconds(1));
            }
        });
    };
    int acts = 0, wrong = 0, cuts = 0;
    bool open = true;
    QObject::connect(&r.st, &HL2Stream::swrProtectCut, &r.st, [&] {
        ++acts;
        if (!open || r.st.swrProtectLimit() > 7.0) ++wrong;
    });
    r.st.setTxDriveLevel(255);
    r.st.setFoldMinDrivePct(10);
    r.mode(kCwu);
    receive();
    double longest = 0;
    for (int i = 0; i < 60; ++i) {
        r.st.setSwrProtectAction(i & 1);
        if (!r.st.cwStopText().isEmpty()) {           // a cut: allow CW again
            ++cuts;
            r.st.setTxEnabled(false);
            r.st.setTxEnabled(true);
        }
        r.st.setSwrProtectLimit(5.0);
        const int before = acts;
        const double from = sentMs;
        QElapsedTimer t; t.start();
        while (acts == before && t.elapsed() < 5000) spin(1);
        CHECK(acts > before);                         // none is lost
        longest = std::max(longest, sentMs - from);
        spin((i * 37) % 160);                         // anywhere in the next dwell
        if (i % 4 == 1 || i % 12 == 11) QThread::msleep(150);   // or past it, not looked at yet
        if (i % 6 == 5) {
            r.st.close();
            open = false;
            CHECK(!ep6.running());
            spin(60);
            lyra::wire::ep6_reset_status_key_bits();
            runningOf(r.st) = true;
            pollOf(r.st).start();
            open = true;
            receive();
        } else {
            r.st.setSwrProtectLimit(10.0);
            spin(60);
        }
    }
    r.st.close();
    std::printf("info: %d acts, %d stops lifted, slowest %.0f ms of the radio's time\n", acts, cuts, longest);
    SAME(wrong, 0);
    CHECK(cuts > 10 && acts - cuts > 10);             // it did both
    // A 200 ms dwell after 200 ms of blanking, and the headers go on arriving
    // while this thread waits for its turn.
    CHECK(longest >= 200 && longest < 1500);
}

// ---- The first and the last frames ----------------------------------------

// Everything that goes out as the link comes up, in its order.  The radio keeps its
// PA bit from the last program, takes commands before START too, and transmits
// nothing until then.
static void connectFrames(Rig &r) {
    static const char silence[1008] = {};
    r.radio.tick.stop();
    for (HANDLE &h : lyra::wire::prn->hobbuffsRun) if (!h) h = ::CreateSemaphore(nullptr, 0, 1, nullptr);
    r.st.setTxDriveLevel(200);
    using Datagram = std::array<std::uint8_t, 1024>;
    struct Told { bool start; Datagram d; };
    const std::string name = caseName;
    for (const std::string what : {"TX on", "TX off", "Inhibit", "PA switch off"}) {
        const std::string in = name + ", " + what;
        caseName = in.c_str();
        const bool held = what == "TX off" || what == "Inhibit";
        r.st.setTxEnabled(what != "TX off");
        r.st.setTxInhibit(what == "Inhibit");
        r.st.setPaEnabled(what != "PA switch off");
        lyra::wire::ApolloTuner = held ? 0x08 : 0;    // whatever was there before
        lyra::wire::XmitBit = 0;
        std::vector<Told> told;
        wireOut = [&told](const std::uint8_t *p) {
            told.push_back({false, {}});
            std::memcpy(told.back().d.data(), p, 1024);
        };
        CHECK(startRadioOf(r.st, [&told] { told.push_back({true, {}}); return true; }));
        lyra::wire::force_candc_frame(3);             // what the receiver's thread sends
        lyra::wire::restart_control_frames();
        const size_t writer = told.size();
        for (int i = 0; i < 20; ++i) lyra::wire::write_main_loop_hl2(silence);
        wireOut = {};

        // The PA frames, and the round robin's own among them, byte for byte.
        std::vector<std::array<std::uint8_t, 5>> pa;
        size_t start = 0, before = 0, after = 0;
        for (size_t i = 0; i < told.size(); ++i) {
            if (told[i].start) { start = i; continue; }
            bool has = false;
            for (int half = 0; half < 2; ++half) {
                const std::uint8_t *cc = told[i].d.data() + 512 * half;
                CHECK(cc[0] == 0x7f && cc[1] == 0x7f && cc[2] == 0x7f);
                SAME(cc[3] & 1, 0);                   // MOX
                if (((cc[3] >> 1) & 0x3f) != 0x09) continue;
                has = true;
                pa.push_back({cc[3], cc[4], cc[5], cc[6], cc[7]});
            }
            if (has && i < writer) {
                ++(start || told[0].start ? after : before);
                for (int n = 8; n < 512; ++n) if (told[i].d[n] || told[i].d[512 + n]) { CHECK(!"samples"); break; }
            }
        }
        std::printf("info: %s: %zu PA datagrams, START, %zu more, writer from datagram %zu\n",
                    what.c_str(), before, after, writer - 1);
        CHECK(before >= 2 && after >= 1);             // one can be lost
        CHECK(pa.size() > 2);
        for (const auto &cc : pa) CHECK(cc == pa.back());
        CHECK(pa.front()[1] > 0);                     // the drive is there
        SAME(pa.front()[2] & 0x08, held || what == "PA switch off" ? 0 : 0x08);
        SAME(pa.front()[2] & 0x04, what == "PA switch off" ? 0x04 : 0);
        SAME(pa.front()[3] & 0x80, what == "PA switch off" ? 0 : 0x80);
        if (!held) continue;

        // Any one of them lost, and all that go before START: how much of a key that
        // is down gets out.
        const auto out = [&](const std::function<bool(size_t)> &lost, bool running) {
            Radio radio;
            radio.told.pa = true;
            radio.told.run = running;
            int datagrams = 0;
            for (size_t i = 0; i < told.size(); ++i) {
                if (told[i].start) { radio.told.run = true; continue; }
                if (radio.told.run && radio.told.pa) ++datagrams;
                if (!lost(i)) radio.hear(told[i].d.data());
            }
            return datagrams;
        };
        SAME(out([](size_t) { return false; }, false), 0);
        for (size_t one = 0; one < writer; ++one) SAME(out([one](size_t i) { return i == one; }, false), 0);
        SAME(out([start](size_t i) { return i < start; }, false), 1);     // the one that ends it
        // The radio still runs for the program before, which only its own end stops.
        SAME(out([](size_t) { return false; }, true), 1);
        SAME(out([](size_t i) { return i == 0; }, true), 2);
    }
    caseName = "connect";
}

// Every way to key from the host, and every way it can be taken away.
enum class Way { Mox, Tune, TwoTone, Vox, Tci, Foot, Text };
static const char *nameOf(Way w) {
    static const char *const n[] = {"MOX", "Tune", "2-Tone", "VOX", "TCI", "foot switch", "text"};
    return n[int(w)];
}
static void press(Rig &r, Way w) {
    using namespace lyra::engine::txrules;
    if (w == Way::Text) { sendText(r, 25); return; }
    if (w == Way::Foot) { r.radio.foot = true; return; }
    if (w == Way::Vox) { r.st.requestMoxFromVox(true); return; }
    if (w == Way::Tci) { r.st.requestMoxFromTci(true); return; }
    // As TxController does: asked before Tune or 2-Tone is armed.
    if (const Refusal no = r.st.keyDownRefusal(Source::Console); no != Refusal::None) {
        r.st.noteKeyRefused(Source::Console, no);
        return;
    }
    if (w == Way::Tune) r.st.setTuneEnabled(true);
    if (w == Way::TwoTone) r.st.setTwoToneEnabled(true);
    r.st.requestMox(true);
}
static void letGo(Rig &r, Way w) {
    r.radio.foot = false;
    r.st.abortCw();
    if (w != Way::Text) r.st.requestMox(false);
}

enum class End { TxOff, Inhibit, Trip, Limit };

// A key closes at the radio while the host transmits; then TX is taken away.  With
// the MOX bit gone the key may have the air for no more than the datagram that is
// under way.  And while the key is down nothing of the host's may key: the radio
// would send the key's carrier with it.
static void endWithKey(Rig &r, End end) {
    r.radio.wire();
    r.st.setHwPttEnabled(true);
    const std::string name = caseName;
    int turn = 0;
    for (const Way way : {Way::Mox, Way::Tune, Way::TwoTone, Way::Vox, Way::Tci, Way::Foot, Way::Text}) {
        const bool ring = turn++ % 2 == 1;            // every other time the dash contact
        const std::string in = name + ", " + nameOf(way) + (ring ? ", ring" : ", tip");
        caseName = in.c_str();
        r.mode(way == Way::Text ? kCwu : kUsb);
        r.radio.swr = 1.2;
        spin(400);
        timeoutSecOf(r.st) = end == End::Limit ? 1 : 600;
        r.timeouts = 0;
        press(r, way);
        spin(300);
        CHECK(way == Way::Text ? r.st.cwKeyerBusy() : r.st.moxActive());
        CHECK(r.radio.told.mox == (way != Way::Text));
        bool &key = ring ? r.radio.dash : r.radio.jack;
        key = true;
        spin(200);
        double at = r.radio.ms;
        const auto cut = QObject::connect(&r.st, &HL2Stream::swrProtectCut, &r.st, [&] { at = r.radio.ms; });
        const auto limit = QObject::connect(&r.st, &HL2Stream::txTimeoutFired, &r.st, [&] { at = r.radio.ms; });
        if (end == End::TxOff) r.st.setTxEnabled(false);
        if (end == End::Inhibit) r.st.setTxInhibit(true);
        if (end == End::Trip) r.radio.swr = 10.0;
        QElapsedTimer t; t.start();
        if (end == End::Trip) while (!tripped(r) && t.elapsed() < 5000) spin(1);
        if (end == End::Limit) while (!r.timeouts && t.elapsed() < 5000) spin(1);
        CHECK(r.radio.keyRf > 0);
        spin(200);
        QObject::disconnect(cut);
        QObject::disconnect(limit);
        const double from = way == Way::Text ? at : r.radio.moxOffMs;
        std::printf("info: %s: the key's carrier ended %.1f ms after the end, %.1f ms after %s\n", caseName,
                    r.radio.keyRfMs - at, r.radio.keyRfMs - from, way == Way::Text ? "it" : "the MOX bit");
        CHECK(!r.radio.told.mox && !r.radio.told.pa);
        CHECK(r.radio.keyRfMs - from <= Radio::kDatagramMs);
        r.radio.foot = false;
        r.st.setTxEnabled(true);
        r.st.setTxInhibit(false);
        r.radio.swr = 1.2;

        // Still down.
        r.radio.keyRf = 0;
        spin(400);
        for (const Way again : {Way::Mox, Way::Tune, Way::TwoTone, Way::Vox, Way::Tci, Way::Foot, Way::Text}) {
            const std::string what = in + ", then " + nameOf(again);
            caseName = what.c_str();
            if (again == Way::Text) r.mode(kCwu);
            press(r, again);
            spin(150);
            CHECK(!r.st.moxActive() && !r.st.tuneEnabled() && !r.st.twoToneEnabled());
            if (again != Way::Foot) REFUSED(kKeyDownText);
            letGo(r, again);
            CHECK(!r.st.cwKeyerBusy());
            spin(100);
        }
        caseName = in.c_str();
        SAME(r.radio.keyRf, 0);
        SAME(r.radio.rfDuring(200), 0);

        // Let go: that is all it takes.
        key = false;
        spin(400);
        REFUSED("");
        r.mode(kUsb);
        press(r, Way::Mox);
        spin(200);
        CHECK(r.st.moxActive() && r.radio.told.pa);
        CHECK(r.radio.rfDuring(100) > 0);
        letGo(r, Way::Mox);
        spin(200);
        CHECK(!r.st.moxActive() && r.radio.told.pa);
        key = true;                                   // and the key is free again too
        spin(100);
        CHECK(r.radio.keyRf > 0);
        key = false;
        spin(2300);
    }
    caseName = "end";
}

// ---- A key that is held down ----------------------------------------------

// The time limit has stopped a shorted key: whichever contact it is, nothing of the
// host's keys over it, and all of it works again as the short is gone.
static void heldStopped(Rig &r) {
    r.radio.wire();
    const std::string name = caseName;
    for (const bool ring : {false, true}) {
        const std::string in = name + (ring ? ", ring" : ", tip");
        caseName = in.c_str();
        timeoutSecOf(r.st) = 1;
        r.timeouts = 0;
        r.mode(kCwu);
        bool &key = ring ? r.radio.dash : r.radio.jack;
        key = true;
        QElapsedTimer t; t.start();
        while (!r.timeouts && t.elapsed() < 4000) spin(5);
        SAME(r.timeouts, 1);
        timeoutSecOf(r.st) = 600;
        spin(100);
        r.radio.keyRf = 0;
        for (const int mode : {kCwu, kUsb}) {
            r.mode(mode);
            r.st.requestMox(true);
            spin(300);
            CHECK(!r.st.moxActive() && !r.radio.told.pa);
            REFUSED(kKeyDownText);
            r.st.requestMox(false);
            CHECK(!r.st.keyDownAllowed(lyra::engine::txrules::Source::Mcp)
                  && !r.st.keyDownAllowed(lyra::engine::txrules::Source::WaterfallId));
        }
        spin(1000);
        SAME(r.radio.keyRf, 0);
        key = false;
        spin(350);                                    // not the 2 s of the key itself
        REFUSED("");
        r.st.requestMox(true);
        spin(200);
        CHECK(r.st.moxActive() && r.radio.rfDuring(100) > 0);
        r.st.requestMox(false);
        spin(200);
        SAME(r.radio.keyRf, 0);
        CHECK(r.radio.told.pa);
        key = true;
        spin(200);
        CHECK(r.radio.keyRf > 0);
        key = false;
        spin(2300);
    }
}

// A line that always reads high: the tip has a status bit of its own, and together
// with the line it says that the radio is keying.
static void heldLineHigh(Rig &r) {
    r.radio.wire();
    const auto works = [&](const char *when) {
        std::printf("info: %s\n", when);
        for (const Way way : {Way::Mox, Way::Tune, Way::Vox}) {
            r.mode(kUsb);
            press(r, way);
            spin(200);
            CHECK(r.st.moxActive() && r.radio.rfDuring(100) > 0);
            r.st.requestMox(false);
            spin(200);
        }
        r.mode(kCwu);
        press(r, Way::Text);
        CHECK(r.radio.rfDuring(500) > 0);
        r.st.abortCw();
        spin(300);
        REFUSED("");
    };
    spin(1200);
    works("no key at all");
    r.st.setTxEnabled(false);
    r.st.setTxEnabled(true);
    works("after TX off and on");

    for (const int mode : {kUsb, kCwu}) {
        r.mode(mode);
        spin(100);
        r.st.setTxEnabled(false);
        r.radio.key(true);
        spin(300);
        r.radio.keyRf = 0;
        r.st.setTxEnabled(true);
        REFUSED(kHeldText);
        spin(500);
        press(r, Way::Mox);
        REFUSED(kKeyDownText);
        letGo(r, Way::Mox);
        press(r, Way::Text);
        CHECK(!r.st.cwKeyerBusy());
        spin(500);
        SAME(r.radio.keyRf, 0);
        r.radio.key(false);
        spin(100);
        CHECK(!paBit());                              // a paddle's gap
        spin(300);
        REFUSED("");
        CHECK(paBit());
        r.radio.key(true);
        spin(200);
        CHECK(r.radio.keyRf > 0);
        r.radio.key(false);
        spin(400);
    }
    works("after a held key");

    // Stopped by the limit with the tip down: a new mode, or TX off and on, lifts the
    // stop on such a line, but not for a key that is still down.
    for (const bool txSwitch : {false, true}) {
        std::printf("info: stopped, then %s\n", txSwitch ? "TX off and on" : "a new mode");
        r.mode(kCwu);
        spin(2300);
        timeoutSecOf(r.st) = 1;
        r.timeouts = 0;
        r.radio.key(true);
        QElapsedTimer t; t.start();
        while (!r.timeouts && t.elapsed() < 4000) spin(5);
        SAME(r.timeouts, 1);
        timeoutSecOf(r.st) = 600;
        spin(100);
        r.radio.keyRf = 0;
        r.st.requestMox(true);
        spin(200);
        CHECK(!r.st.moxActive());
        REFUSED(kKeyDownText);
        r.st.requestMox(false);
        if (txSwitch) { r.st.setTxEnabled(false); r.st.setTxEnabled(true); } else r.mode(kUsb);
        spin(500);
        SAME(r.radio.keyRf, 0);
        CHECK(!r.st.keyRefusedText().isEmpty());
        r.radio.key(false);
        spin(400);
        REFUSED("");
        CHECK(paBit());
        r.radio.key(true);
        spin(200);
        CHECK(r.radio.keyRf > 0);
        r.radio.key(false);
        spin(400);
    }
    works("after the stops");
}

// No hold in force: a key that is pressed while MOX is on goes out as before, and so
// does MOX that is pressed over a key that is sending.
static void liveKey(Rig &r) {
    r.radio.wire();
    r.st.setCwHangDelayMs(0);
    for (const int mode : {kUsb, kCwu}) {
        r.mode(mode);
        r.st.requestMox(true);
        spin(300);
        r.radio.keyRf = 0;
        r.radio.keyByHand(25);
        spin(700);
        CHECK(r.st.moxActive() && r.radio.keyRf > 0);
        REFUSED("");
        r.st.requestMox(false);
        spin(300);
        r.radio.keyRf = 0;
        spin(500);
        CHECK(!r.st.moxActive() && r.radio.keyRf > 0);
        r.st.requestMox(true);
        spin(300);
        CHECK(r.st.moxActive());
        r.radio.key(false);
        r.st.requestMox(false);
        spin(300);
        CHECK(paBit());
        REFUSED("");
    }
}

// A repeating paddle or a bouncing switch on the PTT line, while its release is
// waited for: none of it is a press.  After a real one the next press keys.
static void footBounces(Rig &r) {
    r.st.setHwPttEnabled(true);
    r.mode(kUsb);
    int keyed = 0;
    QObject::connect(&r.st, &HL2Stream::moxIntentPulse, &r.st, [&keyed] { ++keyed; });
    for (const bool stopped : {false, true}) {
        std::printf("info: %s\n", stopped ? "after the time limit" : "after TX off");
        spin(400);
        r.radio.foot = true;
        spin(300);
        CHECK(r.st.moxActive());
        if (stopped) {
            emit r.st.txTimeoutFired();               // what the limit does
            r.st.requestMox(false);
        } else {
            r.st.setTxEnabled(false);
            r.st.setTxEnabled(true);
            REFUSED(kHeldText);
        }
        spin(200);
        CHECK(!r.st.moxActive());
        keyed = 0;
        for (int i = 0; i < 12; ++i) {
            r.radio.foot = i & 1;
            spin(i % 3 == 0 ? 60 : i % 3 == 1 ? 110 : 170);
            CHECK(!r.st.moxActive());
        }
        SAME(keyed, 0);
        SAME(r.radio.rfDuring(200), 0);
        REFUSED(kHeldText);
        r.radio.foot = false;
        spin(400);
        REFUSED("");
        CHECK(!r.st.keyIntentOrMox());
        r.radio.foot = true;
        spin(300);
        CHECK(r.st.moxActive() && r.radio.rfDuring(100) > 0);
        SAME(keyed, 1);
        r.radio.foot = false;
        spin(2500);
        CHECK(!r.st.moxActive() && paBit());
    }
}

// The locks shut the door for text before they drop what is on its way through it.
static void lockOrder(Rig &r) {
    r.mode(kCwu);
    for (const By by : {By::TxOff, By::Inhibit, By::Convert}) {
        const Block block{r, by};
        r.st.applyRemoteCw(true, true);
        SAME(lyra::wire::prn->tx[0].cwx, 1);
        int ends = 0, open = 0;
        r.st.setCwEdgeHook([&](bool key, bool ptt) { if (!key || !ptt) { ++ends; if (mayKeyOf(r.st)) ++open; } });
        block(true);
        r.st.setCwEdgeHook({});
        CHECK(ends > 0);
        SAME(open, 0);
        SAME(lyra::wire::prn->tx[0].cwx, 0);
        block(false);
        CHECK(mayKeyOf(r.st));
    }
}

// Typing goes on being refused: told again for each new burst, not for each letter.
static void typingAgain(Rig &r) {
    r.mode(kCwu);
    int lines = 0;
    QObject::connect(&r.st, &HL2Stream::logLine, &r.st, [&](const QString &l) { if (l.contains("BLOCKED")) ++lines; });
    const auto type = [&] { for (const char c : std::string("PARIS")) { r.st.cwTypeAhead(QString(QChar(c))); spin(100); } };
    r.st.setTxEnabled(false);
    type();
    SAME(lines, 1);
    spin(1200);                                       // thinking
    type();
    SAME(lines, 1);
    spin(2200);
    type();
    SAME(lines, 2);
    REFUSED("TX is off. Turn it on to transmit.");
    SAME(r.radio.rfDuring(300), 0);
}

static void hostKeyed(Rig &r) {
    r.mode(kUsb);
    r.radio.swr = 10.0;
    r.st.requestMox(true);
    QElapsedTimer t; t.start();
    while (r.st.swrProtectReason().isEmpty() && t.elapsed() < 5000) spin(10);
    CHECK(r.radio.rfSamples > 0);
    CHECK(!r.st.swrProtectReason().isEmpty());
    spin(700);
    CHECK(!r.st.moxActive());
    SAME(r.radio.rfDuring(1000), 0);
}

// Auto LNA moves the gain for what is received, never for what is sent: not during a
// transmission, not in the second after it, and nothing seen by then counts later.
static void autoLna(Rig &r, const std::string &how) {
    HL2Stream &st = r.st;
    const bool cw = how == "text" || how == "key";
    r.mode(cw ? kCwu : kUsb);
    st.setAutoLnaHoldSec(1);
    st.setLnaGainDb(20);
    st.setAutoLna(true, false);
    autoLnaOf(st).start();
    // The gain has to stay for `ms`; what it is after that time, or when it moved.
    const auto stays = [&](int ms) {
        const int g = st.lnaGainDb();
        QElapsedTimer t; t.start();
        while (t.elapsed() < ms && st.lnaGainDb() == g) spin(5);
        std::printf("info: %d dB, then %d dB after %lld ms\n", g, st.lnaGainDb(), (long long)t.elapsed());
        return st.lnaGainDb() == g;
    };
    const auto moves = [&](int by, int withinMs) {
        const int g = st.lnaGainDb();
        CHECK(!stays(withinMs));
        SAME(st.lnaGainDb(), g + by);
    };
    const auto receiving = [&] {                      // as before: 3 dB down, slowly up
        r.radio.overload = true;
        moves(-3, 800);
        SAME(st.adcOverloadTier(), 2);
        r.radio.overload = false;
        spin(150);                                    // the last flag can be one more step
        moves(+1, 1500);
        moves(+1, 1500);
    };
    receiving();
    if (how == "receive") {
        st.noteBandChange();                          // a new band: up at once
        const int g = st.lnaGainDb();
        spin(600);
        CHECK(st.lnaGainDb() >= g + 4);
        return;
    }

    if (how == "text") sendText(r, 25);
    else if (how == "key") {                          // the word gaps at 5 wpm
        r.radio.pattern = {{240, true}, {1680, false}};
        r.radio.patternMs = r.radio.ms;
        spin(60);                                     // until the radio has told
    } else {
        if (how == "tune") st.setTuneEnabled(true);
        st.requestMox(true);
    }
    st.noteBandChange();
    CHECK(stays(3000));                               // no overload: not up
    r.radio.overload = true;
    CHECK(stays(2200));                               // nor down
    SAME(st.adcOverloadTier(), 2);                    // but the light tells
    st.setLnaGainDb(12);                              // the operator still can
    CHECK(stays(700));
    SAME(st.lnaGainDb(), 12);

    if (how == "text") st.abortCw();
    else if (how == "key") r.radio.key(false);
    else st.requestMox(false);
    CHECK(stays(800));                                // the flags that come late
    SAME(st.adcOverloadTier(), 2);
    r.radio.overload = false;
    CHECK(stays(800));                                // settled, then a whole hold
    CHECK(r.radio.rfSamples > 0);
    SAME(r.radio.rfDuring(0), 0);
    moves(+1, 3000);
    CHECK(stays(700));                                // and not at the acquire's pace
    receiving();
}

// ---- CW at 0% drive --------------------------------------------------------
// The radio keys CW itself at the lowest of its 16 power steps, not at none.

static const char *const kZeroText = "Drive is at 0%. Raise it to send CW.";
constexpr int kDrive = 128;

// Text: refused with its reason, stopped by the slider, and the rest is gone.
static void zeroText(Rig &r) {
    using lyra::engine::txrules::Source;
    r.st.setMcpTxAllowed(true);
    r.mode(kCwu);
    r.st.setCwKeyerSpeedWpm(25);
    const std::vector<std::function<void()>> ask = {
        [&] { r.st.cwTypeAhead("PARIS PARIS PARIS"); },
        [&] { r.st.cwQueueMessage("CQ TEST ", "N0CALL", " CQ TEST"); },
        [&] { r.st.sendCw("PARIS PARIS PARIS", Source::Tci); },
        [&] { r.st.sendCw("PARIS PARIS PARIS", Source::Mcp); },
    };
    for (size_t i = 0; i < ask.size(); ++i) {
        std::printf("info: way %d\n", int(i));
        r.st.setTxDriveLevel(i % 2);                  // raw 1 of 255 shows as 0% too
        ask[i]();
        REFUSED(i == 3 ? "" : kZeroText);             // MCP tells its client
        CHECK(!r.st.cwKeyerBusy());
        SAME(r.radio.rfDuring(500), 0);
        r.st.setTxDriveLevel(2);                      // 1%
        REFUSED("");
        SAME(r.radio.rfDuring(500), 0);
        ask[i]();
        CHECK(r.radio.rfDuring(700) > 0);
        r.st.setTxDriveLevel(i % 2);
        spin(100);
        CHECK(!r.st.cwKeyerBusy() && !paBit());
        SAME(r.radio.rfDuring(500), 0);
        r.st.setTxDriveLevel(kDrive);
        SAME(r.radio.rfDuring(1500), 0);
        spin(1500);
    }
    // The explicit locks come first, and neither gives the other's hold away.
    r.st.setTxDriveLevel(0);
    for (const By by : {By::TxOff, By::Inhibit}) {
        const Block block{r, by};
        block(true);
        ask[0]();
        REFUSED(block.why());
        r.st.setTxDriveLevel(kDrive);
        CHECK(!paBit());
        REFUSED(block.why());
        r.st.setTxDriveLevel(0);
        block(false);
        REFUSED(kZeroText);
        CHECK(!paBit());
        spin(2500);
    }
}

// The KEY jack, a foot switch and MOX.
static void zeroKey(Rig &r) {
    r.mode(kCwu);
    CHECK(paBit());
    r.radio.key(true);
    CHECK(r.radio.rfDuring(300) > 0);
    r.st.setTxDriveLevel(0);                          // under the key
    CHECK(!paBit());
    spin(100);
    SAME(r.radio.rfDuring(700), 0);
    r.st.setTxDriveLevel(kDrive);                     // and it is still down
    REFUSED(kHeldText);
    SAME(r.radio.rfDuring(700), 0);
    r.radio.key(false);
    spin(kUpMs + 100);
    CHECK(paBit());
    REFUSED("");

    r.st.setTxDriveLevel(0);
    r.radio.key(true);
    SAME(r.radio.rfDuring(500), 0);
    REFUSED(kZeroText);
    r.radio.key(false);
    spin(500);
    r.st.setTxDriveLevel(kDrive);
    CHECK(paBit());
    r.radio.key(true);
    CHECK(r.radio.rfDuring(300) > 0);
    r.radio.key(false);
    spin(500);

    // The mode, and a band whose drive is not 0%.
    r.st.setTxDriveLevel(0);
    r.mode(kUsb);
    CHECK(paBit());
    r.mode(kCwl);
    CHECK(!paBit());
    r.st.setRx1FreqHz(7030000);
    CHECK(!paBit());
    r.st.setTxDriveLevel(kDrive);
    CHECK(paBit());
    r.st.setTxDriveLevel(0);
    r.st.setPaEnabled(false);                         // the operator's own switch
    r.st.setTxDriveLevel(kDrive);
    CHECK(!paBit() && !r.st.paEnabled());
    r.st.setPaEnabled(true);
    CHECK(paBit());

    // MOX and the foot switch would give the key the PA.
    r.st.setTxDriveLevel(0);
    r.st.setHwPttEnabled(true);
    r.radio.foot = true;
    spin(300);
    CHECK(!r.st.moxActive());
    REFUSED(kZeroText);
    r.radio.key(true);
    SAME(r.radio.rfDuring(500), 0);
    r.radio.key(false);
    r.radio.foot = false;
    spin(500);
    r.st.requestMoxFromHwPtt(true);
    r.st.requestMox(true);
    spin(200);
    CHECK(!r.st.moxActive());
    r.st.requestMox(false);
    r.st.setTxDriveLevel(kDrive);
    r.st.requestMox(true);
    spin(200);
    CHECK(r.st.moxActive());
    r.st.setTxDriveLevel(0);                          // under MOX
    CHECK(!paBit());
    spin(300);
    CHECK(!r.st.moxActive());

    // Voice is as before; into CW under MOX is not.
    r.mode(kUsb);
    r.st.requestMox(true);
    spin(200);
    CHECK(r.st.moxActive() && paBit());
    REFUSED("");
    r.mode(kCwu);
    spin(300);
    CHECK(!r.st.moxActive() && !paBit());
}

// Tune keys as it did, but opens no way for the key, whatever Tune's own drive is.
static void zeroTune(Rig &r) {
    using lyra::engine::TxController;
    TxController tx(&r.st);
    tx.setLive(true);
    const auto tune = [&] { tx.press(TxController::Press::Tune); spin(300); };
    r.st.setTxDriveLevel(0);
    for (const int mode : {kUsb, kCwu}) {
        r.mode(mode);
        tune();
        CHECK(r.st.moxActive() && r.st.tuneEnabled());
        REFUSED("");
        CHECK(paBit() == (mode == kUsb));
        if (mode == kCwu) {
            r.radio.key(true);
            SAME(r.radio.rfDuring(500), 0);
            r.st.setTuneDriveOverride(64);
            SAME(r.radio.rfDuring(300), 0);
            r.st.setTuneDriveOverride(-1);
            r.radio.key(false);
        }
        tune();                                       // off again
        CHECK(!r.st.moxActive() && !r.st.tuneEnabled());
        CHECK(paBit() == (mode == kUsb));
    }
    // To 0% under Tune: it stays, the key doesn't.
    r.st.setTxDriveLevel(kDrive);
    spin(500);
    tune();
    CHECK(paBit());
    r.st.setTxDriveLevel(0);
    spin(200);
    CHECK(r.st.moxActive() && r.st.tuneEnabled() && !paBit());
    r.st.setTuneEnabled(false);                       // and no MOX is left behind it
    spin(300);
    CHECK(!r.st.moxActive());
}

// A fold isn't 0%, but the slider at 0 during one is.
static void zeroFold(Rig &r) {
    r.st.setFoldMinDrivePct(1);
    r.st.setSwrProtectAction(1);
    QObject::connect(&r.st, &HL2Stream::swrProtectCut, &r.st, [&] { r.radio.swr = 1.2; });
    r.st.setTxDriveLevel(4);                          // to its floor of 1% in one step
    r.mode(kCwu);
    r.radio.swr = 10.0;
    r.radio.keyByHand(25);
    spin(2000);
    std::printf("info: folded to raw %d\n", r.st.txDriveLevel());
    CHECK(r.st.txDriveLevel() < 4);
    CHECK(paBit() && r.radio.rfDuring(500) > 0);
    r.st.setTxDriveLevel(0);
    CHECK(!paBit());
    spin(100);
    SAME(r.radio.rfDuring(700), 0);
}

// 0% from the settings: held from the first word to the radio, and after a new link.
static void zeroConnect(Rig &r) {
    SAME(r.st.txDriveLevel(), 0);
    r.mode(kCwu);
    lyra::wire::ApolloTuner = 0x08;                   // whatever was there before
    bool atStart = true;
    startRadioOf(r.st, [&] { atStart = paBit(); return true; });
    CHECK(!atStart && !paBit());
    r.radio.key(true);
    SAME(r.radio.rfDuring(700), 0);
    reconnect(r);
    SAME(r.radio.rfDuring(700), 0);
    r.st.setTxDriveLevel(kDrive);
    SAME(r.radio.rfDuring(700), 0);
    r.radio.key(false);
    spin(700);
    CHECK(paBit());
}

// Protocol 2 has a drive that reaches none: nothing is refused there.
static void zeroP2(Rig &r) {
    r.radio.tick.stop();
    r.st.setTxDriveLevel(0);
    r.mode(kCwu);
    CHECK(!paBit());
    r.st.setP2DrivePath(true);
    r.st.setP2CwHost(true);
    CHECK(paBit());
    r.st.requestMoxFromHwPtt(true);
    spin(200);
    CHECK(r.st.moxActive());
    REFUSED("");
    r.st.requestMoxFromHwPtt(false);
    spin(300);
    sendText(r, 25);
    spin(500);
    CHECK(r.st.moxActive() && r.st.cwKeyerBusy());
    r.st.setP2CwHost(false);
    r.st.setP2DrivePath(false);
    CHECK(!paBit());
}

int main(int argc, char **argv) {
    setvbuf(stdout, nullptr, _IOLBF, 0);
    qputenv("QT_QPA_PLATFORM", "offscreen");
    QTemporaryDir tmp;
    if (!tmp.isValid() || argc != 2) return 2;
    QStandardPaths::setTestModeEnabled(true);
    QGuiApplication app(argc, argv);
    QCoreApplication::setOrganizationName("LyraTest-CwProtect");
    QCoreApplication::setApplicationName("LyraTest-CwProtect");
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, tmp.path());
    if (!QSettings().fileName().startsWith(tmp.path())) return 2;

    const std::string c = argv[1];
    if (c == "startup-inhibit") QSettings().setValue("tx/inhibit", true);
    lyra::wire::prn = new lyra::wire::RadioNet();
    lyra::wire::prbpfilter = new lyra::wire::RbpFilter();
    lyra::wire::prbpfilter2 = new lyra::wire::RbpFilter2();
    HL2Stream st;
    Radio radio;
    Rig r{st, radio};
    QObject::connect(&st, &HL2Stream::txTimeoutFired, &st, [&r] { ++r.timeouts; });
    st.setRx1FreqHz(14030000);
    st.setTxFreqHz(14030000);
    st.setTxEnabled(true);
    if (c != "startup-inhibit") st.setTxInhibit(false);
    st.setPaEnabled(true);
    if (c != "zero-connect") st.setTxDriveLevel(kDrive);   // CW needs some
    st.setSwrProtectEnabled(true);
    st.setSwrProtectAction(0);                // Cut
    runningOf(st) = true;
    pollOf(st).start();

    caseName = argv[1];
    radio.lineStuck = c.rfind("stuck-", 0) == 0;
    radio.start(st);
    int n = 0, wpm = 0;
    char how[8] = "", what[8] = "";
    const bool hard = std::sscanf(argv[1], "%7[a-z]-%d-%7[a-z]-%d", how, &n, what, &wpm) == 4;
    if (c == "paddle-swr-12") badSwr(r, false, 12);
    else if (c == "paddle-swr-35") badSwr(r, false, 35);
    else if (c == "paddle-swr-45") badSwr(r, false, 45);
    else if (c == "text-swr-12") badSwr(r, true, 12);
    else if (c == "text-swr-35") badSwr(r, true, 35);
    else if (c == "good-paddle-12") goodSwr(r, false, 12);
    else if (c == "good-paddle-35") goodSwr(r, false, 35);
    else if (c == "good-text-12") goodSwr(r, true, 12);
    else if (c == "good-text-35") goodSwr(r, true, 35);
    else if (c == "timelimit-mox") timeLimit(r, "mox");
    else if (c == "timelimit-held") timeLimit(r, "held");
    else if (c == "timelimit-sending") timeLimit(r, "sending");
    else if (c == "timelimit-text") timeLimit(r, "text");
    else if (c == "timelimit-overs") limitAcrossOvers(r);
    else if (c == "timelimit-bypass") limitBypassed(r);
    else if (c == "glitch-12") edgeGlitches(r, 12);
    else if (c == "glitch-35") edgeGlitches(r, 35);
    else if (c == "glitch-45") edgeGlitches(r, 45);
    else if (c == "late-rev-35") lateReading(r, Radio::Late::Rev, 35);
    else if (c == "late-rev-45") lateReading(r, Radio::Late::Rev, 45);
    else if (c == "late-fwd-35") lateReading(r, Radio::Late::Fwd, 35);
    else if (c == "late-fwd-45") lateReading(r, Radio::Late::Fwd, 45);
    else if (c == "edges-good-12") edgesLookGood(r, 12);
    else if (c == "edges-good-35") edgesLookGood(r, 35);
    else if (c == "edges-good-45") edgesLookGood(r, 45);
    else if (c == "dits-glitch-45") { radio.ditsOnly = true; edgeGlitches(r, 45); }
    else if (c == "dits-glitch-48") { radio.ditsOnly = true; edgeGlitches(r, 48); }
    else if (c == "dits-glitch-60") { radio.ditsOnly = true; edgeGlitches(r, 60); }
    else if (c == "dits-swr-45") { radio.ditsOnly = true; badSwr(r, false, 45); }
    else if (c == "dits-swr-48") { radio.ditsOnly = true; badSwr(r, false, 48); }
    else if (c == "dits-swr-60") { radio.ditsOnly = true; badSwr(r, false, 60); }
    else if (hard) { if (!hardDits(r, how, n, what, wpm)) return 2; }
    else if (c == "old-counts") oldCounts(r);
    else if (c == "acks-swr") { radio.acksIn8 = 2; radio.ditsOnly = true; badSwr(r, false, 35); }
    else if (c == "acks-dits") { radio.acksIn8 = 2; radio.badAcks = true; radio.ditsOnly = true; edgeGlitches(r, 35); }
    else if (c == "lost-swr") { radio.lostIn8 = 2; radio.ditsOnly = true; badSwr(r, false, 35); }
    else if (c == "lost-dits") { radio.lostIn8 = 2; radio.ditsOnly = true; edgeGlitches(r, 35); }
    else if (c == "stuck-threads") threads(r);
    else if (c == "stuck-voice") stuckVoice(r);
    else if (c == "stuck-text") stuckText(r);
    else if (c == "text-mox") textMox(r);
    else if (c == "busy-end") busyEnd(r);
    else if (c == "watts-key" || c == "stuck-watts") wattsKey(r);
    else if (c == "stuck-mox-key") stuckMoxKey(r);
    else if (c == "stuck-timeout") stuckTimeout(r);
    else if (c == "stuck-glitch") stuckGlitch(r);
    else if (c == "over-start") overStart(r);
    else if (c == "queue-swr" || c == "stuck-queue-swr") queueSwr(r);
    else if (c == "queue-limit") queueLimit(r);
    else if (c == "mox-queue") moxQueue(r);
    else if (c == "queue-pause") queuePause(r);
    else if (c == "slowest-text") slowest(r, true);
    else if (c == "slowest-paddle") slowest(r, false);
    else if (c == "contest-gaps") contestGaps(r);
    else if (c == "text-high-swr") textSwr(r);
    else if (c == "text-time-limit") textLimit(r);
    else if (c == "mox-and-key") moxAndKey(r);
    else if (c == "mox-and-paddle") moxAndPaddle(r);
    else if (c == "mox-fold") moxFold(r);
    else if (c == "mox-usb-key") moxUsbKey(r);
    else if (c == "mox-tap") moxTap(r);
    else if (c == "foot-timeout") footTimeout(r);
    else if (c == "link-silent") linkSilent(r);
    else if (c == "old-readings") oldReadings(r);
    else if (c == "line-sticks") lineSticks(r);
    else if (c == "type-while-stopped") typeWhileStopped(r);
    else if (c == "stalled") stalledThread(r);
    else if (c == "lift") liftAfterQuiet(r);
    else if (c == "send-again") sendAgain(r);
    else if (c == "stuck-line") stuckLine(r);
    else if (c == "settings") settingsKept(r);
    else if (c == "mox-after") moxAfterTrip(r);
    else if (c == "fold") fold(r, false);
    else if (c == "fold-floor") fold(r, true);
    else if (c == "keyjack-tx-off") keyJackBlocked(r, By::TxOff);
    else if (c == "keyjack-inhibit") keyJackBlocked(r, By::Inhibit);
    else if (c == "foot-tx-off") footBlocked(r, By::TxOff);
    else if (c == "foot-inhibit") footBlocked(r, By::Inhibit);
    else if (c == "text-tx-off") textBlocked(r, By::TxOff);
    else if (c == "text-inhibit") textBlocked(r, By::Inhibit);
    else if (c == "text-convert") textBlocked(r, By::Convert);
    else if (c == "text-typing") typingRefused(r);
    else if (c == "text-last-check") lastCheck(r);
    else if (c == "text-correct") correctCall(r);
    else if (c == "text-timing") typedTiming(r);
    else if (c == "held-refuses") heldRefuses(r);
    else if (c == "stuck-tx-off") stuckBlocked(r);
    else if (c == "pa-switch") paSwitchKept(r);
    else if (c == "tx-off-reconnect") blockedReconnect(r);
    else if (c == "tx-off-silent") blockedSilent(r);
    else if (c == "startup-inhibit") startupInhibit(r);
    else if (c == "other-locks") otherLocks(r);
    else if (c == "tx-off-early") blockedEarly(r);
    else if (c == "p2-tx-off") p2Blocked(r);
    else if (c == "p2-refused") p2Refused(r);
    else if (c == "leave-cw") leaveCw(r);
    else if (c == "leave-cw-stopped") leaveCwStopped(r);
    else if (c == "eleven-text") elevenText(r);
    else if (c == "p2-text") p2Text(r);
    else if (c == "connect-frames") connectFrames(r);
    else if (c == "end-tx-off") endWithKey(r, End::TxOff);
    else if (c == "end-inhibit") endWithKey(r, End::Inhibit);
    else if (c == "end-trip") endWithKey(r, End::Trip);
    else if (c == "end-limit") endWithKey(r, End::Limit);
    else if (c == "held-stopped") heldStopped(r);
    else if (c == "stuck-held") heldLineHigh(r);
    else if (c == "live-key") liveKey(r);
    else if (c == "foot-bounces") footBounces(r);
    else if (c == "lock-order") lockOrder(r);
    else if (c == "typing-again") typingAgain(r);
    else if (c == "host-keyed") hostKeyed(r);
    else if (c == "zero-text") zeroText(r);
    else if (c == "zero-key") zeroKey(r);
    else if (c == "zero-tune") zeroTune(r);
    else if (c == "zero-fold") zeroFold(r);
    else if (c == "zero-connect") zeroConnect(r);
    else if (c == "zero-p2") zeroP2(r);
    else if (c.rfind("lna-", 0) == 0) autoLna(r, c.substr(4));
    else return 2;

    std::printf("cw_protection %s: %d checks, %d failed\n", argv[1], checks, failures);
    std::fflush(stdout);
    st.abortCw();
    tmp.remove();
    std::_Exit(failures ? 1 : 0);             // the engine's own quit order is EngineHost's
}

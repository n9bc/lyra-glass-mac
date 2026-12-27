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
// In CW the filter pins stay on VFO A's receive row, so split across filters is a lock
// for CW and the KEY jack, not for MOX; and no pin moves while anything is on the air.
//
// No radio: no socket is opened and the watts are made up.  Settings are in a
// temporary folder.
// The gap-* cases are skipped if all that failed is late edges on a virtual Mac whose own
// timers are late (bare_timer.h).
//   ctest --test-dir build -R '^cw_protection'

#include "bands.h"
#include "bare_timer.h"
#include "bridge/panel_objects.h"
#include "bandmemory.h"
#include "hl2_stream.h"
#include "engine/TxController.h"
#include "mcp/McpEngine.h"
#include "mcp/McpEngineTxPort.h"
#include "memorystore.h"
#include "prefs.h"
#include "rig/RigScope.h"
#include "tci_server.h"
#include "tx/CwKeyer.h"
#include "wire/CMaster.h"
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
#ifdef __APPLE__
#include <sys/resource.h>
#endif

// A TCI client without a socket: only a server makes one otherwise.
#include "net/TcpSocket.h"
#define private public
#include "net/WebSocket.h"
#undef private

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
// MOX as it is asked for, before the radio has it.
template <auto M> struct Asked {
    friend bool askedOf(HL2Stream &s) { return s.*M; }
};
bool askedOf(HL2Stream &);
template struct Asked<&HL2Stream::requestedMox_>;

// One element of text, as the keyer's thread gives it.
template <auto F> struct CwxKey {
    friend bool elementOf(HL2Stream &s, bool down) { return (s.*F)(down); }
};
bool elementOf(HL2Stream &, bool down);
template struct CwxKey<&HL2Stream::setCwxKey>;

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
// Until that is so, but not later than `ms`.
static bool within(int ms, const std::function<bool()> &is) {
    QElapsedTimer t; t.start();
    while (!is() && t.elapsed() < ms) spin(1);
    return is();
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
    double fwdW = kFwdW;            // what it makes with RF on
    double slowMs = 0;              // its power readings follow that so late: the time constant
    double shownW = 0;              // and are here now
    bool overload = false;          // the converter clips
    // The readings as an element starts and as it ends say the opposite.
    enum class Edge { True, LooksBad, LooksGood } edge = Edge::True;
    enum class Late { None, Fwd, Rev } late = Late::None;   // one reading behind the other
    std::deque<std::pair<int, int>> sent;   // forward and reverse, the last kErrMs
    bool rf = false;
    int rfSamples = 0;              // cycles with RF on
    double rfMs = -1e9;             // the last of them
    int relayMoves = 0;             // cycles with tr_disable set
    double ms = 0, owedMs = 0, rfOnMs = 0, patternMs = 0;
    double hangMs = 0, downMs = -1e9;   // CW hang on the PTT line; when a key was last down
    QElapsedTimer wall;
    int tickMs = 5;                 // about this much arrives in one bunch
    HL2Stream *stream = nullptr;
    lyra::wire::Ep6RecvThread *ep6 = nullptr;
    bool ditsOnly = false;
    bool ring = false;              // keyed by hand on the dash contact
    bool quiet = false;             // MOX outside CW with nobody speaking: no carrier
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
    int moxOns = 0, moxOffs = 0;    // times it came, and went
    double keyRfMs = -1e9;          // a key at the radio was last on the air
    int keyRf = 0;                  // cycles with that, a full carrier
    int pins = -1;                  // the filter pins, as the radio was last told
    int hotPins = 0;                // times they moved with a key on the air
    bool paAtPins = false;          // the PA was on as they last moved
    bool losePins = false;          // the next datagram that moves them is lost
    static constexpr double kRelayMs = 15;   // what a filter's relay needs
    int aloneRf = 0;                // cycles with a key on the air and no MOX
    int relayRf = 0;                // cycles with a key on the air before it has settled
    int mutedText = 0;              // cycles of text's marks that went out without the PA
    double textMs = 1e18;           // this mark began: the next datagram has it
    double pinsMs = -1e9, paOnMs = -1e9, paOffMs = -1e9, moxOnMs = -1e9;
    // A key or text is on the air: the radio keys itself.
    bool keysItself() const {
        const auto *p = lyra::wire::prn;
        const bool pa = wired ? told.run && told.pa : (lyra::wire::ApolloTuner & 0x08) != 0;
        return pa && (jack || dash || (p->tx[0].cwx && (wired ? told.cw : bool(p->cw.cw_enable))));
    }
    void hear(const std::uint8_t *payload) {
        for (int half = 0; losePins && half < 2; ++half) {
            const std::uint8_t *cc = payload + 512 * half + 3;
            if (((cc[0] >> 1) & 0x3f) == 0x00 && pins != cc[2] >> 1) { losePins = false; return; }
        }
        for (int half = 0; half < 2; ++half) {
            const std::uint8_t *cc = payload + 512 * half + 3;
            const bool mox = cc[0] & 1;
            if (told.mox && !mox) { moxOffMs = ms; ++moxOffs; }
            if (!told.mox && mox) { moxOnMs = ms; ++moxOns; }
            told.mox = mox;
            const int address = (cc[0] >> 1) & 0x3f;
            if (address == 0x09) {
                const bool pa = (cc[2] & 0x08) != 0;
                if (pa != told.pa) (pa ? paOnMs : paOffMs) = ms;
                told.pa = pa;
            }
            if (address == 0x00 && pins != cc[2] >> 1) {
                if (pins >= 0 && keysItself()) ++hotPins;
                pins = cc[2] >> 1;
                pinsMs = ms;
                paAtPins = told.pa;
            }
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
        static char samples[1008] = {};               // text's key is in them, as the app sends it
        const char bits = p->cw.cw_enable ? char(p->tx[0].cwx_ptt << 3 | p->tx[0].cwx) : 0;
        for (int i = 0; wired && i < 126; ++i) samples[8 * i + 5] = samples[8 * i + 7] = bits;
        for (; wired && nextMs <= ms; nextMs += kDatagramMs) lyra::wire::write_main_loop_hl2(samples);
        const bool pa = wired ? told.run && told.pa : (lyra::wire::ApolloTuner & 0x08) != 0;
        const bool key = jack || dash;
        const bool textKey = p->tx[0].cwx && (wired ? told.cw : bool(p->cw.cw_enable));
        const bool moxCarrier = (wired ? told.mox : bool(lyra::wire::XmitBit)) && txMode != 3 && txMode != 4;
        rf = pa && (key || textKey || (moxCarrier && !quiet));
        if (pa && key) { ++keyRf; keyRfMs = ms; }
        if (pa && key && !told.mox) ++aloneRf;
        if (pa && (key || textKey) && ms - pinsMs < kRelayMs) ++relayRf;
        textMs = textKey ? std::min(textMs, ms) : 1e18;
        if (!pa && nextMs - kDatagramMs > textMs) ++mutedText;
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
                if (at < e.ms) { (ring ? dash : jack) = e.down; left = e.ms - at; break; }
                at -= e.ms;
            }
        }
        const bool before = rf;
        const int bits = gateware();
        if (rf && !before) rfOnMs = ms;
        const bool atEdge = rf && (ms - rfOnMs < kErrMs || left <= kErrMs);
        const double now = edge == Edge::True || !atEdge ? swr : edge == Edge::LooksBad ? 50.0 : 1.0;
        const double rho = (now - 1.0) / (now + 1.0);
        const double makes = rf ? fwdW : 0;
        shownW = slowMs > 0 ? shownW + (makes - shownW) * (1 - std::exp(-cycleMs / slowMs)) : makes;
        sent.emplace_back(rawFor(shownW), rawFor(shownW * rho * rho));
        while (sent.size() > size_t(kErrMs / cycleMs) + 1) sent.pop_front();
        if (frames) {                                 // overload, forward, reverse, supply
            header(0x00 | bits, overload ? 0x0100 : 0, 0);
            header(0x08 | bits, 0, (late == Late::Fwd ? sent.front() : sent.back()).first);
            header(0x10 | bits, (late == Late::Rev ? sent.front() : sent.back()).second, 0);
            header(0x18 | bits, 0, 0);
        }
        if (rf) { ++rfSamples; rfMs = ms; }
    }
    double cycleMs() const { return 4 * 19 * 1000.0 / (48000 << rateBitsOf(*stream).load()); }
    // The frames of the next `forMs`, all at once.  A frame carries 19 samples of
    // each of the four receivers.
    void run(double forMs) {
        const double cycleMs = this->cycleMs();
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
    std::atomic<size_t> count{0};                     // and this is for while it does
    std::chrono::steady_clock::time_point from;
    bool was = false;
    void listen(HL2Stream &st) {
        from = std::chrono::steady_clock::now();
        st.setCwEdgeHook([this](bool key, bool) {
            if (key == was) return;
            was = key;
            list.emplace_back(std::chrono::duration<double, std::milli>(
                std::chrono::steady_clock::now() - from).count(), key);
            count = list.size();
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

// Protocol 2: text that comes in the moment MOX has gone off is a new one, with MOX and
// its carrier.  The keyer's thread ends the old run and starts the new one before this
// thread gets to either; to have that every time, this thread waits for it there.
static void p2TextAfterMox(Rig &r) {
    r.radio.tick.stop();                              // it is the other radio's
    int tone = -1;
    HL2Stream::TxControl tx;
    tx.setCwCarrier = [&tone](int t) { tone = t; };
    r.st.registerTxControl(tx);
    r.st.setP2CwHost(true);
    r.mode(kCwu);
    spin(100);
    std::atomic<int> starts{0};
    std::atomic<bool> held{false};
    r.st.setCwEdgeHook([&](bool, bool ptt) { if (ptt && !held.exchange(ptt)) ++starts; else held = ptt; });
    bool again = false;
    int restarts = 0;
    // Behind the stream's own slot, which has just ended the old text.
    QObject::connect(&r.st, &HL2Stream::moxActiveChanged, &r.st, [&](bool on) {
        if (on || !std::exchange(again, false)) return;
        const int before = starts;
        CHECK(r.st.sendCw("PARIS"));
        QElapsedTimer t; t.start();
        while (starts == before && t.elapsed() < 2000) QThread::msleep(1);
        restarts += starts - before;
    });
    const std::string name = caseName;
    for (const bool own : {true, false}) {            // whose MOX the old text had
        for (int i = 0; i < 5; ++i) {
            const std::string in = name + (own ? ", its own MOX" : ", the operator's MOX");
            caseName = in.c_str();
            if (!own) { r.st.requestMox(true); spin(150); }
            sendText(r, 25);
            spin(300 + 7 * i);
            CHECK(r.st.moxActive() && tone >= 0);
            again = true;
            restarts = 0;
            r.st.requestMox(false);
            spin(300);
            SAME(restarts, 1);
            CHECK(r.st.cwKeyerBusy());
            CHECK(r.st.moxActive() && tone >= 0);
            QElapsedTimer t; t.start();
            while (r.st.cwKeyerBusy() && t.elapsed() < 6000) spin(1);
            CHECK(t.elapsed() > 1200);                // all of it: PARIS takes 2 s
            spin(200);
            CHECK(!r.st.moxActive() && tone == -1);   // and MOX goes with it
        }
    }
    // What the old text still had on its way doesn't raise MOX again, however late it
    // comes: here the keyer goes on for as long as MOX takes to go off.
    caseName = "p2-text-after-mox, elements";
    for (int i = 0; i < 5; ++i) {
        sendText(r, 60);
        spin(300 + 7 * i);
        CHECK(r.st.moxActive());
        int raised = 0;
        const auto link = QObject::connect(&r.st, &HL2Stream::moxIntentPulse, &r.st, [&] { ++raised; });
        r.st.requestMox(false);
        for (int k = 0; k < 4; ++k) { elementOf(r.st, k & 1); QCoreApplication::processEvents(); }
        spin(600);
        QObject::disconnect(link);
        SAME(raised, 0);
        CHECK(!r.st.moxActive() && !r.st.cwKeyerBusy() && tone == -1);
    }
    r.st.setCwEdgeHook({});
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

// ---- Filters --------------------------------------------------------------

using lyra::engine::txrules::Source;
using lyra::oc::OcAccessory;
constexpr int kLsb = 0;
constexpr quint32 k60 = 5357000, k40 = 7030000, k30 = 10110000, k20 = 14030000, k17 = 18080000;
constexpr int kRow80 = 1, kRow40 = 3, kRow20 = 5;
static const char *const kFilterText =
    "CW split needs both VFOs on the same filter. Turn split off, or move VFO A to the transmit band.";
static const char *const kXitText =
    "XIT puts transmit on another filter. Turn XIT off, or make it smaller.";
static const char *const kChangeText =
    "Stop transmitting first. That change would switch the filters.";

// Every move of the pins, and those that came with a carrier on the air or the MOX bit
// out.  MOX moves them itself, before its bit goes out and after it is gone.
struct PinWatch {
    Rig &r;
    int moves = 0, hot = 0;
    QMetaObject::Connection link;
    explicit PinWatch(Rig &rig) : r(rig) {
        link = QObject::connect(&r.st, &HL2Stream::ocBitsChanged, &r.st, [this](int) {
            ++moves;
            if (!r.radio.wired && (lyra::wire::XmitBit || r.radio.keysItself())) ++hot;
        });
    }
    ~PinWatch() { QObject::disconnect(link); }
    int hotMoves() const { return hot + r.radio.hotPins; }
};

// VFO A on `a`, transmitting on VFO B, `b`.
static void splitAt(Rig &r, quint32 a, quint32 b) {
    r.st.setSplitEnabled(false);
    r.st.setRx1FreqHz(a);
    r.st.setVfoBHz(b);
    r.st.setSplitEnabled(true);
    CHECK(r.st.rx1FreqHz() == a && r.st.txFreqHz() == b && r.st.splitEnabled());
}
static void simplexAt(Rig &r, quint32 hz) {
    r.st.setSplitEnabled(false);
    r.st.setRx1FreqHz(hz);
    CHECK(r.st.rx1FreqHz() == hz && r.st.txFreqHz() == hz);
}
// Is CW held back here?  A key in the jack, then text, each with its RF.
static void cwHeldBack(Rig &r, bool held, const char *why = kFilterText) {
    spin(200);                                        // past the wait for the filter
    CHECK(paBit() == !held);
    r.radio.key(true);
    CHECK((r.radio.rfDuring(200) > 0) == !held);
    REFUSED(held ? why : "");
    r.radio.key(false);
    spin(700);
    CHECK(r.st.sendCw("E") == !held);
    CHECK((r.radio.rfDuring(200) > 0) == !held);
    REFUSED(held ? why : "");
    spin(700);
}

// Which pairs of frequencies need another filter, by the transmit rows.
static void filterRows(Rig &r) {
    PinWatch pins(r);
    r.mode(kCwu);
    r.st.setCwKeyerSpeedWpm(40);
    r.st.setOcAccessory(OcAccessory::N2adr);
    const std::string name = caseName;
    const auto pair = [&](const char *what, quint32 a, quint32 b, bool held) {
        const std::string in = name + ", " + what + ", " + std::to_string(a) + " / " + std::to_string(b);
        caseName = in.c_str();
        splitAt(r, a, b);
        cwHeldBack(r, held);
        r.st.setSplitEnabled(false);                  // that is all it takes
        CHECK(paBit());
        REFUSED("");
        caseName = "rows";
    };
    pair("N2ADR", k40, k20, true);
    pair("N2ADR", k20, k40, true);
    pair("N2ADR", k40, k30, true);
    pair("N2ADR", k20, k17, true);
    pair("N2ADR", k60, k40, false);                   // one filter for both
    pair("N2ADR", k30, k20, false);
    pair("N2ADR", k17, 21030000, false);
    pair("N2ADR", 24900000, 28030000, false);
    pair("N2ADR", k20, 14060000, false);

    r.st.setOcAccessory(OcAccessory::Off);
    pair("outputs off", k40, k20, false);

    r.st.setOcAccessory(OcAccessory::N2adr);
    r.st.ocControl()->setTxMaskA(kRow40, 0x08);       // as 20 m; the receive rows differ
    r.st.noteOcGridEdited();
    CHECK(r.st.ocAccessory() == OcAccessory::Custom);
    pair("Custom, one transmit row", k40, k20, false);
    r.st.ocControl()->setTxMaskA(kRow40, 0x18);
    r.st.noteOcGridEdited();
    pair("Custom, two", k40, k20, true);
    // The table itself can be what changes, with the key up.
    splitAt(r, k40, k20);
    CHECK(!paBit());
    r.st.ocControl()->setTxMaskA(kRow40, 0x08);
    r.st.noteOcGridEdited();
    CHECK(paBit());
    r.st.setOcAccessory(OcAccessory::N2adr);
    CHECK(!paBit());
    r.st.setFilterBoardEnabled(false);
    CHECK(!paBit());                                  // the pins move: not before they are there
    spin(200);
    CHECK(paBit());
    r.st.setFilterBoardEnabled(true);
    CHECK(!paBit());
    SAME(pins.hotMoves(), 0);
    CHECK(pins.moves > 0);
    SAME(r.timeouts, 0);
}

// RIT moves no transmit frequency.  XIT does, and off the end of a band it leaves the row.
static void filterOffsets(Rig &r) {
    PinWatch pins(r);
    r.mode(kCwu);
    r.st.setOcAccessory(OcAccessory::N2adr);
    simplexAt(r, 14348000);
    r.st.setRitOffsetHz(9000);
    r.st.setRitEnabled(true);
    cwHeldBack(r, false);
    r.st.setXitOffsetHz(1000);
    r.st.setXitEnabled(true);
    cwHeldBack(r, false);
    r.st.setXitOffsetHz(9000);                        // 14.357: no filter there
    cwHeldBack(r, true, kXitText);
    r.mode(kUsb);                                     // it goes with CW as the other does
    REFUSED("");
    r.mode(kCwu);
    CHECK(!r.st.sendCw("E"));
    REFUSED(kXitText);
    r.st.setXitOffsetHz(1000);
    REFUSED("");
    r.st.setXitOffsetHz(9000);
    r.st.setXitEnabled(false);
    CHECK(paBit());
    REFUSED("");
    splitAt(r, k40, k20);
    r.st.setXitEnabled(true);
    cwHeldBack(r, true);
    r.st.setRx1FreqHz(k30);
    cwHeldBack(r, false);
    // Split on one filter, and only XIT leaves it.  With the VFOs apart as well, it is split.
    r.st.setXitEnabled(false);
    splitAt(r, k20, 14348000);
    r.st.setXitEnabled(true);
    cwHeldBack(r, true, kXitText);
    r.st.setRx1FreqHz(k40);
    REFUSED(kFilterText);
    r.st.setRx1FreqHz(k20);
    REFUSED(kXitText);
    SAME(pins.hotMoves(), 0);
}

// Every way that text goes in, asked for with the filters wrong.
static void filterText(Rig &r) {
    PinWatch pins(r);
    r.mode(kCwu);
    r.st.setCwKeyerSpeedWpm(40);
    r.st.setOcAccessory(OcAccessory::N2adr);
    const std::vector<std::function<void()>> ask = {
        [&] { CHECK(!r.st.sendCw("PARIS")); },
        [&] { CHECK(!r.st.sendCw("PARIS", Source::Tci)); },
        [&] { CHECK(!r.st.sendCwMacro("PARIS")); },
        [&] { r.st.cwTypeAhead("PARIS"); },
        [&] { r.st.cwQueueMessage("CQ TEST ", "N0CALL", " "); },
        [&] { r.st.cwCorrectCallsign("N0CALL"); },
    };
    for (size_t i = 0; i < ask.size(); ++i) {
        std::printf("info: way %d\n", int(i));
        splitAt(r, k40, k20);
        REFUSED("");
        ask[i]();
        REFUSED(kFilterText);
        CHECK(!r.st.cwKeyerBusy());
        SAME(r.radio.rfDuring(300), 0);
        r.st.setRx1FreqHz(k20);                       // VFO A to the transmit band
        REFUSED("");
        SAME(r.radio.rfDuring(500), 0);               // it isn't kept for later
        if (i == 5) continue;
        r.st.sendCw("PARIS");
        CHECK(r.radio.rfDuring(300) > 0);
        r.st.abortCw();
        spin(700);
    }
    splitAt(r, k40, k20);
    CHECK(!r.st.sendCw("PARIS", Source::Mcp));        // it tells its client
    REFUSED("");
    CHECK(!mayKeyOf(r.st));                           // and past every gate, the last check
    r.st.applyRemoteCw(true, true);
    SAME(lyra::wire::prn->tx[0].cwx, 0);
    r.st.applyRemoteCw(false, false);
    // One lock more, and one less: the text follows what is in the way.
    r.st.sendCw("E");
    REFUSED(kFilterText);
    r.st.setTxEnabled(false);
    REFUSED("TX is off. Turn it on to transmit.");
    r.st.setTxEnabled(true);
    SAME(r.radio.rfDuring(300), 0);
    CHECK(!paBit());
    SAME(pins.hotMoves(), 0);
}

// A key in the KEY jack, whatever the mode: the radio would send it.
static void filterKeyJack(Rig &r) {
    PinWatch pins(r);
    r.st.setOcAccessory(OcAccessory::N2adr);
    r.st.setCwHangDelayMs(0);
    const std::string name = caseName;
    for (const int mode : {kCwu, kCwl, kLsb, kUsb}) {
        for (const bool ring : {false, true}) {
            const std::string in = name + ", mode " + std::to_string(mode) + (ring ? ", ring" : ", tip");
            caseName = in.c_str();
            timeoutSecOf(r.st) = mode == kCwu ? kLimitSec : 600;   // a key that is held back runs no limit
            r.mode(mode);
            splitAt(r, k40, k20);
            spin(100);
            REFUSED("");
            bool &key = ring ? r.radio.dash : r.radio.jack;
            key = true;
            SAME(r.radio.rfDuring(mode == kCwu ? (kLimitSec + 1) * 1000 : 300), 0);
            REFUSED(kFilterText);
            CHECK(!r.st.moxActive() && !paBit());
            key = false;
            spin(400);
            REFUSED(kFilterText);                     // it still is so
            r.st.setSplitEnabled(false);
            REFUSED("");
            CHECK(paBit());                           // at once: the key is up
            key = true;
            CHECK(r.radio.rfDuring(200) > 0);
            key = false;
            spin(mode == kCwu ? 2500 : 700);          // the over with that key is done
        }
    }
    // Where the foot switch keys MOX, a key's tip is still told from it.
    caseName = "filter-keyjack, foot switch on";
    r.st.setHwPttEnabled(true);
    r.mode(kLsb);
    splitAt(r, k40, k20);
    r.radio.key(true);
    SAME(r.radio.rfDuring(400), 0);
    CHECK(!r.st.moxActive() && !paBit());
    REFUSED(kFilterText);
    r.radio.key(false);
    spin(400);
    SAME(r.timeouts, 0);
    SAME(pins.hotMoves(), 0);
}

// The filters come right with a key held: it may not go on the air in the middle.
static void filterEnds(Rig &r) {
    r.radio.wire();
    PinWatch pins(r);
    const std::string name = caseName;
    struct End { const char *what; std::function<void()> now; };
    const std::vector<End> ends = {
        {"split off", [&] { r.st.setSplitEnabled(false); }},
        {"VFO A moved", [&] { r.st.setRx1FreqHz(k20); }},
        {"VFO B moved", [&] { r.st.setVfoBHz(k40); }},
        {"outputs off", [&] { r.st.setFilterBoardEnabled(false); }},
        {"table edited", [&] { r.st.ocControl()->setTxMaskA(kRow40, 0x08); r.st.noteOcGridEdited(); }},
    };
    for (const int mode : {kCwu, kLsb}) {
        for (size_t i = 0; i < ends.size(); ++i) {
            const bool ring = i & 1;
            const std::string in = name + ", " + ends[i].what + ", mode " + std::to_string(mode);
            caseName = in.c_str();
            r.mode(mode);
            r.st.setOcAccessory(OcAccessory::N2adr);
            splitAt(r, k40, k20);
            spin(100);
            r.radio.keyRf = 0;
            bool &key = ring ? r.radio.dash : r.radio.jack;
            key = true;
            spin(200);
            REFUSED(kFilterText);
            press(r, Way::Mox);                       // it would give the key the PA
            spin(150);
            CHECK(!r.st.moxActive() && !r.radio.told.pa);
            letGo(r, Way::Mox);
            ends[i].now();
            CHECK(!paBit());
            REFUSED(kHeldText);
            spin(400);
            for (const Way way : {Way::Mox, Way::Tune, Way::Text}) {
                if (way == Way::Text && mode != kCwu) continue;
                press(r, way);
                spin(100);
                CHECK(!r.st.moxActive() && !r.st.tuneEnabled() && !r.st.cwKeyerBusy());
                REFUSED(kKeyDownText);
                letGo(r, way);
            }
            SAME(r.radio.keyRf, 0);
            key = false;
            spin(100);
            CHECK(!paBit());                          // a paddle's gap is not yet a release
            spin(400);
            CHECK(paBit() && r.radio.told.pa);
            REFUSED("");
            key = true;
            spin(200);
            CHECK(r.radio.keyRf > 0);
            key = false;
            spin(700);
        }
    }
    caseName = "filter-ends, over a disconnect";
    // The link goes with the key held, and split is turned off before it is back.
    r.mode(kCwu);
    r.st.setOcAccessory(OcAccessory::N2adr);
    splitAt(r, k40, k20);
    r.radio.dash = true;
    spin(200);
    reconnect(r, false);
    r.st.setSplitEnabled(false);
    r.radio.keyRf = 0;
    r.radio.frames = true;
    spin(1500);
    SAME(r.radio.keyRf, 0);
    r.radio.dash = false;
    spin(700);
    CHECK(paBit());
    SAME(pins.hotMoves(), 0);
}

// Sideband with split across bands, on the wire: MOX moves the pins itself, and has the
// PA before its bit.  After it a key at the radio gets nothing.
static void filterMox(Rig &r) {
    r.radio.wire();
    PinWatch pins(r);
    r.st.setHwPttEnabled(true);
    r.st.setOcAccessory(OcAccessory::N2adr);
    r.mode(kUsb);
    const std::string name = caseName;
    double latest = -1e9;
    for (const bool split : {false, true}) {
        if (split) splitAt(r, k40, k20); else simplexAt(r, k20);
        spin(500);
        for (int i = 0; i < 24; ++i) {
            const Way way = std::array{Way::Mox, Way::Tune, Way::TwoTone, Way::Vox, Way::Tci, Way::Foot}[size_t(i % 6)];
            const std::string in = name + (split ? ", split, " : ", simplex, ") + nameOf(way);
            caseName = in.c_str();
            const int rx = split ? 0x44 : 0x48;
            SAME(r.radio.pins, rx);
            CHECK(r.radio.told.pa == !split);
            const int before = pins.moves;
            const double from = r.radio.ms;
            bool bitFirst = false;                    // the pins move before the MOX bit
            const auto order = QObject::connect(&r.st, &HL2Stream::ocBitsChanged, &r.st,
                [&](int bits) { if (bits == 0x08 && lyra::wire::XmitBit) bitFirst = true; });
            press(r, way);
            spin(200 + i);                            // another place in the round each time
            QObject::disconnect(order);
            CHECK(r.st.moxActive() && r.radio.told.mox && r.radio.told.pa);
            CHECK(!bitFirst);
            SAME(r.radio.pins, 0x08);
            SAME(pins.moves - before, 1);
            CHECK(r.radio.rfDuring(50) > 0);
            REFUSED("");
            if (split) {
                CHECK(r.radio.paOnMs > from && r.radio.paOnMs <= r.radio.moxOnMs);
                latest = std::max(latest, r.radio.paOnMs - r.radio.moxOnMs);
            }
            CHECK(r.radio.pinsMs > from && r.radio.pinsMs - r.radio.moxOnMs < 30);   // RF comes 50 ms after it
            letGo(r, way);
            spin(200);
            CHECK(!r.st.moxActive() && !r.radio.told.mox);
            SAME(r.radio.pins, rx);
            SAME(pins.moves - before, 2);
            if (split) CHECK(!r.radio.told.pa && r.radio.paOffMs - r.radio.moxOffMs <= Radio::kDatagramMs);
            CHECK(r.radio.pinsMs > r.radio.moxOffMs);
            spin(100);
        }
    }
    std::printf("info: the PA came on %.1f ms from the MOX bit at the latest\n", latest);
    caseName = "filter-mox, key under MOX";
    press(r, Way::Mox);
    spin(200);
    r.radio.key(true);                                // on the right filter: as ever
    r.radio.keyRf = 0;
    spin(100);
    CHECK(r.radio.keyRf > 0);
    letGo(r, Way::Mox);
    spin(200);
    CHECK(r.radio.keyRfMs - r.radio.moxOffMs <= Radio::kDatagramMs);
    r.radio.keyRf = 0;
    spin(300);
    SAME(r.radio.keyRf, 0);
    r.radio.key(false);
    spin(400);
    SAME(pins.hotMoves(), 0);
}

// The foot switch and MOX close behind each other: split across bands costs nothing.
static void filterFoot(Rig &r) {
    PinWatch pins(r);
    r.st.setHwPttEnabled(true);
    r.st.setOcAccessory(OcAccessory::N2adr);
    r.mode(kLsb);
    splitAt(r, k20, k40);
    for (int i = 0; i < 4; ++i) {
        spin(i * 60);
        r.radio.foot = true;
        spin(200);
        CHECK(r.st.moxActive() && r.radio.rfDuring(50) > 0);
        SAME(r.st.ocBits(), 0x04);
        REFUSED("");
        r.radio.foot = false;
        spin(110);
        CHECK(!r.st.moxActive());
        press(r, i & 1 ? Way::Mox : Way::Vox);        // inside the 250 ms of its release
        spin(100);
        CHECK(r.st.moxActive());
        REFUSED("");
        letGo(r, Way::Mox);
        spin(60);
        CHECK(!paBit());
        SAME(r.st.ocBits(), 0x48);
    }
    SAME(pins.hotMoves(), 0);
}

// While anything is on the air no change of the filters gets in.
enum class On { Mox, Tune, Key, Text };
static void filterChanges(Rig &r, On on) {
    PinWatch pins(r);
    lyra::ui::XvtrSlots xvtrs(&r.st, nullptr);
    const std::string name = caseName;
    auto &st = r.st;
    auto *oc = st.ocControl();
    const auto stored = [] {
        QSettings s;
        QString all;
        for (const QString &k : s.allKeys())
            if (k.contains("oc/") || k.contains("xvtr/") || k.endsWith("hw/filterBoard") || k.endsWith("splitEnabled")
                || k.endsWith("vfoBHz") || k.endsWith("freqHz") || k.endsWith("rx2FreqHz"))
                all += k + '=' + s.value(k).toString() + '\n';
        return all;
    };
    const auto state = [&] {
        QString s = QString("%1 %2 %3 %4 %5 %6 %7 ").arg(st.rx1FreqHz()).arg(st.vfoBHz()).arg(st.rx2FreqHz())
            .arg(st.txFreqHz()).arg(st.splitEnabled()).arg(st.filterBoardEnabled()).arg(int(st.ocAccessory()));
        for (int b = 0; b < oc->nRows(); ++b) s += QString("%1.%2 ").arg(oc->rxMaskA(b)).arg(oc->txMaskA(b));
        for (int p = 0; p < 7; ++p) s += QString::number(oc->rxPinPa(0, p));
        for (int i = 0; i < 4; ++i) s += QString("%1.%2 ").arg(xvtrs.slotEnabled(i)).arg(xvtrs.slotRfLoHz(i));
        return s;
    };
    enum class At { Simplex, Same, Across };          // Same: split on one filter
    struct Change { const char *what; At at; bool refused; std::function<void()> now; };
    const auto slot = [&](double lo, double hi) { xvtrs.setSlot(3, true, "IF", lo, hi, 0, 0, false, false); };
    const std::vector<Change> changes = {
        {"VFO A off the band", At::Simplex, true, [&] { st.setRx1FreqHz(k40); }},
        {"VFO A off the band, split", At::Same, true, [&] { st.setRx1FreqHz(k40); }},
        {"VFO B off the band", At::Same, true, [&] { st.setVfoBHz(k40); }},
        {"RX2 off the band", At::Same, true, [&] { st.setRx2FreqHz(k40); }},
        {"split on to another band", At::Simplex, true, [&] { st.setSplitEnabled(true); }},
        {"split off", At::Across, true, [&] { st.setSplitEnabled(false); }},
        {"VFO A to the other band", At::Across, true, [&] { st.setRx1FreqHz(k20); }},
        {"outputs off", At::Simplex, true, [&] { st.setFilterBoardEnabled(false); }},
        {"accessory off", At::Simplex, true, [&] { st.setOcAccessory(OcAccessory::Off); }},
        {"Yaesu table", At::Simplex, true, [&] { st.stampOcYaesuExample(); }},
        {"receive row edited", At::Simplex, true, [&] { oc->setRxMaskA(kRow20, 0x41); st.noteOcGridEdited(); }},
        {"transmit row edited", At::Simplex, true, [&] { oc->setTxMaskA(kRow20, 0x01); st.noteOcGridEdited(); }},
        {"pin action", At::Simplex, true, [&] { oc->setRxPinPa(0, 4, true); st.applyOcEdit(); }},
        {"table cleared", At::Simplex, true, [&] {
            for (int b = 0; b < oc->nRows(); ++b) { oc->setRxMaskA(b, 0); oc->setTxMaskA(b, 0); }
            st.setOcAccessory(OcAccessory::Custom);
            st.applyOcEdit();
        }},
        {"transverter slot over the band", At::Simplex, true, [&] { slot(14000000, 14350000); }},
        // These leave the pins where they are.
        {"VFO A in the band", At::Simplex, false, [&] { st.setRx1FreqHz(k20 + 5000); }},
        {"VFO A in the filter, split", At::Same, false, [&] { st.setRx1FreqHz(k20 + 5000); }},
        {"VFO B in the band", At::Same, false, [&] { st.setVfoBHz(14070000); }},
        {"another band's row", At::Simplex, false, [&] { oc->setTxMaskA(kRow80, 0x03); st.noteOcGridEdited(); }},
        {"the table there is", At::Simplex, false, [&] { st.setOcAccessory(OcAccessory::Custom); }},
        {"a slot elsewhere", At::Simplex, false, [&] { slot(222000000, 225000000); }},
    };
    const bool cw = on == On::Key || on == On::Text;
    for (const auto &c : changes) {
        if (cw && c.at == At::Across) continue;   // held back there
        const std::string in = name + ", " + c.what;
        caseName = in.c_str();
        r.mode(cw ? kCwu : kUsb);
        xvtrs.setSlot(3, false, "4", 0, 0, 0, 0, false, false);
        st.setSubEnabled(false);
        for (int p = 1; p <= 7; ++p) oc->setRxPinPa(0, p, false);
        st.setOcAccessory(OcAccessory::N2adr);
        simplexAt(r, c.at == At::Across ? k40 : k20);
        st.setVfoBHz(c.at == At::Same ? 14060000 : c.at == At::Across ? k20 : k40);
        st.setRx2FreqHz(st.vfoBHz());
        if (c.at != At::Simplex) st.setSplitEnabled(true);
        if (c.at == At::Same) st.setSubEnabled(true);
        spin(200);                                    // past the wait for the filter
        QString told;
        const auto log = QObject::connect(&st, &HL2Stream::logLine, &st,
            [&](const QString &l) { if (l.contains("refused")) told += l + '\n'; });
        pins.hot = 0;
        const QString was = state(), saved = stored();
        if (on == On::Mox) press(r, Way::Mox);
        else if (on == On::Tune) press(r, Way::Tune);
        else if (on == On::Key) r.radio.keyByHand(20);
        else sendText(r, 20);
        // A key is known within a few ms, so also without the 50 ms look.
        if (on == On::Key) pollOf(st).stop();
        spin(on == On::Key ? 25 : 150);
        c.now();
        pollOf(st).start();
        CHECK((state() == was) == c.refused);
        CHECK((stored() == saved) == c.refused);
        CHECK(told.isEmpty() == !c.refused);
        REFUSED(c.refused ? kChangeText : "");
        spin(150);
        // A band jump also stops MOX and text, and a key in the KEY jack never.
        if (c.refused && (on == On::Key || st.moxActive() || st.cwKeyerBusy())) REFUSED(kChangeText);
        SAME(pins.hot, 0);
        QObject::disconnect(log);
        r.radio.key(false);
        letGo(r, Way::Mox);
        spin(1200);                                   // a refused band jump is told once in that time
        CHECK(!st.txDisplayActive());
        REFUSED("");
        if (c.refused) {                          // on receive it is let in
            CHECK(state() == was);
            c.now();
            CHECK(state() != was);
        }
    }
    st.setXvtrSlots(nullptr);
}

// The operator is told of a refused change for as long as that is what to do about it.
static void filterTold(Rig &r) {
    auto &st = r.st;
    lyra::ui::TciServer tci(nullptr, &st, nullptr, nullptr);   // never started: no socket
    const auto line = [&](const char *s) {
        QMetaObject::invokeMethod(&tci, "onTextMessage", Qt::DirectConnection, Q_ARG(QString, QString::fromLatin1(s)));
    };
    st.setOcAccessory(OcAccessory::N2adr);
    const std::string name = caseName;

    // The routes that ask before they move anything, and a TCI program.  The key in the
    // KEY jack goes on through a refused jump.
    struct Route { const char *what; bool split; std::function<void()> now; };
    const std::vector<Route> routes = {
        {"one-click jump", false, [&] { CHECK(st.txBlocksBandJump(k40)); }},
        {"console's jump", false, [&] { CHECK(st.txBlocksJumpFrom(st.rx1FreqHz(), k40)); }},
        {"console's jump, VFO B", true, [&] { CHECK(st.txBlocksJumpFrom(st.vfoBHz(), k40)); }},
        {"TCI VFO A", false, [&] { line("vfo:0,0,7030000;"); }},
        {"TCI VFO B", true, [&] { line("vfo:0,1,7030000;"); }},
        {"TCI split", false, [&] { line("split_enable:0,true;"); }},
    };
    for (const auto &c : routes) {
        const std::string in = name + ", " + c.what;
        caseName = in.c_str();
        r.mode(kCwu);
        simplexAt(r, k20);
        st.setVfoBHz(c.split ? 14060000 : k40);
        if (c.split) st.setSplitEnabled(true);
        spin(200);                                    // past the wait for the filter
        r.radio.key(true);
        spin(150);
        c.now();
        CHECK(st.rx1FreqHz() == k20 && st.txFreqHz() == (c.split ? 14060000 : k20));
        REFUSED(kChangeText);
        spin(600);
        CHECK(r.radio.rfDuring(100) > 0);
        REFUSED(kChangeText);
        r.radio.key(false);
        spin(700);
        REFUSED("");
    }
    // RX2 alone moves no filter, and a jump on one filter switches none.
    caseName = "filter-told, no filter";
    simplexAt(r, k20);
    st.setRx2FreqHz(14060000);
    st.setSubEnabled(true);
    r.radio.key(true);
    spin(150);
    CHECK(st.txBlocksBandJump(k40, true));
    REFUSED("");
    CHECK(st.txBlocksBandJump(k30));
    REFUSED("");
    r.radio.key(false);
    spin(700);
    st.setSubEnabled(false);

    // On receive again it goes by itself, also where nothing polls the key line.
    caseName = "filter-told, clears";
    r.mode(kUsb);
    st.setVfoBHz(k40);
    for (const bool poll : {true, false}) {
        press(r, Way::Mox);
        spin(200);
        if (!poll) pollOf(st).stop();
        st.setSplitEnabled(true);
        REFUSED(kChangeText);
        spin(500);
        REFUSED(kChangeText);
        letGo(r, Way::Mox);
        spin(150);
        CHECK(!st.moxActive());
        REFUSED("");
        pollOf(st).start();
    }
    // What the operator was told of a lock, a held key or CW split stays in front.
    caseName = "filter-told, behind another";
    r.mode(kCwu);
    splitAt(r, k40, k20);
    press(r, Way::Mox);
    spin(200);
    st.setSplitEnabled(false);
    REFUSED(kChangeText);
    CHECK(!st.sendCw("E"));
    REFUSED(kFilterText);
    st.setSplitEnabled(false);
    REFUSED(kFilterText);
    letGo(r, Way::Mox);
    spin(200);
    REFUSED(kFilterText);
    r.mode(kUsb);
    press(r, Way::Mox);
    spin(200);
    st.setSplitEnabled(false);
    REFUSED(kChangeText);
    st.setTxEnabled(false);
    press(r, Way::Mox);
    REFUSED("TX is off. Turn it on to transmit.");
    letGo(r, Way::Mox);
    spin(200);
    st.setTxEnabled(true);
    REFUSED("");
    // The link goes while it shows.
    caseName = "filter-told, disconnect";
    press(r, Way::Mox);
    spin(200);
    st.setSplitEnabled(false);
    REFUSED(kChangeText);
    st.close();
    spin(200);
    REFUSED("");
}

// CW's split text is about CW: outside it only a key in the KEY jack brings it up.
static void filterLeaveCw(Rig &r) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::N2adr);
    st.setCwHangDelayMs(0);
    r.mode(kCwu);
    splitAt(r, k40, k20);
    CHECK(!st.sendCw("E"));
    REFUSED(kFilterText);
    r.mode(kCwl);                                     // still CW
    REFUSED(kFilterText);
    for (const int mode : {kUsb, kLsb, kDigu}) {
        r.mode(kCwu);
        CHECK(!st.sendCw("E"));
        REFUSED(kFilterText);
        r.mode(mode);
        REFUSED("");
        spin(200);
        REFUSED("");
        st.cwTypeAhead("E");                          // no CW here: nothing was refused
        st.cwQueueMessage("CQ ", "N0CALL", "");
        st.cwCorrectCallsign("N0CALL");
        st.sendCw("E");
        REFUSED("");
        st.setVfoBHz(k17);                            // from one mismatch to another
        st.setVfoBHz(k20);
        press(r, Way::Mox);
        spin(150);
        CHECK(st.moxActive());
        REFUSED("");
        letGo(r, Way::Mox);
        spin(150);
        REFUSED("");
        r.radio.key(true);
        SAME(r.radio.rfDuring(150), 0);
        REFUSED(kFilterText);
        r.radio.key(false);
        spin(kUpMs);
        REFUSED(kFilterText);
    }
    // Another lock's text stays.
    r.mode(kCwu);
    st.setTxEnabled(false);
    st.sendCw("E");
    REFUSED("TX is off. Turn it on to transmit.");
    r.mode(kUsb);
    REFUSED("TX is off. Turn it on to transmit.");
}

// The pins take their turn on the way to the radio, one of them can be lost, and then a
// relay moves.  Until that is over nothing at the radio keys: not the KEY jack, and text
// waits.  MOX doesn't, as it waits for them itself.  The pins move as split ends, or with
// VFO A alone.
static void filterSettle(Rig &r, bool split) {
    r.radio.wire();
    auto &st = r.st;
    auto &radio = r.radio;
    st.setOcAccessory(OcAccessory::N2adr);
    st.setCwHangDelayMs(0);
    st.setCwKeyerSpeedWpm(40);
    st.setHwPttEnabled(true);
    const std::string name = caseName;
    {
        const auto in = [&](const char *what) {
            static std::string s;
            s = name + ", " + what;
            caseName = s.c_str();
        };
        const auto before = [&](int mode, int i) {
            r.mode(mode);
            if (split) splitAt(r, k40, k20); else simplexAt(r, k40);
            spin(400 + i);
            SAME(radio.pins, 0x44);
            CHECK(radio.told.pa == !split);
            radio.relayRf = radio.hotPins = radio.mutedText = 0;
        };
        in("no key");
        for (int i = 0; i < 16; ++i) {
            before(kCwu, i);
            radio.losePins = i & 1;
            st.setRx1FreqHz(k20);
            spin(250);
            SAME(radio.pins, 0x48);
            CHECK(!radio.paAtPins && radio.told.pa && radio.paOnMs - radio.pinsMs >= Radio::kRelayMs);
            CHECK(!radio.losePins);
            REFUSED("");
        }
        in("a key closes");
        for (int i = 0; i < 10; ++i) {
            before(kCwu, i);
            st.setRx1FreqHz(k20);
            spin(4 + 5 * i);                          // after the datagram with the PA off
            bool &key = i & 1 ? radio.dash : radio.jack;
            key = true;
            SAME(radio.rfDuring(400), 0);             // not from the middle on, either
            REFUSED(kHeldText);
            press(r, Way::Mox);                       // it would give the key the PA
            spin(100);
            CHECK(!st.moxActive());
            letGo(r, Way::Mox);
            SAME(radio.rf, 0);
            key = false;
            spin(kUpMs + 100);
            REFUSED("");
            CHECK(radio.told.pa);
            key = true;
            CHECK(radio.rfDuring(150) > 0);
            key = false;
            spin(600);
            SAME(radio.relayRf + radio.hotPins, 0);
        }
        in("MOX at once with a key that closed");
        before(kUsb, 0);
        st.setRx1FreqHz(k20);
        spin(10);
        radio.key(true);
        spin(15);
        press(r, Way::Mox);
        SAME(radio.rfDuring(200), 0);
        CHECK(!st.moxActive());
        letGo(r, Way::Mox);
        radio.key(false);
        spin(700);
        in("text");
        const std::vector<std::function<void()>> ways = {
            [&] { st.sendCw("PARIS"); }, [&] { st.cwTypeAhead("PARIS"); }, [&] { st.cwQueueMessage("PA", "RI", "S"); }};
        int whole = 0;
        for (int i = 0; i < 9; ++i) {
            before(kCwu, i);
            if (!i) {                                 // what all of it is, with nothing in the way
                simplexAt(r, k20);
                spin(500);
                radio.relayRf = 0;
                st.sendCw("PARIS");
                whole = radio.rfDuring(2100);
                before(kCwu, i);
            }
            st.setRx1FreqHz(k20);
            if (i >= 6) spin(20);
            ways[size_t(i % 3)]();
            REFUSED("");
            CHECK(radio.rfDuring(300) > 0);           // and soon
            spin(1900);
            SAME(radio.mutedText, 0);
            SAME(radio.relayRf + radio.hotPins, 0);
            CHECK(!st.cwKeyerBusy());
        }
        const int from = radio.rfSamples;
        before(kCwu, 0);
        st.setRx1FreqHz(k20);
        st.sendCw("PARIS");
        spin(2200);
        std::printf("info: %d cycles of RF, whole %d\n", radio.rfSamples - from, whole);
        CHECK(std::abs(radio.rfSamples - from - whole) <= whole / 10);   // mutedText has the first dit
        before(kCwu, 0);                              // stopped while it waits
        st.setRx1FreqHz(k20);
        st.sendCw("PARIS");
        spin(5);
        st.abortCw();
        SAME(radio.rfDuring(400), 0);
        CHECK(!st.cwKeyerBusy());
        in("an element from elsewhere");
        before(kCwu, 0);
        st.setRx1FreqHz(k20);
        spin(10);
        st.applyRemoteCw(true, true);
        SAME(radio.rfDuring(250), 0);
        st.applyRemoteCw(false, false);
        spin(20);
        st.applyRemoteCw(true, true);
        CHECK(radio.rfDuring(60) > 0);
        st.applyRemoteCw(false, false);
        spin(500);
        // MOX and all that comes through it, at once and as fast as ever.
        for (int i = 0; i < 18; ++i) {
            const Way way = std::array{Way::Mox, Way::Tune, Way::Vox, Way::Tci, Way::Foot, Way::Mox}[size_t(i % 6)];
            in(nameOf(way));
            before(kUsb, i);
            if (i % 6 == 5) {                         // just after the foot switch
                radio.foot = true;
                spin(150);
                radio.foot = false;
                spin(split ? 300 : 100);              // as split ends, it still counts as a key
                radio.relayRf = radio.hotPins = 0;
            }
            st.setRx1FreqHz(k20);
            if (i >= 6) spin(5 * (i % 6) + 5);
            const double at = radio.ms;
            press(r, way);
            while (!st.moxActive() && radio.ms - at < 400) spin(1);
            CHECK(radio.ms - at < (way == Way::Foot ? 170 : 110));   // 15 + 50 ms, and the switch's 50
            CHECK(radio.told.mox && radio.told.pa && radio.paOnMs <= radio.moxOnMs);
            SAME(radio.pins, 0x08);
            REFUSED("");
            spin(150);                                // past the wait
            CHECK(st.moxActive() && radio.told.pa);
            letGo(r, way);
            spin(200);
            CHECK(!st.moxActive() && radio.told.pa);  // one frequency: the PA is there
            REFUSED("");
        }
    }
    // The line stays high through a long CW hang: that is no held key.
    const std::string hang = name + ", hang";
    caseName = hang.c_str();
    st.setCwHangDelayMs(900);
    radio.hangMs = 900;
    r.mode(kCwu);
    simplexAt(r, k40);
    spin(500);
    radio.keyByHand(25);
    spin(800);
    radio.key(false);
    spin(650);                                        // the band can change again
    st.setRx1FreqHz(k20);
    CHECK(st.rx1FreqHz() == k20);
    for (int i = 0; i < 20; ++i) { spin(10); REFUSED(""); }
    CHECK(radio.told.pa);
}

// A press that is called off on its way.  Which of two cases it is, Lyra's own MOX bit says
// as it is called off, and never the RF.  Not set yet: the radio never hears of MOX, and
// there is no RF at all.  Set: the switching goes to its end, with MOX and the PA on, so a
// key that is down has them too.  Then the radio hears of MOX once and of its end once, and
// the RF is over in time.  And no key is ever on the air without MOX.
static void filterMoxCalledOff(Rig &r, bool split) {
    auto &st = r.st;
    auto &radio = r.radio;
    // What is left of the sequence once it is called off, 73 ms at most.  And for the way to
    // the radio 27: a datagram (3 ms), a bunch of the radio's frames (5 ms) before and after,
    // and timers a little late.  No more for a Mac that is busy: RF that lasts longer is a
    // fault, whatever the cause.
    const int leftMs = st.rfDelayMs() + st.spaceMoxDelayMs() + st.txStopDelayMs();
    SAME(leftMs, 73);                                 // longer delays are a longer tail: not unnoticed
    const double limitMs = leftMs + 27;
    int seen[2][2][2] = {};                           // with a key down: MOX's bit, Tune, dash contact
    double worst = 0, worstHere = 0;
    for (const bool late : {false, true}) {           // in mox_delay, or in rf_delay
        for (int i = 0; i < 20; ++i) {
            r.mode(kUsb);
            if (split) splitAt(r, k40, k20); else simplexAt(r, k40);
            spin(300 + i);
            // 5 ms after VFO A moved, or as the wait for that is about to end.
            if (!split) {
                st.setRx1FreqHz(k20);
                spin(i < 12 ? 5 : 40 + 6 * (i - 12));
            }
            const bool held = !radio.told.pa && !paBit();         // and it isn't on its way
            if (split) CHECK(held);
            CHECK(!radio.told.mox && !radio.rf);
            radio.aloneRf = 0;
            const int rf = radio.rfSamples, ons = radio.moxOns, offs = radio.moxOffs;
            const bool tune = i & 1, ring = i & 2;
            press(r, tune ? Way::Tune : Way::Mox);
            spin(1 + i % 10);
            bool &key = ring ? radio.dash : radio.jack;
            // Where nothing is held a key is on the air by itself, and that is as it should be.
            const bool pressed = held && !lyra::wire::XmitBit;
            key = pressed;
            spin(1);
            if (late) {
                CHECK(within(500, [] { return lyra::wire::XmitBit != 0; }));
                spin(8 * (i / 4));
            }

            const bool bit = lyra::wire::XmitBit != 0;
            const bool onWay = !st.moxActive();       // or it was on the air: too late to count
            const double from = radio.ms;
            QElapsedTimer t; t.start();
            st.requestMox(false);
            st.setTuneEnabled(false);
            // On one frequency the filter has settled by the time that MOX ends, and the key
            // may go on without it.
            if (bit && !split) key = false;
            // Late timers bring the radio less of its time than went by, so both count, and here
            // the turn in which the RF ended as well: a stall can be all of it.  For longer than
            // it takes to find that a key is up (250 ms, and a 50 ms look).
            double lastHere = 0;
            while (radio.ms - from < 350 || t.elapsed() < 350) {
                const bool was = radio.rf;
                spin(1);
                if (was || radio.rf) lastHere = double(t.elapsed());
                if (t.elapsed() > 5000) break;
            }
            const double last = radio.rfSamples > rf ? std::max(0.0, radio.rfMs - from) : 0;
            if (bit) {
                SAME(radio.moxOns - ons, 1);
                SAME(radio.moxOffs - offs, 1);
                CHECK(radio.rfSamples == rf || radio.rfOnMs >= radio.moxOnMs);
                CHECK(last <= limitMs && lastHere <= limitMs);
                if (last > limitMs || lastHere > limitMs)
                    std::printf("info: RF for %.0f ms of the radio's time, %.0f ms here, limit %.0f\n",
                                last, lastHere, limitMs);
            } else {
                SAME(radio.moxOns - ons, 0);
                SAME(radio.rfSamples - rf, 0);
            }
            CHECK(!radio.told.mox && !radio.rf);
            if (pressed && (split || !bit)) CHECK(!radio.told.pa);
            SAME(radio.aloneRf, 0);
            if (pressed && onWay) ++seen[bit][tune][ring];
            worst = std::max(worst, last);
            worstHere = std::max(worstHere, lastHere);

            key = false;
            spin(700);
            CHECK(!st.moxActive() && radio.told.pa == !split);   // no hold is left, or lost
            SAME(radio.pins, split ? 0x44 : 0x48);
            // Said where the key was pressed and kept off the air.  Under MOX it wasn't.
            REFUSED(split && pressed && !bit ? kFilterText : "");
            SAME(radio.moxOns - ons, bit ? 1 : 0);    // nor did it come later
            SAME(radio.aloneRf, 0);
        }
    }
    std::printf("info: called off, RF for up to %.0f ms of the radio's time, %.0f ms here, limit %.0f\n",
                worst, worstHere, limitMs);
    // Every run has both cases, with both ways to key and both contacts.
    for (const int bit : {0, 1})
        for (const int tune : {0, 1})
            for (const int ring : {0, 1}) {
                ++checks;
                if (seen[bit][tune][ring] >= 3) continue;
                ++failures;
                std::printf("FAIL [%s] only %d with MOX's bit %d, %s, %s contact\n", caseName, seen[bit][tune][ring],
                            bit, tune ? "Tune" : "MOX", ring ? "dash" : "tip");
            }
}

// MOX moves the pins itself, and lifts a hold.  Not before its own bit goes out: a key
// that closes until then would be on the air through a relay that is moving.
static void filterMoxGap(Rig &r, bool split) {
    r.radio.wire();
    auto &st = r.st;
    auto &radio = r.radio;
    st.setOcAccessory(OcAccessory::N2adr);
    st.setCwHangDelayMs(0);
    const std::string name = caseName;
    int gaps = 0;
    for (int i = 0; i < 28; ++i) {
        r.mode(kUsb);
        if (split) splitAt(r, k40, k20); else simplexAt(r, k40);
        spin(300 + i);
        // 5 ms after VFO A moved, or as the wait for that is about to end.
        if (!split) {
            st.setRx1FreqHz(k20);
            spin(i < 8 ? 5 : 40 + 3 * (i - 8));
        }
        const bool held = !radio.told.pa && !paBit();         // and it isn't on its way
        radio.aloneRf = 0;
        press(r, i & 1 ? Way::Tune : Way::Mox);
        spin(1 + i % 10);
        bool &key = i & 2 ? radio.dash : radio.jack;
        if (!radio.told.mox) { key = true; gaps += held; }
        spin(100);
        CHECK(st.moxActive() && radio.told.mox && radio.told.pa);
        CHECK(radio.paOnMs <= radio.moxOnMs);
        if (held) SAME(radio.aloneRf, 0);
        key = false;
        spin(20);
        letGo(r, Way::Mox);
        st.setTuneEnabled(false);
        spin(700);
        CHECK(!st.moxActive() && radio.told.pa == !split);   // no hold is left, or lost
        SAME(radio.pins, split ? 0x44 : 0x48);
        REFUSED("");
    }
    CHECK(gaps >= 12);
    const std::string in = name + ", cancelled";
    caseName = in.c_str();
    filterMoxCalledOff(r, split);
    caseName = name.c_str();
}

// As fast as ever, and with the PA from the first RF.
static void filterMoxTime(Rig &r) {
    r.radio.wire();
    auto &st = r.st;
    auto &radio = r.radio;
    st.setOcAccessory(OcAccessory::N2adr);
    const std::string name = caseName;
    std::string in;
    for (const char *what : {"one frequency", "after a band change", "split"}) {
        for (const Way way : {Way::Mox, Way::Tune, Way::Vox, Way::Tci, Way::Foot}) {
            in = name + ", " + what + ", " + nameOf(way);
            caseName = in.c_str();
            st.setHwPttEnabled(way == Way::Foot);
            double bit = 0, active = 0;
            for (int i = 0; i < 4; ++i) {
                r.mode(kUsb);
                if (*what == 's') splitAt(r, k40, k20); else simplexAt(r, *what == 'o' ? k20 : k40);
                spin(400 + 7 * i);
                if (*what == 'a') { st.setRx1FreqHz(k20); spin(5); }
                double asked = -1;
                const auto pulse = QObject::connect(&st, &HL2Stream::moxIntentPulse, &st, [&] { asked = radio.ms; });
                press(r, way);
                while (!st.moxActive() && radio.ms - radio.moxOnMs > -1 && asked != -2) {
                    spin(1);
                    if (asked > 0 && radio.ms - asked > 300) asked = -2;
                }
                QObject::disconnect(pulse);
                CHECK(st.moxActive());
                bit += (radio.moxOnMs - asked) / 4;
                active += (radio.ms - asked) / 4;
                CHECK(radio.rfOnMs >= radio.moxOnMs && radio.rfOnMs - radio.moxOnMs < 1);
                CHECK(radio.paOnMs <= radio.moxOnMs && radio.rf);
                SAME(radio.pins, 0x08);
                letGo(r, way);
                st.setTuneEnabled(false);
                spin(300);
            }
            std::printf("time: %s: MOX bit %.1f ms, active %.1f ms\n", in.c_str(), bit, active);
            CHECK(bit < 25 && active < 80);
        }
    }
    st.setHwPttEnabled(false);
}

// A key-down that is called off on its way.  In split across filters the PA goes before
// the pins do.
static void filterCancel(Rig &r) {
    r.radio.wire();
    r.st.setOcAccessory(OcAccessory::N2adr);
    r.mode(kUsb);
    splitAt(r, k40, k20);
    spin(300);
    const std::string name = caseName;
    int moved = 0;
    for (const bool late : {false, true}) {           // in mox_delay, or in rf_delay
        const std::string in = name + (late ? ", rf_delay" : ", mox_delay");
        caseName = in.c_str();
        for (int i = 0; i < 30; ++i) {
            spin(200 + i);
            CHECK(!r.radio.told.pa);
            r.radio.paAtPins = false;
            const double from = r.radio.ms;
            r.st.requestMox(true);
            spin(late ? 25 + i % 20 : 8 + i % 5);
            r.st.requestMox(false);
            bool wrong = false;                       // the PA with the receive row, for a key to use
            QElapsedTimer t; t.start();
            while (t.elapsed() < 150) {
                spin(1);
                if (r.radio.told.pa && !r.radio.told.mox && r.radio.pins == 0x44 && r.radio.pinsMs > from) wrong = true;
            }
            if (r.radio.pinsMs > from && r.radio.pins == 0x44) ++moved;
            CHECK(!wrong);
            CHECK(!r.radio.told.pa && !r.st.moxActive() && r.st.ocBits() == 0x44);
        }
    }
    CHECK(moved > 10);
    // And at the source: the hold is back before the pins are.
    caseName = "filter-cancel, order";
    int withPa = 0;
    const auto link = QObject::connect(&r.st, &HL2Stream::ocBitsChanged, &r.st, [&](int bits) {
        if (bits == 0x44 && paBit()) ++withPa; });
    for (const int after : {0, 5, 10, 25, 50, 200}) {
        r.st.requestMox(true);
        spin(after);
        r.st.requestMox(false);
        spin(200);
        SAME(r.st.ocBits(), 0x44);
    }
    QObject::disconnect(link);
    SAME(withPa, 0);
}

// The pins that MOX moves back need their time as well, and the first ones after START.
static void filterBack(Rig &r) {
    r.radio.wire();
    auto &st = r.st;
    auto &radio = r.radio;
    st.setOcAccessory(OcAccessory::N2adr);
    const std::string name = caseName;
    std::string in;
    for (const bool cancel : {false, true}) {         // split ends as soon as it may
        in = name + (cancel ? ", cancelled" : ", MOX off");
        caseName = in.c_str();
        for (int i = 0; i < 16; ++i) {
            r.mode(kUsb);
            splitAt(r, k40, k20);
            spin(300 + i);
            st.requestMox(true);
            spin(cancel ? 5 : 150);
            st.requestMox(false);
            QElapsedTimer t; t.start();
            while (st.splitEnabled() && t.elapsed() < 200) { spin(1); st.setSplitEnabled(false); }
            spin(1 + i);
            const bool press = i & 1;
            radio.relayRf = radio.hotPins = 0;
            radio.key(press);
            spin(250);
            SAME(radio.pins, 0x44);
            CHECK(!radio.paAtPins);
            SAME(radio.relayRf + radio.hotPins, 0);
            CHECK(radio.told.pa == !press);
            radio.key(false);
            spin(450);
            CHECK(radio.told.pa);
            CHECK(!st.moxActive());
        }
    }
    r.mode(kCwu);
    for (int i = 0; i < 16; ++i) {
        caseName = "filter-back, connect";
        simplexAt(r, k20);
        spin(200);
        st.close();
        radio.pins = 0x44;                            // as another program left them
        radio.told.pa = true;
        radio.relayRf = radio.hotPins = 0;
        radio.paOnMs = -1e9;
        runningOf(st) = true;
        CHECK(startRadioOf(st, [] { return true; }));
        pollOf(st).start();
        spin(1 + 3 * i);
        const bool press = i & 1;
        radio.key(press);
        spin(300);
        SAME(radio.pins, 0x48);
        SAME(radio.relayRf + radio.hotPins, 0);
        CHECK(!radio.paAtPins);
        CHECK(radio.told.pa == !press);
        radio.key(false);
        spin(press ? 1200 : 450);                      // so long until the line counts
        CHECK(radio.told.pa);
        radio.key(true);
        CHECK(radio.rfDuring(100) > 0);
        radio.key(false);
        spin(700);
    }
}

// What asks first, and what a memory or a chip does then: all of it or nothing.
static void filterRecall(Rig &r) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::N2adr);
    lyra::ui::XvtrSlots xvtrs(&st, nullptr);
    lyra::ui::MemoryStore memories(nullptr, &st);
    memories.clearAll();
    lyra::ui::MemoryStore::Preset p;
    p.name = "40";
    p.freq = k40;
    p.offsetHz = 100000;
    p.ctcssToneHz = 100;
    CHECK(memories.addPreset(p));
    p.name = "shift";                                 // in the band, but its transmit side isn't
    p.freq = k20 + 1000;
    p.offsetHz = int(k40) - int(k20);
    CHECK(memories.addPreset(p));
    xvtrs.setSlot(2, true, "2 m", 144000000, 148000000, 116000000, 0, false, false);
    const auto slotKeys = [] {                           // tuning one stores where it was
        QSettings q;
        QString all;
        for (const QString &k : q.allKeys()) if (k.contains("xvtr")) all += k + '=' + q.value(k).toString() + '\n';
        return all;
    };
    const QString stored = slotKeys();
    CHECK(!stored.isEmpty());
    int going = 0;
    QObject::connect(&memories, &lyra::ui::MemoryStore::aboutToTune, &st, [&] { ++going; });
    QObject::connect(&xvtrs, &lyra::ui::XvtrSlots::aboutToTune, &st, [&] { ++going; });
    r.mode(kUsb);
    const auto same = [&](quint32 a) {
        CHECK(st.rx1FreqHz() == a && !st.splitEnabled() && !st.rptActive() && !st.ctcssEnabled());
        SAME(going, 0);
        CHECK(slotKeys() == stored);
    };
    // On its way to the air nothing shows TX yet, but the pins have moved.
    caseName = "filter-recall, key-down";
    simplexAt(r, k20);
    st.setVfoBHz(k20);
    for (int i = 0; i < 3; ++i) {
        spin(150);
        st.requestMox(true);
        CHECK(!st.txDisplayActive());
        if (i == 0) CHECK(st.txBlocksBandJump(k40));
        if (i == 0) CHECK(st.txBlocksJumpFrom(st.rx1FreqHz(), k40));
        if (i == 1) memories.recall(0);
        if (i == 2) xvtrs.tune(2);
        same(k20);
        REFUSED(kChangeText);
        st.requestMox(false);
    }
    spin(200);
    CHECK(!st.txBlocksBandJump(k40));                 // on receive
    st.setSplitEnabled(true);
    st.requestMox(true);
    CHECK(st.txBlocksVfoBJump(k40));
    CHECK(!st.txBlocksVfoBJump(14060000));
    st.requestMox(false);
    spin(200);
    st.setSplitEnabled(false);
    // Split on is refused in the middle of a recall: no repeater flag without split.
    caseName = "filter-recall, repeater";
    st.requestMox(true);
    spin(200);
    memories.recall(1);
    same(k20);                                        // nor VFO A's move or the tone
    REFUSED(kChangeText);
    CHECK(st.moxActive());                            // no band jump: MOX goes on
    st.setRptActive(true);
    CHECK(!st.rptActive());
    st.requestMox(false);
    spin(200);
    REFUSED("");
    // All of a memory or nothing of it, from where it is asked for, and by its parts.
    struct Ask { const char *what; quint32 a, b; bool split; quint32 to; int shift; bool taken; };
    const std::vector<Ask> asks = {
        {"one filter", k20, k20, false, k20 + 2000, 10000, true},
        {"plain", k20, k20, false, k20 + 2000, 0, true},
        {"shift on another filter", k20, k20, false, k20 + 2000, int(k40) - int(k20), false},
        {"plain, from split across", k20, k40, true, k20 + 2000, 0, false},
        {"plain, from split in the band", k20, 14060000, true, k20 + 2000, 0, true},
        {"the same split across", k20, k40, true, k20 + 2000, int(k40) - int(k20) - 1000, true},
        {"VFO A on another filter", k40, k20, true, k20 + 2000, 10000, false},
        {"shift to another band, one filter", k20, 14060000, true, k20 + 2000, int(k30) - int(k20), false},
    };
    for (const bool early : {false, true}) {
        for (const Ask &a : asks) {
            const std::string in = std::string("filter-recall, ") + a.what + (early ? ", key-down" : ", on the air");
            caseName = in.c_str();
            splitAt(r, a.a, a.b);
            st.setSplitEnabled(a.split);
            st.setCtcssToneHz(88.5);
            st.setCtcssEnabled(false);
            memories.clearAll();
            p.freq = a.to;
            p.offsetHz = a.shift;
            p.ctcssToneHz = 100;
            CHECK(memories.addPreset(p));
            spin(200);
            const auto state = [&] {
                return QString("%1 %2 %3 %4 %5 %6").arg(st.rx1FreqHz()).arg(st.vfoBHz()).arg(st.splitEnabled())
                    .arg(st.rptActive()).arg(st.ctcssEnabled()).arg(st.ctcssToneHz());
            };
            st.requestMox(true);
            if (!early) spin(200);
            const QString was = state();
            const auto all = [&] {
                return QString("%1 %2 %3 %4 1 100").arg(a.to).arg(a.shift ? a.to + a.shift : st.vfoBHz())
                    .arg(a.shift != 0).arg(a.shift != 0);
            };
            // Before it is on the air a jump inside one filter isn't refused.
            const bool taken = a.taken || (early && !strcmp(a.what, "shift to another band, one filter"));
            going = 0;
            memories.recall(0);
            SAME(going, taken);
            CHECK(state() == (taken ? all() : was));
            if (state() != (taken ? all() : was)) std::printf("info: %s\n", state().toUtf8().constData());
            st.requestMox(false);
            spin(200);
            memories.recall(0);                       // on receive all of it
            CHECK(state() == all());
        }
    }
    caseName = "filter-recall, end";
    st.setSplitEnabled(false);
    CHECK(!st.rptActive());
    st.setXvtrSlots(nullptr);
}

// The same where the key line always reads high: only the tip shows a press.
static void filterStuck(Rig &r) {
    r.st.setOcAccessory(OcAccessory::N2adr);
    for (const int mode : {kCwu, kUsb}) {
        r.mode(mode);
        splitAt(r, k40, k20);
        spin(200);
        REFUSED("");
        r.radio.key(true);
        SAME(r.radio.rfDuring(200), 0);
        REFUSED(kFilterText);
        r.radio.key(false);
        spin(kUpMs);
        r.st.setSplitEnabled(false);
        REFUSED("");
        CHECK(paBit());
        r.st.setTxEnabled(false);
        spin(200);
        REFUSED("");
        r.radio.key(true);
        SAME(r.radio.rfDuring(200), 0);
        REFUSED("TX is off. Turn it on to transmit.");
        r.radio.key(false);
        spin(kUpMs);
        r.st.setTxEnabled(true);
        REFUSED("");
    }
}

// What gets past that waits: the pins move once nothing is on the air.
static void filterLater(Rig &r) {
    PinWatch pins(r);
    r.st.setOcAccessory(OcAccessory::N2adr);
    caseName = "filter-later, dial under MOX";
    r.mode(kUsb);
    simplexAt(r, k20);
    press(r, Way::Mox);
    spin(200);
    SAME(r.st.ocBits(), 0x08);
    r.st.setRx1FreqHz(k20 + 1000);                    // the receive row's high pass stays off
    CHECK(r.st.rx1FreqHz() == k20 + 1000);
    SAME(r.st.ocBits(), 0x08);
    int shown = 0;                                    // a refused change is taken off the page again
    const auto page = QObject::connect(&r.st, &HL2Stream::ocAccessoryChanged, &r.st, [&] { ++shown; });
    r.st.setOcAccessory(OcAccessory::Off);
    SAME(shown, 1);
    r.st.setFilterBoardEnabled(false);
    SAME(shown, 2);
    r.st.ocControl()->setTxMaskA(kRow20, 0x01);
    r.st.noteOcGridEdited();
    SAME(shown, 3);
    QObject::disconnect(page);
    CHECK(r.st.ocAccessory() == OcAccessory::N2adr && r.st.filterBoardEnabled());
    letGo(r, Way::Mox);
    spin(200);
    SAME(r.st.ocBits(), 0x48);

    // Another radio's table, which asks nobody: its outputs are off.
    int rig = 0;
    const auto other = [&] { r.st.setTxCalRigId(QString("no-such-radio-%1").arg(++rig)); };
    for (const On on : {On::Mox, On::Key, On::Text}) {
        const std::string in = std::string("filter-later, ") + (on == On::Mox ? "MOX" : on == On::Key ? "KEY jack" : "text");
        caseName = in.c_str();
        r.mode(on == On::Mox ? kUsb : kCwu);
        r.st.setOcAccessory(OcAccessory::N2adr);
        spin(200);                                    // past the wait for the filter
        const int before = pins.moves;
        if (on == On::Mox) press(r, Way::Mox);
        else if (on == On::Key) r.radio.key(true);
        else sendText(r, 20);
        spin(200);
        const int keyed = on == On::Mox ? 0x08 : 0x48;
        SAME(r.st.ocBits(), keyed);
        other();
        CHECK(!r.st.filterBoardEnabled());
        SAME(r.st.ocBits(), keyed);
        CHECK(r.radio.rfDuring(600) > 0);
        SAME(r.st.ocBits(), keyed);
        r.radio.key(false);
        letGo(r, Way::Mox);
        spin(400);
        SAME(r.st.ocBits(), 0);
        SAME(pins.moves - before, on == On::Mox ? 2 : 1);
        spin(400);
    }
    caseName = "filter-later, over a disconnect";
    r.mode(kCwu);
    r.st.setOcAccessory(OcAccessory::N2adr);
    spin(200);
    r.radio.key(true);
    spin(200);
    other();
    SAME(r.st.ocBits(), 0x48);
    r.radio.key(false);
    r.st.close();
    r.radio.frames = false;
    runningOf(r.st) = true;
    CHECK(startRadioOf(r.st, [] { return true; }));
    SAME(lyra::wire::prn->oc_output, 0);
    SAME(pins.hotMoves(), 0);
}

// One frequency: CW, MOX and Tune as they always were.
static void filterOneFrequency(Rig &r) {
    PinWatch pins(r);
    for (const OcAccessory board : {OcAccessory::N2adr, OcAccessory::Off}) {
        const bool on = board == OcAccessory::N2adr;
        r.st.setOcAccessory(board);
        for (const quint32 hz : {k40, k20, k17}) {
            simplexAt(r, hz);
            const int rx = !on ? 0 : hz == k40 ? 0x44 : hz == k20 ? 0x48 : 0x50;
            SAME(r.st.ocBits(), rx);
            r.mode(kCwu);
            cwHeldBack(r, false);
            SAME(r.st.ocBits(), rx);
            r.mode(kUsb);
            for (const Way way : {Way::Mox, Way::Tune}) {
                press(r, way);
                spin(150);
                CHECK(r.st.moxActive() && paBit() && r.radio.rfDuring(50) > 0);
                SAME(r.st.ocBits(), rx & 0x3f);
                letGo(r, way);
                spin(150);
                SAME(r.st.ocBits(), rx);
                CHECK(paBit());
            }
        }
    }
    SAME(pins.hotMoves(), 0);
}

// Split across bands saved from last time: held from the first frame on.
static void filterSaved(Rig &r) {
    CHECK(r.st.splitEnabled() && r.st.rx1FreqHz() == k40 && r.st.txFreqHz() == k20);
    r.radio.tick.stop();
    r.st.setOcAccessory(OcAccessory::N2adr);
    lyra::wire::ApolloTuner = 0x08;                   // whatever was there before
    int frames = 0, withPa = 0;
    wireOut = [&](const std::uint8_t *p) {
        for (int half = 0; half < 2; ++half) {
            const std::uint8_t *cc = p + 512 * half + 3;
            if (((cc[0] >> 1) & 0x3f) == 0x09) { ++frames; if (cc[2] & 0x08) ++withPa; }
        }
    };
    CHECK(startRadioOf(r.st, [] { return true; }));
    wireOut = {};
    CHECK(frames > 2);
    SAME(withPa, 0);
}

// On Protocol 2 all CW goes through MOX, which moves the pins itself.
static void filterP2(Rig &r) {
    r.st.setOcAccessory(OcAccessory::N2adr);
    splitAt(r, k40, k20);
    r.mode(kCwu);
    CHECK(!paBit());
    r.radio.tick.stop();
    r.st.setP2DrivePath(true);
    r.st.setP2CwHost(true);
    CHECK(paBit());
    CHECK(r.st.sendCw("PARIS PARIS"));
    REFUSED("");
    spin(300);
    CHECK(r.st.moxActive());
    SAME(r.st.ocBits(), 0x08);
    r.st.abortCw();
    spin(400);
    r.st.setP2CwHost(false);
    r.st.setP2DrivePath(false);
    CHECK(!paBit());
}

// ---- The gaps between messages --------------------------------------------

// The up and down edges of `text` from the first mark on, by the standard: a dit is
// 1200/wpm ms, a dah three, 1 between marks, 3 between letters, 7 between words, and
// |SK| runs together as one letter.
static std::vector<double> edgesOf(const std::string &text, int wpm) {
    static const std::vector<std::pair<char, const char *>> table = {
        {'A', ".-"}, {'B', "-..."}, {'C', "-.-."}, {'D', "-.."}, {'E', "."}, {'I', ".."}, {'K', "-.-"},
        {'L', ".-.."}, {'N', "-."}, {'P', ".--."}, {'Q', "--.-"}, {'R', ".-."}, {'S', "..."}, {'T', "-"},
        {'U', "..-"}, {'0', "-----"}, {'5', "....."}, {'9', "----."}};
    const double dit = 1200.0 / wpm;
    std::vector<double> edges;
    double at = 0;
    int gap = 0;
    bool together = false;
    for (const char ch : text) {
        if (ch == ' ') { gap = 7; continue; }
        if (ch == '|') { together = !together; if (!together) gap = 3; continue; }
        const auto row = std::find_if(table.begin(), table.end(), [ch](const auto &t) { return t.first == ch; });
        if (row == table.end()) { std::printf("no morse here for %c\n", ch); std::exit(2); }
        for (const char *m = row->second; *m; ++m) {
            if (!edges.empty()) at += gap * dit;
            edges.push_back(at);
            at += (*m == '-' ? 3 : 1) * dit;
            edges.push_back(at);
            gap = 1;
        }
        gap = together ? 1 : 3;
    }
    return edges;
}

// Late edges in a gap-* case on a virtual Mac are judged at the end of the test.
static bool judgeLater = false;
static int lateEdges = 0;                             // the checks left for then
static bool onlyLate = false;                         // keyedAt's last answer: as many edges as wanted, but late
static const char *notKeyed(bool late) {
    if (late && judgeLater) { ++lateEdges; return "LATE"; }
    ++failures;
    return "FAIL";
}
#define KEYED(e, text, wpm) do { ++checks; if (!keyedAs(e, text, wpm)) \
    std::printf("%s [%s] line %d  not '%s' at %d wpm\n", notKeyed(onlyLate), caseName, __LINE__, \
                std::string(text).c_str(), int(wpm)); } while (0)
#define KEYED_AT(e, want, dit) do { ++checks; if (!keyedAt(e, want, dit)) \
    std::printf("%s [%s] line %d  keyedAt(" #e ", " #want ", " #dit ")\n", notKeyed(onlyLate), caseName, __LINE__); } while (0)
static bool keyedAt(const Edges &e, const std::vector<double> &want, double dit) {
    const auto &got = e.list;
    onlyLate = false;
    for (size_t i = 0; i < want.size() && i < got.size(); ++i) {
        const double off = got[i].first - got[0].first - want[i];
        if (std::abs(off) <= 15.0) continue;
        std::printf("info: edge %d, the %s: %.1f dits after the one before, want %.1f\n", int(i),
                    got[i].second ? "end of a gap" : "end of a mark",
                    i ? (got[i].first - got[i - 1].first) / dit : 0, i ? (want[i] - want[i - 1]) / dit : 0);
        onlyLate = got.size() == want.size();
        return false;
    }
    if (got.size() == want.size()) return true;
    std::printf("info: %d edges, want %d\n", int(got.size()), int(want.size()));
    return false;
}
static bool keyedAs(const Edges &e, const std::string &text, int wpm) {
    return keyedAt(e, edgesOf(text, wpm), 1200.0 / wpm);
}

// `act` from idle: what it sends starts at once and is keyed as `text`.
static void sendsAs(Rig &r, int wpm, const std::string &text, const std::function<void(Edges &)> &act, int line) {
    spin(50);
    CHECK(!r.st.cwKeyerBusy());
    r.st.setCwKeyerSpeedWpm(wpm);
    Edges e;
    e.listen(r.st);
    act(e);
    untilSent(r);
    ++checks;
    if (!keyedAs(e, text, wpm) || e.list[0].first > 40) {
        std::printf("%s [%s] line %d  not '%s' at %d wpm (%d edges, the first after %.0f ms)\n",
                    notKeyed(onlyLate && e.list[0].first <= 40), caseName, line,
                    text.c_str(), wpm, int(e.list.size()), e.list.empty() ? -1 : e.list[0].first);
    }
}
#define SENDS(wpm, text, ...) sendsAs(r, wpm, text, [&]([[maybe_unused]] Edges &e) { __VA_ARGS__; }, __LINE__)

static void untilEdges(const Edges &e, size_t n) {
    QElapsedTimer t; t.start();
    while (e.count < n && t.elapsed() < 5000) spin(1);
}

static void gapMessages(Rig &r) {
    r.mode(kCwu);
    for (const int wpm : {5, 25, 60}) {
        const QString a = wpm == 5 ? "T" : "TEST", b = wpm == 5 ? "E" : "CQ";
        const std::string want = (a + " " + b).toStdString();
        SENDS(wpm, want, r.st.sendCw(a); r.st.sendCw(b));
        SENDS(wpm, want, r.st.sendCw(a + " "); r.st.sendCw(b));
        SENDS(wpm, want, r.st.sendCw(a); r.st.sendCw(" " + b));
        SENDS(wpm, want, r.st.sendCw(a + " "); r.st.sendCw(" " + b + " "));
        SENDS(wpm, want, r.st.sendCw(a + "  "); r.st.sendCw("  " + b));
    }
    // It comes while the last mark, or the space after it, is going out.
    SENDS(25, "TT EE", r.st.sendCw("TT"); untilEdges(e, 3); spin(40); r.st.sendCw("EE"));
    SENDS(25, "TT EE", r.st.sendCw("TT "); untilEdges(e, 4); spin(100); r.st.sendCw("EE"));
    SENDS(25, "TT EE", r.st.sendCw("TT "); untilEdges(e, 4); spin(100); r.st.sendCw(" EE"));
    // Prosigns at the join.
    SENDS(25, "TU |SK| |KN| CQ", r.st.sendCw("TU |SK|"); r.st.sendCw("|KN|"); r.st.sendCw("CQ"));
    SENDS(25, "|SK| |KN|", r.st.sendCw("|SK| "); r.st.sendCw(" |KN|"));
    // Nothing to send in the middle: no gap of its own.
    SENDS(25, "TT EE", r.st.sendCw("TT"); r.st.sendCw(" "); r.st.sendCw(QString::fromUtf8("\u00e9")); r.st.sendCw("EE"));
}

// One message after another at another speed: the gap is a word gap of the second.
static void gapSpeeds(Rig &r) {
    r.mode(kCwu);
    lyra::ui::TciServer tci(nullptr, &r.st, nullptr, nullptr);   // never started: no socket
    const auto line = [&](const QString &s) {
        QMetaObject::invokeMethod(&tci, "onTextMessage", Qt::DirectConnection, Q_ARG(QString, s));
    };
    for (const auto &[first, second] : {std::pair{25, 12}, std::pair{12, 25}, std::pair{20, 40}}) {
        for (int way = 0; way < 4; ++way) {
            spin(50);
            Edges e;
            e.listen(r.st);
            const auto send = [&](const char *text, int wpm) {
                if (way == 3) line(QStringLiteral("cw_macros_speed:%1;").arg(wpm)); else r.st.setCwKeyerSpeedWpm(wpm);
                if (way == 3) line(QStringLiteral("cw_macros:0,%1;").arg(QLatin1String(text)));
                else if (way == 0 || (way == 2 && wpm == first)) r.st.sendCw(text);
                else r.st.cwQueueMessage("", text, "");
            };
            send("TT", first);
            send("EE", second);
            untilSent(r);
            std::vector<double> want = edgesOf("TT", first);
            const double from = want.back() + 7 * 1200.0 / second;
            for (const double at : edgesOf("EE", second)) want.push_back(from + at);
            std::printf("info: way %d, %d then %d wpm\n", way, first, second);
            KEYED_AT(e, want, 1200.0 / second);
        }
    }
}

static void gapTen(Rig &r) {
    r.mode(kCwu);
    std::string want = "TU 5NN";
    for (int i = 1; i < 10; ++i) want += " TU 5NN";
    SENDS(40, want, for (int i = 0; i < 10; ++i) r.st.sendCw("TU 5NN"));
    SENDS(40, want, for (int i = 0; i < 10; ++i) r.st.sendCw(i & 1 ? "TU 5NN " : "TU 5NN"));
    SENDS(40, want, for (int i = 0; i < 10; ++i) r.st.cwQueueMessage("TU ", "5NN", i & 1 ? " " : ""));
    SENDS(40, want, for (int i = 0; i < 10; ++i) {
        if (i % 3) r.st.sendCw("TU 5NN"); else r.st.cwQueueMessage("TU ", "5NN", ""); });
}

// cwQueueMessage, which keys letter by letter, by itself and with sendCw.
static void gapQueue(Rig &r) {
    r.mode(kCwu);
    SENDS(25, "TT EE", r.st.cwQueueMessage("TT", "", ""); r.st.cwQueueMessage("EE", "", ""));
    SENDS(25, "TT EE", r.st.cwQueueMessage("", "TT", ""); r.st.cwQueueMessage("", "EE", ""));
    SENDS(25, "TT EE", r.st.cwQueueMessage("", "TT", " "); r.st.cwQueueMessage(" ", "EE", " "));
    SENDS(5, "T E", r.st.cwQueueMessage("", "T", ""); r.st.cwQueueMessage("", "E", ""));
    SENDS(60, "CQ TEST EE CQ TEST EE", r.st.cwQueueMessage("CQ TEST ", "EE", ""); r.st.cwQueueMessage("CQ TEST ", "EE", ""));
    SENDS(25, "TEST EE", r.st.sendCw("TEST"); r.st.cwQueueMessage("", "EE", ""));
    SENDS(25, "TEST EE", r.st.sendCw("TEST "); r.st.cwQueueMessage("", "EE", ""));
    SENDS(25, "TEST EE", r.st.sendCw("TEST "); r.st.cwQueueMessage(" ", "EE", ""));
    // One that is sent behind them waits for all of it.
    SENDS(25, "TU EE CQ", r.st.cwQueueMessage("TU ", "EE", ""); r.st.sendCw("CQ"));
    SENDS(25, "TU EE CQ", r.st.cwQueueMessage("TU ", "EE", " "); r.st.sendCw(" CQ"));
    SENDS(25, "TU EE CQ TT EE", r.st.cwQueueMessage("TU ", "EE", ""); spin(200); r.st.sendCw("CQ");
          r.st.cwQueueMessage("", "TT", ""); r.st.sendCw("EE"));
    // And behind typed text, also while the keyer waits for more of that.
    SENDS(25, "PARIS TU", r.st.cwTypeAhead("PARIS"); r.st.sendCw("TU"));
    SENDS(25, "PARIS TU", r.st.cwTypeAhead("PARIS "); r.st.cwQueueMessage("", "TU", ""));
    SENDS(25, "EE TU", r.st.cwTypeAhead("EE"); untilEdges(e, 4); spin(60); r.st.sendCw("TU"));
    SENDS(25, "EE TU", r.st.cwTypeAhead("EE"); untilEdges(e, 4); spin(60); r.st.cwQueueMessage("TU", "", ""));
    // Backspace takes back a typed letter, not the message behind it.
    SENDS(25, "TTTT CQ", r.st.cwTypeAhead("TTTTE"); r.st.sendCw("CQ"); CHECK(r.st.cwBackspaceTypeAhead()));
    // A call that is corrected keeps the gap before it.
    SENDS(25, "TT EE", r.st.cwQueueMessage("TT", "", ""); r.st.cwQueueMessage("", "N0CALL", ""); r.st.cwCorrectCallsign("EE"));
}

// After a stop, a trip or the end of the text nothing is left of what was there.
static void gapStop(Rig &r) {
    r.mode(kCwu);
    for (const int wpm : {12, 25}) {
        r.st.setCwKeyerSpeedWpm(wpm);
        r.st.sendCw("PARIS");
        r.st.sendCw("PARIS");
        r.st.cwQueueMessage("", "PARIS", "");
        spin(400);
        CHECK(r.st.cwKeyerBusy());
        r.st.abortCw();
        spin(100);
        SAME(r.radio.rfDuring(700), 0);
        SENDS(wpm, "CQ TU", r.st.sendCw("CQ"); r.st.sendCw("TU"));
        SENDS(wpm, "TT", r.st.sendCw("TT"));          // idle by now
        SENDS(wpm, "TT", r.st.sendCw(" TT "));
        SENDS(wpm, "TT", r.st.cwQueueMessage(" ", "TT", ""));
    }
    // Stopped in the gap itself.
    r.st.setCwKeyerSpeedWpm(12);
    r.st.sendCw("T");
    r.st.sendCw("PARIS");
    spin(600);                                        // 300 ms of mark, 700 of gap
    r.st.abortCw();
    SAME(r.radio.rfDuring(1000), 0);
    SENDS(12, "TT", r.st.sendCw("TT"));

    r.radio.swr = 10.0;
    r.st.setCwKeyerSpeedWpm(25);
    for (int i = 0; i < 5; ++i) { r.st.sendCw("PARIS"); r.st.cwQueueMessage("", "PARIS", ""); }
    QElapsedTimer t; t.start();
    while (!tripped(r) && t.elapsed() < 5000) spin(5);
    CHECK(tripped(r) && !paBit());
    r.radio.swr = 1.2;
    spin(100);
    SAME(r.radio.rfDuring(3000), 0);
    CHECK(!r.st.cwKeyerBusy() && paBit());
    SENDS(25, "CQ TU", r.st.sendCw("CQ"); r.st.sendCw("TU"));
    CHECK(!tripped(r));
}

// Terminal mode keeps the transmitter up between messages: the gap counts from the
// last mark, and what comes later than that starts at once.
static void gapHold(Rig &r) {
    r.mode(kCwu);
    const auto off = [&] { r.st.setCwTerminal(false); };
    for (const bool staged : {false, true}) {
        const auto send = [&](const char *s) { if (staged) r.st.cwQueueMessage("", s, ""); else r.st.sendCw(s); };
        r.st.setCwTerminal(true);
        SENDS(25, "TT EE", send("TT"); untilEdges(e, 4); spin(60); send("EE"); spin(50); off());
        r.st.setCwTerminal(true);
        SENDS(25, "TT EE", send("TT "); untilEdges(e, 4); spin(60); send("EE"); spin(50); off());
        for (const char *first : {"TT", "TT "}) {
            r.st.setCwTerminal(true);
            r.st.setCwKeyerSpeedWpm(25);
            send(first);
            spin(1500);
            CHECK(r.st.cwKeyerBusy());
            Edges e;
            e.listen(r.st);
            send("EE");
            spin(50);
            off();
            untilSent(r);
            KEYED(e, "EE", 25);
            CHECK(!e.list.empty() && e.list[0].first < 40);
        }
    }
}

// Typed letters are spaced as ever.
static void gapTyped(Rig &r) {
    r.mode(kCwu);
    const auto type = [&](const char *s) { for (; *s; ++s) r.st.cwTypeAhead(QString(QLatin1Char(*s))); };
    SENDS(25, "PARIS PARIS", type("PARIS PARIS"));
    SENDS(60, "PARIS PARIS", type("PARIS  PARIS "));
    SENDS(5, "TE", type("TE"));
    SENDS(25, "EET", type("EE"); untilEdges(e, 4); spin(60); type("T"));
    SENDS(25, "TTTE", type("TTTT"); CHECK(r.st.cwBackspaceTypeAhead()); type("E"));
    SENDS(25, "TT EETT", r.st.cwQueueMessage("TT ", "EE", ""); type("TT"));
    // Behind a message sent whole: a letter gap, or with a space typed a word gap.
    for (const int wpm : {5, 25, 60}) {
        SENDS(wpm, "TE", r.st.sendCw("T"); type("E"));
        SENDS(wpm, "T E", r.st.sendCw("T"); type(" E"));
    }
    SENDS(25, "TUEE", r.st.sendCw("TU"); type("EE"));
    SENDS(25, "TTE", r.st.sendCw("TT"); untilEdges(e, 3); spin(40); type("E"));   // the last mark is on the air
    SENDS(25, "TU CQE", r.st.sendCw("TU"); r.st.sendCw("CQ"); type("E"));
    SENDS(25, "K TUE", type("K"); r.st.sendCw("TU"); type("E"));
    SENDS(25, "K TU E", type("K"); r.st.sendCw("TU"); type(" E"));
    // One that ends in a word gap of its own needs no more, typed space or not.
    SENDS(25, "TU E", r.st.sendCw("TU "); type("E"));
    SENDS(25, "TU E", r.st.sendCw("TU "); type(" E"));
    SENDS(25, "K TU EE", type("K"); r.st.sendCw("TU "); type("EE"));
    SENDS(25, "K TU EE", type("K"); r.st.sendCw("TU "); type(" EE"));
    // Nor does a space that came by itself over TCI.
    SENDS(25, "K T", type("K"); r.st.sendCwMacro(" "); type("T"));
    SENDS(25, "K T", type("K"); r.st.sendCwMacro(" "); type(" T"));
    SENDS(25, "K T", r.st.sendCw("K"); r.st.sendCwMacro(" "); type("T"));
    // A queued message that is taken back whole leaves no gap behind.
    SENDS(25, "TTE", r.st.cwQueueMessage("", "TT", ""); r.st.cwQueueMessage("", "EE", "");
          CHECK(r.st.cwBackspaceTypeAhead() && r.st.cwBackspaceTypeAhead()); type("E"));
    SENDS(25, "TT EE", r.st.cwQueueMessage("", "TT", ""); r.st.cwQueueMessage("", "ET", "");
          CHECK(r.st.cwBackspaceTypeAhead()); type("E"));
    // In terminal mode the gap behind a message counts from its last mark.
    r.st.setCwTerminal(true);
    SENDS(25, "TTE", r.st.sendCw("TT"); untilEdges(e, 4); spin(60); type("E"); spin(50); r.st.setCwTerminal(false));
    r.st.setCwTerminal(true);
    r.st.sendCw("TT");
    spin(1000);
    Edges after;
    after.listen(r.st);
    type("E");
    spin(50);
    r.st.setCwTerminal(false);
    untilSent(r);
    CHECK(after.list.size() == 2 && after.list[0].first < 40);
    // In terminal mode a letter waits its gap from the moment it is typed.
    r.st.setCwTerminal(true);
    type("E");
    spin(1000);
    Edges late;
    late.listen(r.st);
    type("E");
    spin(50);
    r.st.setCwTerminal(false);
    untilSent(r);
    CHECK(late.list.size() == 2 && std::abs(late.list[0].first - 3 * 48.0) < 20);
}

// TCI: cw_macros as it comes in, spaces and all.
static void gapTci(Rig &r) {
    r.mode(kCwu);
    lyra::ui::TciServer tci(nullptr, &r.st, nullptr, nullptr);   // never started: no socket
    const auto line = [&](const QString &s) {
        CHECK(QMetaObject::invokeMethod(&tci, "onTextMessage", Qt::DirectConnection, Q_ARG(QString, s)));
    };
    const auto macro = [&](const char *s) { line(QStringLiteral("cw_macros:0,%1;").arg(QLatin1String(s))); };
    // Letters one at a time.
    SENDS(25, "CQ", macro("C"); macro("Q"));
    SENDS(12, "TEST", for (const char *s : {"T", "E", "S", "T"}) macro(s));
    SENDS(25, "TE", macro("T"); untilEdges(e, 1); spin(60); macro("E"));
    SENDS(25, "E T", macro("E"); macro(" "); macro("T"));
    SENDS(25, "E T", macro("E "); macro("T"));
    SENDS(25, "E T", macro("E"); macro(" T"));
    SENDS(25, "E T", macro("E "); macro(" "); macro("  "); macro(" T "));
    SENDS(25, "E T", line("cw_macros:0,E ;\r\n"); line("CW_MACROS:0,T"));
    SENDS(25, "E T", line("cw_macros:0,E \n"); line("cw_macros:0,T;"));
    // Longer text.
    SENDS(25, "TEST CQ", macro("TEST"); macro("CQ"));
    SENDS(25, "TEST CQ", macro("TEST "); macro(" CQ "));
    SENDS(25, "TEST CQ", macro("TEST"); macro(" "); macro("CQ"));
    SENDS(60, "TEST CQ", macro("TEST"); macro("CQ"));
    SENDS(25, "TESTE", macro("TEST"); macro("E"));
    SENDS(25, "TEST E", macro("TEST "); macro("E"));
    SENDS(25, "E TEST", macro("E"); macro("TEST"));
    SENDS(25, "E |SK|", macro("E"); macro("|SK|"));
    SENDS(25, "TT EE", line("cw_msg:0,,TT,;"); line("cw_msg:0,,EE,;"));
    // What comes in one go is sent in the order it came.
    SENDS(25, "TEST EE", macro("TEST"); line("cw_msg:0,,EE,;"));
    SENDS(25, "TT CQ EE", line("cw_msg:0,,TT,;"); macro("CQ"); line("cw_msg:0,,EE,;"));
    SENDS(25, "TEST EE", macro("TEST"); line("cw_msg:0,,N0CALL,;"); line("cw_msg:EE;"));
    // A stop too, and it doesn't wait for this thread: it ends all that came before it
    // and nothing that comes after.
    for (const bool running : {true, false}) {
        if (running) { macro("PARIS"); line("cw_msg:0,,PARIS,;"); spin(300); CHECK(r.st.cwKeyerBusy()); }
        macro("PARIS");
        line("cw_msg:0,,PARIS,;");
        line("cw_macros_stop;");
        QThread::msleep(20);
        SAME(lyra::wire::prn->tx[0].cwx, 0);
        SAME(lyra::wire::prn->tx[0].cwx_ptt, 0);
        spin(300);
        CHECK(!r.st.cwKeyerBusy());

        if (running) { macro("PARIS"); spin(300); }
        macro("PARIS");
        line("cw_msg:0,,PARIS,;");
        line("cw_macros_stop;");
        Edges e;
        e.listen(r.st);                               // the end of the old mark is no edge here
        macro("TT");
        line("cw_msg:0,,EE,;");
        untilEdges(e, 8);
        untilSent(r);
        KEYED(e, "TT EE", 25);
    }
    macro("PARIS");                                   // nor does a space just after it key
    spin(300);
    line("cw_macros_stop;");
    macro(" ");
    spin(300);
    CHECK(!r.st.cwKeyerBusy());
    // A space with nothing going out keys nothing, and is not kept for later.
    std::atomic<int> ups{0};
    r.st.setCwEdgeHook([&ups](bool key, bool ptt) { if (key || ptt) ++ups; });
    macro(" ");
    spin(300);
    r.st.setCwEdgeHook({});
    SAME(ups, 0);
    CHECK(!r.st.cwKeyerBusy());
    SENDS(25, "T", macro("T"));
    // With TX off the first of it tells the operator, and none of it is sent later.
    r.st.setTxEnabled(false);
    macro("E");
    macro(" ");
    macro("T");
    spin(300);
    REFUSED("TX is off. Turn it on to transmit.");
    r.st.setTxEnabled(true);
    SAME(r.radio.rfDuring(700), 0);
}

// sendCw says whether the text was taken, also through the panels' bridge.
static void sendResult(Rig &r) {
    const auto took = [&](const QString &text) {
        const QVariant v = lyra::bridge::panel_objects::invoke("stream", &r.st, "sendCw", {text});
        return v.metaType().id() == QMetaType::Bool ? int(v.toBool()) : -1;
    };
    r.mode(kUsb);
    SAME(took("TEST"), 0);
    r.mode(kCwu);
    r.st.setCwKeyerSpeedWpm(25);
    for (const char *none : {"", " ", "  \t", "||", "< >", "\u00e9", "\u65e5\u672c"}) SAME(took(QString::fromUtf8(none)), 0);
    SAME(r.radio.rfDuring(500), 0);
    CHECK(!r.st.cwKeyerBusy());
    REFUSED("");

    SENDS(25, "TEST CQ", SAME(took("TEST"), 1); SAME(took(" "), 0); SAME(took("CQ"), 1));   // started, queued
    SENDS(25, "E", SAME(took(QString::fromUtf8("\u00e9E")), 1));
    SENDS(25, "E", CHECK(QMetaObject::invokeMethod(&r.st, "sendCw", Qt::QueuedConnection,
                                                   Q_ARG(QString, QStringLiteral("E")))));

    for (const By by : {By::TxOff, By::Inhibit, By::Convert}) {
        const Block block{r, by};
        block(true);
        SAME(took("TEST"), 0);
        REFUSED(block.why());
        block(false);
        SAME(r.radio.rfDuring(500), 0);
    }

    // Sent while the keyer lets go, held there by its own thread: also after a stop it
    // takes the text, which came later, for a start of its own.
    for (const bool stop : {true, false}) {
        std::atomic<bool> letsGo{false}, goOn{false};
        std::atomic<int> marks{0};
        r.st.setCwEdgeHook([&](bool key, bool ptt) {
            if (letsGo) { if (key) ++marks; return; }
            if (key || ptt) return;
            letsGo = true;
            QElapsedTimer t; t.start();
            while (!goOn && t.elapsed() < 2000) QThread::usleep(100);
        });
        r.st.sendCw(stop ? "PARIS" : "E");
        QElapsedTimer t; t.start();
        while (!r.st.cwKeyerBusy() && t.elapsed() < 1000) spin(1);
        if (stop) r.st.abortCw();
        while (!letsGo && t.elapsed() < 2000) spin(1);
        CHECK(letsGo && r.st.cwKeyerBusy());
        SAME(took("E"), 1);
        goOn = true;
        spin(500);
        SAME(marks, 1);
        CHECK(!r.st.cwKeyerBusy());
        r.st.setCwEdgeHook({});
    }

    // And before it even knows of the stop, held in the middle of the text: a space then
    // is a space behind nothing, and must not bring the transmitter up.
    for (const bool space : {true, false}) {
        std::atomic<bool> inMark{false}, goOn{false};
        std::atomic<int> marks{0}, ups{0};
        std::atomic<bool> up{true};
        r.st.setCwEdgeHook([&](bool key, bool ptt) {
            if (!inMark) {
                if (!key) return;
                inMark = true;
                QElapsedTimer t; t.start();
                while (!goOn && t.elapsed() < 2000) QThread::usleep(100);
                return;
            }
            if (key) ++marks;
            if (ptt && !up) ++ups;
            up = ptt;
        });
        r.st.sendCw("PARIS");
        QElapsedTimer t; t.start();
        while (!inMark && t.elapsed() < 2000) QThread::usleep(100);
        r.st.abortCw();
        if (space) r.st.sendCwMacro(" "); else SAME(took("E"), 1);
        goOn = true;
        spin(500);
        SAME(marks, space ? 0 : 1);
        SAME(ups, space ? 0 : 1);
        CHECK(inMark && !r.st.cwKeyerBusy());
        r.st.setCwEdgeHook({});
    }

    // Stopped by the SWR: refused while that is new, taken when it has lifted.
    trip(r);
    SAME(took("TEST"), 0);
    r.radio.key(false);
    r.radio.swr = 1.2;
    spin(2500);
    SAME(took("TEST"), 1);
    CHECK(r.radio.rfDuring(500) > 0);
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
    CHECK(!paBit());                                  // the key is CW there too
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

    // Voice keys as before, without the PA; into CW under MOX it doesn't.
    r.mode(kUsb);
    r.st.requestMox(true);
    spin(200);
    CHECK(r.st.moxActive() && !paBit());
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
        CHECK(!paBit());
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
    // A TCI program's Tune is let by as the console's is.
    lyra::ui::TciServer tci(nullptr, &r.st, nullptr, nullptr);   // never started: no socket
    const auto line = [&](const char *s) {
        QMetaObject::invokeMethod(&tci, "onTextMessage", Qt::DirectConnection, Q_ARG(QString, QString::fromLatin1(s)));
        spin(300);
    };
    line("tune:0,true;");
    CHECK(r.st.moxActive() && r.st.tuneEnabled() && !paBit());
    REFUSED("");
    line("tune:0,false;");
    CHECK(!r.st.moxActive() && !r.st.tuneEnabled());
}

// The KEY jack outside CW, where the radio's key makes the same carrier.
static void zeroAnyMode(Rig &r) {
    auto &st = r.st;
    const std::string name = caseName;
    for (const int mode : {kUsb, kDigu, 5}) {         // 5: FM
        const std::string in = name + ", mode " + std::to_string(mode);
        caseName = in.c_str();
        r.mode(mode);
        for (const int raw : {0, 1}) {                // 1 of 255 shows as 0% too
            st.setTxDriveLevel(raw);
            CHECK(!paBit());
            r.radio.key(true);
            SAME(r.radio.rfDuring(400), 0);
            r.radio.key(false);
            spin(kUpMs + 100);
        }
        // The slider goes up with the key down: that key has to be let go first.
        r.radio.key(true);
        spin(100);
        st.setTxDriveLevel(kDrive);
        SAME(r.radio.rfDuring(400), 0);
        REFUSED(kHeldText);
        r.radio.key(false);
        spin(kUpMs + 100);
        CHECK(paBit());
        REFUSED("");
        r.radio.key(true);
        CHECK(r.radio.rfDuring(300) > 0);
        st.setTxDriveLevel(0);                        // and down under the key
        spin(50);
        SAME(r.radio.rfDuring(400), 0);
        r.radio.key(false);
        spin(kUpMs + 100);

        // A key that closes under MOX.
        st.requestMox(true);
        spin(200);
        CHECK(st.moxActive());
        REFUSED("");
        r.radio.key(true);
        SAME(r.radio.rfDuring(400), 0);
        r.radio.key(false);
        spin(kUpMs + 100);
        st.setTxDriveLevel(kDrive);                   // MOX goes on, with its power
        CHECK(st.moxActive() && paBit());
        REFUSED("");
        st.setTxDriveLevel(0);
        CHECK(st.moxActive() && !paBit());
        st.requestMox(false);
        spin(200);
        CHECK(!st.moxActive() && !paBit());
        // Tune has its own drive.
        st.setTuneDriveOverride(64);
        CHECK(!paBit());
        st.setTuneEnabled(true);
        CHECK(!paBit());
        st.requestMox(true);
        spin(200);
        CHECK(st.moxActive() && r.radio.rfDuring(200) > 0);
        st.requestMox(false);
        spin(200);
        CHECK(!st.moxActive() && !st.tuneEnabled() && !paBit());
        st.setTuneDriveOverride(-1);
        st.setTxDriveLevel(kDrive);
        CHECK(paBit());
    }
    caseName = "zero-any-mode, foot switch";
    r.mode(kUsb);
    st.setHwPttEnabled(true);
    st.setTxDriveLevel(0);
    r.radio.foot = true;
    spin(300);
    CHECK(st.moxActive() && !paBit());
    st.setTxDriveLevel(kDrive);
    CHECK(paBit());
    spin(100);
    REFUSED("");                                      // it is no key that has to be let go
    r.radio.foot = false;
    spin(200);
    CHECK(!st.moxActive() && paBit());
    REFUSED("");
    r.radio.foot = true;
    spin(200);
    CHECK(st.moxActive());
    r.radio.foot = false;
    spin(300);

    caseName = "zero-any-mode, Protocol 2";
    st.setTxDriveLevel(0);
    st.setP2DrivePath(true);
    CHECK(paBit());
    st.setP2DrivePath(false);
    CHECK(!paBit());
}

// With a watts cap the radio's own carrier gets CW's drive byte, whatever the mode:
// the digital gain, which does the rest of it for voice, isn't in its way.
static void capAnyMode(Rig &r) {
    auto &st = r.st;
    const auto byte = [&] { return st.txWireDriveByte(); };
    r.radio.fwdW = 1.0;                               // the cap is kept, so nothing folds
    st.setTxDriveLevel(255);
    r.mode(kUsb);
    SAME(byte(), 255);
    st.setMaxOutputW(1.0);
    st.setCapArmed(true);
    r.mode(kCwu);
    const int cw = byte();
    std::printf("info: CW's byte %d\n", cw);
    CHECK(cw > 0 && cw < 60);
    r.radio.key(true);                                // held through the change of mode
    spin(100);
    int most = 0;
    const auto c = QObject::connect(&st, &HL2Stream::txDriveLevelChanged, &st, [&] { most = std::max(most, byte()); });
    for (const int mode : {kUsb, kDigu, 5, kCwl, kUsb}) {
        r.mode(mode);
        SAME(byte(), cw);
        CHECK(r.radio.rfDuring(100) > 0);
        SAME(byte(), cw);
    }
    QObject::disconnect(c);
    CHECK(most <= cw);
    r.radio.key(false);
    spin(kUpMs + 100);
    // Voice has all that the cap lets it have, and only for as long as MOX is on.
    for (const int mode : {kUsb, kDigu}) {
        r.mode(mode);
        st.setMaxOutputW(1.0);
        st.requestMox(true);
        int early = 0;
        QElapsedTimer t; t.start();
        while (!st.moxActive() && t.elapsed() < 1000) {
            if (!lyra::wire::XmitBit) early = std::max(early, byte());
            spin(1);
        }
        SAME(early, cw);
        CHECK(byte() > cw);
        SAME(byte(), std::lround(255 * std::sqrt(cw / (255 * 0.85))));
        st.requestMox(false);
        int late = 0;
        t.start();
        while (st.moxActive() && t.elapsed() < 1000) {
            if (!lyra::wire::XmitBit) late = std::max(late, byte());
            spin(1);
        }
        CHECK(late <= cw);
        SAME(byte(), cw);
    }
    // And no less than before without a cap.
    st.setCapArmed(false);
    SAME(byte(), 255);
}

// Outside CW a key shows by its line, and not only by half a watt of its RF.
static void keyLineWatch(Rig &r, bool dash) {
    auto &st = r.st;
    timeoutSecOf(st) = kLimitSec;
    r.radio.fwdW = 0.3;
    r.mode(kUsb);
    spin(300);
    CHECK(!limitOf(st)->isActive());
    QElapsedTimer t; t.start();
    (dash ? r.radio.dash : r.radio.jack) = true;
    spin(200);
    CHECK(limitOf(st)->isActive());
    // Auto LNA lets the gain be: what clips is this key.
    const int gain = st.lnaGainDb();
    autoLnaOf(st).start();
    r.radio.overload = true;
    spin(1500);
    SAME(st.lnaGainDb(), gain);
    r.radio.overload = false;
    expectTimeout(r, t);
    CHECK(!st.cwStopText().isEmpty());
    (dash ? r.radio.dash : r.radio.jack) = false;
}

// A foot switch on that line, where it keys MOX, is no key.
static void footNoWatch(Rig &r) {
    auto &st = r.st;
    r.mode(kUsb);
    st.setHwPttEnabled(true);
    r.radio.foot = true;
    spin(500);
    CHECK(st.moxActive());
    r.radio.foot = false;
    spin(400);
    CHECK(!st.moxActive() && !limitOf(st)->isActive());
    CHECK(paBit());
}

// With the CW filter rule: the filter's wait and its own hold don't open a way at 0%.
static void zeroFilter(Rig &r) {
    r.st.setOcAccessory(OcAccessory::N2adr);
    r.st.setCwKeyerSpeedWpm(25);
    r.mode(kCwu);
    simplexAt(r, k40);
    spin(300);
    CHECK(paBit());
    // Text that waits for the filter is dropped with the drive, not sent when it is back.
    r.st.setRx1FreqHz(k20);
    sendText(r, 25);
    spin(5);                                          // the keyer's thread has it, and waits
    CHECK(r.st.cwKeyerBusy());
    r.st.setTxDriveLevel(0);
    SAME(r.radio.rfDuring(400), 0);
    CHECK(!r.st.cwKeyerBusy() && !paBit());
    r.st.setTxDriveLevel(kDrive);
    SAME(r.radio.rfDuring(700), 0);
    CHECK(paBit());
    // The filter's wait ends at 0%: the PA stays off.
    r.st.setTxDriveLevel(0);
    r.st.setRx1FreqHz(k40);
    spin(300);
    CHECK(!paBit());
    // Both at once: 0% is told first, and neither gives the other's hold away.
    splitAt(r, k40, k20);
    r.st.sendCw("E");
    REFUSED(kZeroText);
    r.st.setTxDriveLevel(kDrive);
    CHECK(!paBit());
    r.st.sendCw("E");
    REFUSED(kFilterText);
    r.st.setTxDriveLevel(0);
    r.st.setSplitEnabled(false);
    spin(300);
    CHECK(!paBit());
    r.radio.key(true);
    SAME(r.radio.rfDuring(500), 0);
    r.radio.key(false);
    spin(kUpMs + 100);
    r.st.setTxDriveLevel(kDrive);
    spin(300);
    CHECK(paBit());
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
    // The next key-down ends the fold, and doesn't bring back more than the 0%.
    r.radio.key(false);
    spin(2500);
    r.mode(kUsb);
    r.st.requestMox(true);
    spin(300);
    CHECK(r.st.moxActive());
    SAME(r.st.txDriveLevel(), 0);
    r.st.requestMox(false);
    spin(300);
    r.mode(kCwu);
    CHECK(!paBit());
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

// MOX asked for again just after a protection cut, before the radio has let go: the
// carrier never stops, and the check has to be on it as on a new one.
enum class Cut { Swr, Floor, Watts };
static void rekey(Rig &r, Cut cut) {
    auto &st = r.st;
    const std::string name = caseName;
    st.setTxDriveLevel(255);
    st.setFoldMinDrivePct(10);
    st.setSwrProtectAction(cut == Cut::Floor ? 1 : 0);
    r.mode(kUsb);
    const auto bad = [&](bool on) {
        if (cut == Cut::Watts) st.setMaxOutputW(on ? 1.0 : 5.0);   // the radio makes 3 W at any drive
        else r.radio.swr = on ? 10.0 : 1.2;
    };
    const auto untilOff = [&] {
        QElapsedTimer t; t.start();
        while (st.moxActive() && t.elapsed() < 5000) spin(5);
        std::printf("info: %s: off after %lld ms\n", caseName, (long long)t.elapsed());
        CHECK(!st.moxActive() && st.swrProtectTripped());
    };
    int edges = 0;
    QObject::connect(&st, &HL2Stream::moxActiveChanged, &st, [&] { ++edges; });
    for (const bool cured : {false, true}) {
        const std::string in = name + (cured ? ", cured" : ", still bad");
        caseName = in.c_str();
        bad(true);
        if (cut == Cut::Watts) st.setCapArmed(true);
        spin(200);
        edges = 0;
        bool again = false;
        const auto link = QObject::connect(&st, &HL2Stream::swrProtectCut, &st, [&] {
            if (again || askedOf(st)) return;         // a fold
            again = true;
            if (cured) bad(false);
            st.requestMoxFromTci(true);
        }, Qt::QueuedConnection);
        st.requestMoxFromTci(true);
        QElapsedTimer t; t.start();
        while (!again && t.elapsed() < 5000) spin(1);
        CHECK(again);
        spin(60);
        CHECK(st.moxActive());
        SAME(edges, 1);                               // it is the same carrier
        CHECK(!st.swrProtectTripped() && st.swrProtectReason().isEmpty() && st.cwStopText().isEmpty());
        const int drive = st.txWireDriveByte();
        if (cured) {
            spin(1500);
            CHECK(st.moxActive() && !st.swrProtectTripped());
            CHECK(r.radio.rfDuring(100) > 0);
            SAME(st.txWireDriveByte(), drive);
            bad(true);
        }
        untilOff();
        QObject::disconnect(link);
        bad(!cured);
        spin(500);
        st.requestMoxFromTci(true);                   // a new key-down, with the same drive
        spin(100);
        CHECK(st.moxActive() && !st.swrProtectTripped());
        SAME(drive, st.txWireDriveByte());
        st.requestMox(false);
        spin(500);
    }
    SAME(r.timeouts, 0);
}

// ---- Transverters ---------------------------------------------------------

// The texts of .scratch/tx-safety/spec.md.
static const char *const kRxOnlyText = "This transverter is set to receive only.";
static const char *const kOutsideText =
    "VFO A is on a transverter band but transmit isn't. Turn off split or XIT, or move VFO A.";
static const char *const kShiftText =
    "The repeater shift lands on a different transverter. Change the shift.";

constexpr quint32 k2m = 144300000, k70 = 432200000;
// 2 m, split in the middle for some cases, and 70 cm.  With the PA on unless asked for:
// so the radio makes RF there, and shows what it sends.
struct Slots {
    lyra::ui::XvtrSlots all;
    explicit Slots(Rig &r) : all(&r.st, nullptr) {
        for (int i = 0; i < all.slotCount(); ++i) off(i);
        two();
        seventy();
    }
    void off(int i) { all.setSlot(i, false, "", 0, 0, 0, 0, true, false); }
    void two(bool paOff = false, bool rxOnly = false) {
        all.setSlot(0, true, "2m", 144e6, 148e6, 116e6, 0, paOff, rxOnly);
    }
    void seventy(bool paOff = false, bool rxOnly = false) {
        all.setSlot(1, true, "70cm", 432e6, 440e6, 404e6, 0, paOff, rxOnly);
    }
};
// Where the radio transmits: its own oscillator, in Hz.
static int sentHz() { return lyra::wire::prn->tx[0].frequency; }

// Refused from everywhere, and a key in the KEY jack as well; then `lift`, with that key
// still down.  `paOff`: a transverter wants the PA off there afterwards.
static void xvtrRefuses(Rig &r, const char *why, const std::function<void()> &lift, bool paOff) {
    const char *const in = caseName;
    auto &st = r.st;
    for (const Way way : {Way::Mox, Way::Tune, Way::TwoTone, Way::Vox, Way::Tci, Way::Foot, Way::Text}) {
        const std::string what = std::string(in) + ", " + nameOf(way);
        caseName = what.c_str();
        if (way == Way::Text) r.mode(kCwu);
        spin(way == Way::Text ? 200 : 60);
        CHECK(!paBit());
        press(r, way);
        spin(120);
        CHECK(!st.moxActive() && !lyra::wire::XmitBit && !st.tuneEnabled() && !st.twoToneEnabled()
              && !st.cwKeyerBusy());
        REFUSED(why);
        letGo(r, way);
        spin(60);
    }
    caseName = in;
    CHECK(!st.sendCw("E", Source::Tci));
    st.cwTypeAhead("E");
    st.cwQueueMessage("CQ ", "N0CALL", "");
    CHECK(!st.cwKeyerBusy());
    REFUSED(why);
    for (const int mode : {kCwu, kUsb}) {
        r.mode(mode);
        r.radio.key(true);
        SAME(r.radio.rfDuring(200), 0);
        REFUSED(why);
        CHECK(!paBit());
        if (mode == kCwu) { r.radio.key(false); spin(kUpMs); }
    }
    lift();                                           // and the key is still down
    CHECK(!paBit());
    REFUSED(kHeldText);
    press(r, Way::Mox);
    spin(120);
    CHECK(!st.moxActive());
    REFUSED(kKeyDownText);
    letGo(r, Way::Mox);
    SAME(r.radio.rfDuring(200), 0);
    r.radio.key(false);
    spin(kUpMs);
    REFUSED("");
    CHECK(paBit() == !paOff);
    r.radio.key(true);                                // pressed again: as ever
    CHECK((r.radio.rfDuring(200) > 0) == !paOff);
    r.radio.key(false);
    spin(700);
    press(r, Way::Mox);
    spin(150);
    CHECK(st.moxActive() && paBit() == !paOff);
    REFUSED("");
    letGo(r, Way::Mox);
    spin(150);
}

// Rule 1: VFO A on a transverter, and transmit on none.
static void xvtrOutside(Rig &r) {
    r.st.setHwPttEnabled(true);
    r.st.setCwHangDelayMs(0);
    r.st.setOcAccessory(OcAccessory::Off);
    Slots xv(r);
    auto &st = r.st;
    const std::string name = caseName;
    for (const bool paOff : {false, true}) {
        xv.two(paOff);
        const std::string pa = paOff ? ", PA off" : ", PA on";
        const std::string split = name + ", split" + pa, xit = name + ", XIT" + pa,
                          shift = name + ", repeater" + pa, away = name + ", VFO A moved" + pa;
        r.mode(kUsb);
        caseName = split.c_str();
        splitAt(r, k2m, k20);
        xvtrRefuses(r, kOutsideText, [&] { st.setSplitEnabled(false); }, paOff);

        r.mode(kUsb);
        caseName = away.c_str();
        splitAt(r, k2m, k20);
        xvtrRefuses(r, kOutsideText, [&] { st.setRx1FreqHz(k20 + 5000); }, false);

        r.mode(kUsb);
        caseName = xit.c_str();
        simplexAt(r, 147999000);
        st.setXitOffsetHz(5000);
        st.setXitEnabled(true);
        xvtrRefuses(r, kOutsideText, [&] { st.setXitEnabled(false); }, paOff);

        r.mode(kUsb);
        caseName = shift.c_str();
        splitAt(r, 147700000, 148300000);
        st.setRptActive(true);
        xvtrRefuses(r, kOutsideText, [&] { st.setVfoBHz(147100000); }, paOff);
        st.setSplitEnabled(false);
        caseName = name.c_str();
    }
    SAME(r.timeouts, 0);
    st.setXvtrSlots(nullptr);
}

// Rule 2: on two of them, as for a satellite.  The PA is off if either wants that, and
// receive only on either refuses.
static void xvtrTwo(Rig &r) {
    r.st.setHwPttEnabled(true);
    r.st.setCwHangDelayMs(0);
    r.st.setOcAccessory(OcAccessory::Off);
    Slots xv(r);
    auto &st = r.st;
    const std::string name = caseName;
    for (const bool aOff : {false, true}) {
        for (const bool bOff : {false, true}) {
            const std::string in = name + (aOff ? ", A off" : ", A on") + (bOff ? ", B off" : ", B on");
            caseName = in.c_str();
            const bool pa = !aOff && !bOff;
            xv.two(aOff);
            xv.seventy(bOff);
            splitAt(r, k2m, k70);
            for (const Way way : {Way::Mox, Way::Tune, Way::TwoTone, Way::Vox, Way::Tci, Way::Foot}) {
                r.mode(kUsb);
                CHECK(paBit() == pa);
                press(r, way);
                spin(150);
                CHECK(st.moxActive() && paBit() == pa);
                CHECK((r.radio.rfDuring(50) > 0) == pa);
                SAME(sentHz(), 28200000 - (way == Way::Tune ? 600 : 0));
                REFUSED("");
                letGo(r, way);
                spin(kUpMs);
            }
            r.mode(kCwu);
            CHECK(st.sendCw("E"));
            CHECK((r.radio.rfDuring(200) > 0) == pa);
            spin(500);
            r.radio.key(true);
            CHECK((r.radio.rfDuring(200) > 0) == pa);
            r.radio.key(false);
            spin(700);
            REFUSED("");
        }
    }
    // With VFO A not on one, the one that transmits decides, as ever.
    for (const bool bOff : {false, true}) {
        const std::string in = name + ", VFO A on HF" + (bOff ? ", B off" : ", B on");
        caseName = in.c_str();
        r.mode(kUsb);
        xv.two(!bOff);
        xv.seventy(bOff);
        splitAt(r, k20, k70);
        press(r, Way::Mox);
        spin(150);
        CHECK(st.moxActive() && paBit() == !bOff);
        REFUSED("");
        letGo(r, Way::Mox);
        spin(150);
    }
    struct Only { const char *what; bool two, seventy; quint32 a, b; };
    for (const Only &o : {Only{"VFO A receive only", true, false, k2m, k70},
                          Only{"transmit receive only", false, true, k2m, k70},
                          Only{"receive only, transmit on HF", true, false, k2m, k20}}) {
        const std::string in = name + ", " + o.what;
        caseName = in.c_str();
        r.mode(kUsb);
        xv.two(false, o.two);
        xv.seventy(false, o.seventy);
        splitAt(r, o.a, o.b);
        xvtrRefuses(r, kRxOnlyText, [&] {
            if (o.b == k20) st.setRx1FreqHz(k20);
            else { xv.two(); xv.seventy(); }
        }, false);
    }
    SAME(r.timeouts, 0);
    st.setXvtrSlots(nullptr);
}

// Rule 3: a repeater shift from one slot into another only if both are the same transverter.
static void xvtrShift(Rig &r) {
    r.st.setHwPttEnabled(true);
    r.st.setCwHangDelayMs(0);
    r.st.setOcAccessory(OcAccessory::Off);
    Slots xv(r);
    auto &st = r.st;
    const std::string name = caseName;
    constexpr quint32 lowHz = 145500000, highHz = 146100000;
    const auto low = [&](double lo, double err, bool paOff, bool rxOnly) {
        xv.all.setSlot(0, true, "2m low", 144e6, 145999999, lo, err, paOff, rxOnly);
    };
    xv.all.setSlot(2, true, "2m high", 146e6, 148e6, 116e6, 0, false, false);
    const auto shifted = [&](quint32 a, quint32 b) { splitAt(r, a, b); st.setRptActive(true); CHECK(st.rptActive()); };
    struct Pair { const char *what; double lo, err; bool paOff, rxOnly; const char *why; };
    for (const Pair &p : {Pair{"the same", 116e6, 0, false, false, ""},
                          Pair{"offset", 117e6, 0, false, false, kShiftText},
                          Pair{"error", 116e6, 300, false, false, kShiftText},
                          Pair{"PA", 116e6, 0, true, false, kShiftText},
                          Pair{"receive only", 116e6, 0, false, true, kRxOnlyText}}) {
        for (const bool up : {true, false}) {
            const std::string in = name + ", " + p.what + (up ? ", up" : ", down");
            caseName = in.c_str();
            r.mode(kUsb);
            low(p.lo, p.err, p.paOff, p.rxOnly);
            up ? shifted(lowHz, highHz) : shifted(highHz, lowHz);
            if (*p.why) {
                if (up) xvtrRefuses(r, p.why, [&] { low(116e6, 0, false, false); }, false);
                low(p.lo, p.err, p.paOff, p.rxOnly);
                CHECK(!paBit());
            }
            press(r, Way::Mox);
            spin(150);
            CHECK(st.moxActive() == !*p.why);
            REFUSED(p.why);
            letGo(r, Way::Mox);
            spin(150);
            if (p.rxOnly) continue;
            st.setRptActive(false);                   // as plain split it is two transverters
            spin(100);
            REFUSED("");
            press(r, Way::Mox);
            spin(150);
            CHECK(st.moxActive() && paBit() == !p.paOff);
            letGo(r, Way::Mox);
            spin(150);
        }
    }
    // Inside one slot, and on HF, a shift is a shift.
    caseName = "xvtr-shift, one slot";
    r.mode(kUsb);
    for (const auto &[a, b] : {std::pair{146700000u, 146100000u}, std::pair{29640000u, 29540000u}}) {
        shifted(a, b);
        press(r, Way::Mox);
        spin(150);
        CHECK(st.moxActive() && paBit());
        REFUSED("");
        letGo(r, Way::Mox);
        spin(150);
    }
    st.setXvtrSlots(nullptr);
}

// Rule 5: at the edges it is what is sent that counts, not the dial.  CW is a pitch off
// it, and outside CW Tune moves the oscillator 600 Hz away and comes back with its tone.
static void xvtrEdges(Rig &r) {
    r.st.setOcAccessory(OcAccessory::Off);
    Slots xv(r);
    auto &st = r.st;
    const std::string name = caseName;
    constexpr quint32 lowHz = 144000000, highHz = 148000000;
    constexpr int kAm = 6, pitch = 700;
    st.setCwPitchHz(pitch);
    struct At { const char *what; int mode; Way way; quint32 hz; int off; bool sent; };
    const std::vector<At> ats = {
        {"voice, low end", kUsb, Way::Mox, lowHz, 0, true},
        {"voice, high end", kUsb, Way::Mox, highHz, 0, true},
        {"CWU at the end", kCwu, Way::Mox, highHz - pitch, pitch, true},
        {"CWU over it", kCwu, Way::Mox, highHz - pitch + 1, pitch, false},
        {"CWU, low end", kCwu, Way::Mox, lowHz, pitch, true},
        {"CWL at the end", kCwl, Way::Mox, lowHz + pitch, -pitch, true},
        {"CWL over it", kCwl, Way::Mox, lowHz + pitch - 1, -pitch, false},
        {"CWL, high end", kCwl, Way::Mox, highHz, -pitch, true},
        {"USB Tune at the end", kUsb, Way::Tune, lowHz + 600, -600, true},
        {"USB Tune over it", kUsb, Way::Tune, lowHz + 599, -600, false},
        {"USB Tune, high end", kUsb, Way::Tune, highHz, -600, true},
        {"LSB Tune at the end", kLsb, Way::Tune, highHz - 600, 600, true},
        {"LSB Tune over it", kLsb, Way::Tune, highHz - 599, 600, false},
        {"AM Tune, low end", kAm, Way::Tune, lowHz, 0, true},
        {"CWU Tune at the end", kCwu, Way::Tune, highHz - pitch, pitch, true},
        {"CWU Tune over it", kCwu, Way::Tune, highHz - pitch + 1, pitch, false},
        {"CWU text at the end", kCwu, Way::Text, highHz - pitch, pitch, true},
        {"CWU text over it", kCwu, Way::Text, highHz - pitch + 1, pitch, false},
    };
    for (const At &at : ats) {
        const std::string in = name + ", " + at.what;
        caseName = in.c_str();
        r.mode(at.mode);
        simplexAt(r, at.hz);
        spin(100);
        REFUSED("");
        // Asked as the console and MCP do, before Tune is on.
        press(r, at.way);
        spin(150);
        if (at.way == Way::Text) CHECK(st.cwKeyerBusy() == at.sent);
        else CHECK(st.moxActive() == at.sent);
        REFUSED(at.sent ? "" : kOutsideText);
        CHECK(paBit() == (at.sent || at.off == -600 || at.off == 600));
        if (at.sent) SAME(sentHz(), int(at.hz) + at.off - 116000000);
        letGo(r, at.way);
        spin(150);
        CHECK(!st.tuneEnabled());
        // As TCI does: on, and then keyed.
        if (at.way == Way::Tune) {
            st.setTuneEnabled(true);
            st.requestMox(true);
            spin(150);
            CHECK(st.moxActive() == at.sent && st.tuneEnabled() == at.sent);
            REFUSED(at.sent ? "" : kOutsideText);
            letGo(r, Way::Mox);
            spin(150);
            CHECK(!st.tuneEnabled());
        }
        if (at.way == Way::Tune && at.mode != kCwu) {     // voice is still there
            press(r, Way::Mox);
            spin(150);
            CHECK(st.moxActive() && paBit() && !st.tuneEnabled());
            REFUSED("");
            SAME(sentHz(), int(at.hz) - 116000000);
            letGo(r, Way::Mox);
            spin(150);
        }
        spin(300);
    }
    // The pitch and the mode carry it over the end as well.
    caseName = "xvtr-edges, pitch";
    r.mode(kCwu);
    simplexAt(r, highHz - 700);
    CHECK(paBit());
    st.setCwPitchHz(701);
    CHECK(!paBit());
    CHECK(!st.sendCw("E"));
    REFUSED(kOutsideText);
    st.setCwPitchHz(700);
    REFUSED("");
    CHECK(paBit());
    caseName = "xvtr-edges, mode";
    simplexAt(r, highHz);
    CHECK(!paBit());
    r.mode(kUsb);
    CHECK(paBit());
    // VFO A over the end, and CW inside: it goes through the transverter, which wants
    // the PA off.
    caseName = "xvtr-edges, from outside";
    xv.two(true);
    r.mode(kCwl);
    simplexAt(r, highHz + 300);
    CHECK(!paBit());
    r.mode(kUsb);
    CHECK(paBit());
    st.setXvtrSlots(nullptr);
}

// HF, and one transverter, as they always were: no refusal, no wait, the PA where it was.
static void xvtrNormal(Rig &r) {
    r.st.setCwHangDelayMs(0);
    r.st.setOcAccessory(OcAccessory::Off);
    Slots xv(r);
    auto &st = r.st;
    const std::string name = caseName;
    struct Use { const char *what; quint32 a, b; bool rpt; int xit; };
    const std::vector<Use> uses = {
        {"HF", k20, 0, false, 0},
        {"HF split across", k40, k20, false, 0},
        {"HF shift", 29640000, 29540000, true, 0},
        {"HF XIT", k20, 0, false, 3000},
        {"HF XIT off the band", 14349000, 0, false, 5000},
        {"2 m", k2m, 0, false, 0},
        {"2 m split", k2m, 144350000, false, 0},
        {"2 m shift", 145700000, 145100000, true, 0},
        {"2 m XIT", k2m, 0, false, -3000},
        {"2 m, low end", 144000600, 0, false, 0},
    };
    for (const bool paOff : {false, true}) {
        xv.two(paOff);
        for (const Use &u : uses) {
            const std::string in = name + ", " + u.what + (paOff ? ", PA off" : ", PA on");
            caseName = in.c_str();
            const bool pa = u.a < 50000000 || !paOff;
            st.setXitEnabled(false);
            r.mode(kUsb);
            simplexAt(r, u.a);
            if (u.b) splitAt(r, u.a, u.b);
            st.setRptActive(u.rpt);
            st.setXitOffsetHz(u.xit);
            st.setXitEnabled(u.xit != 0);
            const quint32 tx = quint32(int(u.b ? u.b : u.a) + u.xit);
            CHECK(st.txFreqHz() == tx && paBit() == pa);    // at once
            const int hz = u.a < 50000000 ? int(tx) : int(tx) - 116000000;
            for (const Way way : {Way::Mox, Way::Tune, Way::Vox}) {
                QElapsedTimer t; t.start();
                press(r, way);
                while (!lyra::wire::XmitBit && t.elapsed() < 500) spin(1);
                CHECK(lyra::wire::XmitBit && t.elapsed() < (way == Way::Vox ? 120 : 60));   // VOX looks every 50 ms
                spin(100);
                CHECK(st.moxActive() && paBit() == pa);
                SAME(sentHz(), hz - (way == Way::Tune ? 600 : 0));
                REFUSED("");
                letGo(r, way);
                spin(kUpMs);
                CHECK(paBit() == pa && !st.moxActive());
            }
            r.mode(kCwu);
            CHECK(paBit() == pa);
            r.radio.key(true);
            CHECK((r.radio.rfDuring(60) > 0) == pa);
            r.radio.key(false);
            spin(500);
            CHECK(st.sendCw("E"));
            CHECK((r.radio.rfDuring(200) > 0) == pa);
            REFUSED("");
            spin(400);
        }
    }
    SAME(r.timeouts, 0);
    st.setXvtrSlots(nullptr);
}

// Rule 4: while transmitting, a change that would break these is refused, and it stops.
static const char *const kStoppedText =
    "Transmit stopped. That change affects a transverter, so make it on receive.";
static void xvtrChanges(Rig &r, On on) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::Off);
    st.setCwHangDelayMs(0);
    st.setCwKeyerSpeedWpm(5);                         // a mark lasts 720 ms
    Slots xv(r);
    lyra::ui::MemoryStore memories(nullptr, &st);
    lyra::ui::MemoryStore::Preset shifted;
    shifted.freq = 145500000;
    shifted.offsetHz = 600000;
    shifted.name = "shift";
    memories.clearAll();
    CHECK(memories.addPreset(shifted));
    const std::string name = caseName;
    const auto high = [&](bool on, double lo = 116e6) {
        xv.all.setSlot(2, on, "2m high", 146e6, 148e6, lo, 0, false, false);
    };
    const auto low = [&](bool paOff = false, bool rxOnly = false, double lo = 116e6) {
        xv.all.setSlot(0, true, "2m low", 144e6, 145999999, lo, 0, paOff, rxOnly);
    };
    const auto stored = [] {
        QSettings s;
        QString all;
        for (const QString &k : s.allKeys())
            if (k.contains("xvtr/") || k.contains("xit") || k.contains("rptActive") || k.contains("splitEnabled")
                || k.contains("vfoBHz") || k.contains("freqHz") || k.contains("rx2FreqHz"))
                all += k + '=' + s.value(k).toString() + '\n';
        return all;
    };
    const auto state = [&] {
        QString s = QString("%1 %2 %3 %4 %5 %6 %7 %8").arg(st.rx1FreqHz()).arg(st.vfoBHz()).arg(st.rx2FreqHz())
            .arg(st.txFreqHz()).arg(st.splitEnabled()).arg(st.rptActive()).arg(st.xitEnabled()).arg(st.xitOffsetHz());
        for (int i = 0; i < 3; ++i)
            s += QString(" %1.%2.%3.%4.%5").arg(xv.all.slotEnabled(i)).arg(xv.all.slotLoHz(i), 0, 'f', 0)
                .arg(xv.all.slotRfHiHz(i), 0, 'f', 0).arg(xv.all.slotDisablePa(i)).arg(xv.all.slotRxOnly(i));
        return s;
    };
    struct Change { const char *what; bool refused; std::function<void()> before, now; };
    const std::vector<Change> changes = {
        {"split on, to HF", true, [&] { simplexAt(r, k2m); st.setVfoBHz(k20); }, [&] { st.setSplitEnabled(true); }},
        {"split off, PA on", true, [&] { xv.seventy(true); splitAt(r, k2m, k70); }, [&] { st.setSplitEnabled(false); }},
        {"XIT on", true, [&] { simplexAt(r, 147997000); st.setXitOffsetHz(5000); }, [&] { st.setXitEnabled(true); }},
        {"XIT off", true, [&] { splitAt(r, k2m, 147990000); st.setXitOffsetHz(-5000); st.setXitEnabled(true);
                                st.setVfoBHz(148003000); }, [&] { st.setXitEnabled(false); }},
        {"XIT offset", true, [&] { simplexAt(r, 147997000); st.setXitOffsetHz(500); st.setXitEnabled(true); },
         [&] { st.setXitOffsetHz(5000); }},
        {"VFO B out", true, [&] { splitAt(r, k2m, 144350000); }, [&] { st.setVfoBHz(k20); }},
        {"RX2 out", true, [&] { splitAt(r, k2m, 144350000); st.setSubEnabled(true); }, [&] { st.setRx2FreqHz(k20); }},
        {"VFO A in", true, [&] { splitAt(r, k20, 14060000); }, [&] { st.setRx1FreqHz(k2m); }},
        {"VFO A out, PA on", true, [&] { xv.two(true); splitAt(r, k2m, k70); }, [&] { st.setRx1FreqHz(k20); }},
        {"VFO A out, simplex, PA on", true, [&] { xv.two(true); simplexAt(r, k2m); }, [&] { st.setRx1FreqHz(k20); }},
        // The repeater button isn't refused: xvtr-repeater.
        {"VFO B in a shift", true, [&] { low(); high(true, 117e6); splitAt(r, 145500000, 145100000); st.setRptActive(true); },
         [&] { st.setVfoBHz(146100000); }},
        {"memory", true, [&] { low(); high(true, 117e6); simplexAt(r, 145400000); }, [&] { memories.recall(0); }},
        {"one-click jump", true, [&] { splitAt(r, k20, 14060000); },
         [&] { if (!st.txBlocksBandJump(k2m)) st.setRx1FreqHz(k2m); }},
        {"console's jump, VFO B", true, [&] { splitAt(r, k2m, 144350000); },
         [&] { if (!st.txBlocksJumpFrom(st.vfoBHz(), k20)) st.setVfoBHz(k20); }},
        {"slot off", true, [&] { low(); high(true); splitAt(r, 145500000, 146500000); }, [&] { high(false); }},
        {"slot receive only", true, [&] { simplexAt(r, k2m); }, [&] { xv.two(false, true); }},
        {"slot PA on", true, [&] { xv.two(true); simplexAt(r, k2m); }, [&] { xv.two(false); }},
        {"slot's offset in a shift", true, [&] { low(); high(true); splitAt(r, 145500000, 146100000); st.setRptActive(true); },
         [&] { high(true, 117e6); }},
        {"slot put under VFO A", true, [&] { xv.off(0); splitAt(r, k2m, k20); }, [&] { xv.two(); }},
        // And these change nothing about it.
        {"VFO A in the slot", false, [&] { simplexAt(r, k2m); }, [&] { st.setRx1FreqHz(144310000); }},
        {"VFO B in the slot", false, [&] { splitAt(r, k2m, 144350000); }, [&] { st.setVfoBHz(144360000); }},
        {"split on in the slot", false, [&] { simplexAt(r, k2m); st.setVfoBHz(144350000); }, [&] { st.setSplitEnabled(true); }},
        {"split off in the slot, PA off", false, [&] { xv.two(true); splitAt(r, k2m, 144350000); },
         [&] { st.setSplitEnabled(false); }},
        {"XIT in the slot", false, [&] { simplexAt(r, k2m); st.setXitOffsetHz(5000); }, [&] { st.setXitEnabled(true); }},
        {"shift between two that are the same", false,
         [&] { low(); high(true); splitAt(r, 145500000, 145100000); st.setRptActive(true); }, [&] { st.setXitOffsetHz(100); }},
        {"another slot", false, [&] { simplexAt(r, k2m); }, [&] { xv.seventy(true, true); }},
        {"HF split on", false, [&] { simplexAt(r, k20); st.setVfoBHz(14060000); }, [&] { st.setSplitEnabled(true); }},
        {"HF VFO A", false, [&] { splitAt(r, k20, 14060000); }, [&] { st.setRx1FreqHz(k40); }},
        {"HF XIT", false, [&] { simplexAt(r, k20); st.setXitOffsetHz(5000); }, [&] { st.setXitEnabled(true); }},
        {"HF shift", false, [&] { splitAt(r, 29640000, 29540000); }, [&] { st.setRptActive(true); }},
        {"a slot, on HF", false, [&] { simplexAt(r, k20); }, [&] { xv.two(true, true); }},
    };
    const bool cw = on == On::Key || on == On::Text;
    for (const Change &c : changes) {
        const std::string in = name + ", " + c.what;
        caseName = in.c_str();
        r.mode(cw ? kCwu : kUsb);
        st.setXitEnabled(false);
        st.setXitOffsetHz(0);
        st.setSubEnabled(false);
        simplexAt(r, k20);
        xv.two();
        xv.seventy();
        xv.off(2);
        c.before();
        spin(200);
        const bool pa = paBit();
        const auto start = [&] {
            if (on == On::Mox) press(r, Way::Mox);
            else if (on == On::Tune) press(r, Way::Tune);
            else if (on == On::Key) r.radio.key(true);
            else CHECK(st.sendCw("TTTTTTTTTT"));
            spin(150);
            CHECK((r.radio.rfDuring(80) > 0) == pa);
            REFUSED("");
        };
        start();
        const QString was = state(), saved = stored();
        c.now();
        CHECK((state() == was) == c.refused);
        CHECK((stored() == saved) == c.refused);
        REFUSED(c.refused ? kStoppedText : "");
        for (int i = 0; i < 120 && !pa; ++i) { CHECK(!paBit()); spin(1); }
        if (c.refused) {
            spin(pa ? 120 : 1);
            CHECK(!st.moxActive() && !lyra::wire::XmitBit && !st.tuneEnabled() && !st.cwKeyerBusy());
            SAME(r.radio.rfDuring(400), 0);           // a key that is still down as well
            CHECK(state() == was);
            REFUSED(kStoppedText);
            r.radio.key(false);
            letGo(r, Way::Mox);
            spin(kUpMs);
            CHECK(paBit() == pa);
            start();                                  // as before, and told no longer
            letGo(r, Way::Mox);
            st.abortCw();
            r.radio.key(false);
            spin(kUpMs + 200);
            c.now();                                  // on receive it is let in
            CHECK(state() != was);
        } else {
            CHECK(on == On::Mox || on == On::Tune ? st.moxActive() : true);
            if (pa) CHECK(r.radio.rfDuring(100) > 0);
            letGo(r, Way::Mox);
            st.abortCw();
            r.radio.key(false);
            spin(kUpMs + 200);
        }
    }
    // What the operator was told goes with the next press, or in a while.
    if (on == On::Mox) {
        caseName = "xvtr-changes-mox, told";
        r.mode(kUsb);
        xv.two();
        simplexAt(r, k2m);
        st.setVfoBHz(k20);
        press(r, Way::Mox);
        spin(150);
        st.setSplitEnabled(true);
        REFUSED(kStoppedText);
        spin(150);
        st.setTxEnabled(false);
        press(r, Way::Mox);
        REFUSED("TX is off. Turn it on to transmit.");
        letGo(r, Way::Mox);
        st.setTxEnabled(true);
        REFUSED("");
        press(r, Way::Mox);
        spin(150);
        st.setSplitEnabled(true);
        spin(9000);
        REFUSED(kStoppedText);
        spin(1500);
        REFUSED("");
    }
    memories.clearAll();
    st.setXvtrSlots(nullptr);
}

// What can't be refused, as it isn't the stream's to say: the mode and the pitch.  And
// Tune under MOX.
static void xvtrMoves(Rig &r) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::Off);
    st.setCwHangDelayMs(0);
    st.setCwKeyerSpeedWpm(5);
    Slots xv(r);
    st.setCwPitchHz(700);
    const auto stopped = [&](const char *why) {
        spin(100);
        CHECK(!st.moxActive() && !lyra::wire::XmitBit && !st.tuneEnabled() && !st.cwKeyerBusy());
        SAME(r.radio.rfDuring(200), 0);
        REFUSED(why);
    };
    for (const bool key : {false, true}) {
        caseName = key ? "xvtr-moves, pitch, KEY jack" : "xvtr-moves, pitch, text";
        r.mode(kCwu);
        simplexAt(r, 147999300);
        if (key) r.radio.key(true);
        else CHECK(st.sendCw("TTTTTTTTTT"));
        spin(150);
        CHECK(r.radio.rfDuring(80) > 0);
        st.setCwPitchHz(701);
        CHECK(!paBit());                              // before the oscillator moves
        stopped(kOutsideText);
        st.setCwPitchHz(700);
        if (key) {
            SAME(r.radio.rfDuring(200), 0);
            REFUSED(kHeldText);
            r.radio.key(false);
        }
        spin(kUpMs);
        REFUSED("");
        CHECK(paBit());
        spin(500);
    }
    caseName = "xvtr-moves, mode";
    r.mode(kUsb);
    simplexAt(r, 148000000);
    press(r, Way::Mox);
    spin(150);
    CHECK(r.radio.rfDuring(80) > 0);
    r.mode(kCwu);
    CHECK(!paBit());
    stopped(kOutsideText);
    letGo(r, Way::Mox);
    r.mode(kUsb);
    spin(100);
    REFUSED("");
    CHECK(paBit());

    caseName = "xvtr-moves, Tune under MOX";
    simplexAt(r, 144000000);
    press(r, Way::Mox);
    spin(150);
    st.setTuneEnabled(true);
    CHECK(!st.tuneEnabled());
    SAME(sentHz(), 28000000);
    stopped(kStoppedText);
    letGo(r, Way::Mox);

    // With VFO A out of it only what is sent is in the slot, which wants the PA off.  The
    // mode takes it out: the PA doesn't come back under the key.
    caseName = "xvtr-moves, PA under the key";
    xv.two(true);
    r.mode(kCwl);
    simplexAt(r, 148000300);
    CHECK(!paBit());
    r.radio.key(true);
    spin(200);
    r.mode(kUsb);
    for (int i = 0; i < 300; ++i) { CHECK(!paBit()); spin(1); }
    SAME(r.radio.rfDuring(100), 0);
    r.radio.key(false);
    spin(kUpMs);
    CHECK(paBit());
    st.setXvtrSlots(nullptr);
}

// The repeater button puts split on first, which may use two transverters, and then says
// it is a shift, which may not.  On the air that stops it, but the flag stays with split:
// without it the next key-down would pass for a satellite's split.
static void xvtrRepeater(Rig &r) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::Off);
    st.setCwHangDelayMs(0);
    st.setCwKeyerSpeedWpm(5);
    const std::string name = caseName;
    const auto saved = [](const char *key) { return QSettings().value(key).toBool(); };
    {
        // Nothing saved: Lyra's own examples, all with the PA off, so there is no RF to see.
        lyra::ui::XvtrSlots shipped(&st, nullptr);
        for (const On on : {On::Mox, On::Tune, On::Text}) {
            const std::string in = name + ", as shipped, "
                + (on == On::Mox ? "MOX" : on == On::Tune ? "Tune" : "text");
            caseName = in.c_str();
            r.mode(on == On::Text ? kCwu : kUsb);
            simplexAt(r, 145500000);
            st.setVfoBHz(k70);
            spin(200);
            if (on == On::Text) CHECK(st.sendCw("TTTTTTTTTT"));
            else press(r, on == On::Mox ? Way::Mox : Way::Tune);
            spin(230);
            CHECK(on == On::Text ? st.cwKeyerBusy() : st.moxActive());
            REFUSED("");
            st.setSplitEnabled(true);                 // as the button does
            st.setRptActive(true);
            CHECK(st.splitEnabled() && st.rptActive());
            CHECK(saved("tx/splitEnabled") && saved("tx/rptActive"));
            REFUSED(kShiftText);
            spin(120);
            CHECK(!st.moxActive() && !lyra::wire::XmitBit && !st.tuneEnabled() && !st.cwKeyerBusy());
            letGo(r, Way::Mox);
            spin(kUpMs);
            press(r, Way::Mox);
            spin(120);
            CHECK(!st.moxActive() && !lyra::wire::XmitBit);
            REFUSED(kShiftText);
            letGo(r, Way::Mox);
            spin(60);
            st.setVfoBHz(144900000);                  // inside 2 m
            CHECK(st.rptActive());
            REFUSED("");
            press(r, Way::Mox);
            spin(150);
            CHECK(st.moxActive() && !paBit());
            letGo(r, Way::Mox);
            spin(kUpMs);
        }
        st.setXvtrSlots(nullptr);
    }
    Slots xv(r);
    xv.all.setSlot(0, true, "2m low", 144e6, 145999999, 116e6, 0, false, false);
    for (const bool paOff : {false, true}) {
        xv.all.setSlot(2, true, "2m high", 146e6, 148e6, 117e6, 0, paOff, false);
        for (const On on : {On::Mox, On::Tune, On::Key, On::Text}) {
            static const char *const by[] = {"MOX", "Tune", "KEY jack", "text"};
            const std::string in = name + ", " + by[int(on)] + (paOff ? ", PA off" : ", PA on");
            caseName = in.c_str();
            r.mode(on == On::Key || on == On::Text ? kCwu : kUsb);
            simplexAt(r, 145500000);
            st.setVfoBHz(146100000);
            spin(200);
            if (on == On::Mox) press(r, Way::Mox);
            else if (on == On::Tune) press(r, Way::Tune);
            else if (on == On::Key) r.radio.key(true);
            else CHECK(st.sendCw("TTTTTTTTTT"));
            spin(150);
            CHECK(r.radio.rfDuring(80) > 0);
            REFUSED("");
            st.setSplitEnabled(true);                 // as the button does
            st.setRptActive(true);
            CHECK(!paBit());                          // at once
            CHECK(st.splitEnabled() && st.rptActive());
            CHECK(saved("tx/splitEnabled") && saved("tx/rptActive"));
            REFUSED(kShiftText);
            spin(120);
            CHECK(!st.moxActive() && !lyra::wire::XmitBit && !st.tuneEnabled() && !st.cwKeyerBusy());
            SAME(r.radio.rfDuring(400), 0);           // a key that is still down as well
            REFUSED(kShiftText);
            r.radio.key(false);
            letGo(r, Way::Mox);
            spin(kUpMs);
            press(r, Way::Mox);                       // and the next one is refused for it
            spin(120);
            CHECK(!st.moxActive() && !lyra::wire::XmitBit && !paBit());
            REFUSED(kShiftText);
            letGo(r, Way::Mox);
            spin(60);
            st.setVfoBHz(144900000);                  // a shift that stays on the one
            CHECK(st.rptActive());
            REFUSED("");
            press(r, Way::Mox);
            spin(150);
            CHECK(st.moxActive() && paBit());
            letGo(r, Way::Mox);
            spin(kUpMs);
        }
    }
    st.setXvtrSlots(nullptr);
}

// The end of the link ends Tune, and gives the PA back for what is sent without it.  Tune
// again at the same place goes through the transverter as before, which wants the PA off.
static void tuneAgain(Rig &r, const std::string &name) {
    auto &st = r.st;
    const auto tune = [&] {                           // from just over the end, 600 Hz lower
        press(r, Way::Tune);
        spin(150);
        CHECK(st.moxActive() && st.tuneEnabled());
        SAME(sentHz(), 147999700 - 116000000);
        CHECK(!paBit());
        SAME(r.radio.rfDuring(200), 0);
    };
    for (const bool split : {false, true}) {
        for (const bool lost : {true, false}) {
            const std::string in = name + (split ? ", split" : ", simplex")
                + (lost ? ", link lost" : ", disconnected");
            caseName = in.c_str();
            if (split) splitAt(r, k20, 148000300);
            else simplexAt(r, 148000300);
            spin(100);
            CHECK(paBit());
            tune();
            if (lost) { r.radio.frames = false; spin(1000); }
            reconnect(r);
            CHECK(!st.moxActive() && !st.tuneEnabled());
            CHECK(startRadioOf(st, [] { return true; }));
            spin(300);
            CHECK(paBit());
            tune();                                   // the dial hasn't moved
            letGo(r, Way::Tune);
            spin(200);
            CHECK(paBit());
        }
    }
}
static void xvtrReconnect(Rig &r) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::Off);
    r.mode(kUsb);
    const std::string name = caseName;
    {
        lyra::ui::XvtrSlots shipped(&st, nullptr);    // nothing saved: Lyra's own examples
        CHECK(shipped.slotEnabled(0) && shipped.slotEnabled(1) && shipped.slotEnabled(2));
        tuneAgain(r, name + ", as shipped");
        st.setXvtrSlots(nullptr);
    }
    Slots xv(r);
    xv.two(true);
    tuneAgain(r, name);
    st.setXvtrSlots(nullptr);
}

// A straight key or a dash paddle on a line that always reads high: only its RF shows it.
static void xvtrStuck(Rig &r) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::Off);
    Slots xv(r);
    r.mode(kCwu);
    simplexAt(r, k2m);
    st.setVfoBHz(k20);
    spin(300);
    r.radio.dash = true;
    spin(300);
    CHECK(r.radio.rfDuring(100) > 0);
    st.setSplitEnabled(true);
    CHECK(!st.splitEnabled());
    REFUSED(kStoppedText);
    spin(30);
    SAME(r.radio.rfDuring(3000), 0);
    r.radio.dash = false;
    spin(300);
    st.setTxEnabled(false);
    st.setTxEnabled(true);
    spin(100);
    r.radio.dash = true;
    CHECK(r.radio.rfDuring(200) > 0);
    r.radio.dash = false;
    st.setXvtrSlots(nullptr);
}

// The foot switch, a TCI program, and Protocol 2, which has no PA bit here.
static void xvtrWays(Rig &r) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::Off);
    Slots xv(r);
    lyra::ui::TciServer tci(nullptr, &st, nullptr, nullptr);   // never started: no socket
    const auto line = [&](const char *s) {
        QMetaObject::invokeMethod(&tci, "onTextMessage", Qt::DirectConnection, Q_ARG(QString, QString::fromLatin1(s)));
    };
    caseName = "xvtr-ways, foot switch";
    st.setHwPttEnabled(true);
    r.mode(kUsb);
    simplexAt(r, k2m);
    st.setVfoBHz(k20);
    spin(300);
    r.radio.foot = true;
    spin(300);
    CHECK(st.moxActive());
    st.setSplitEnabled(true);
    CHECK(!st.splitEnabled());
    REFUSED(kStoppedText);
    spin(700);
    CHECK(!st.moxActive());                           // still down
    SAME(r.radio.rfDuring(300), 0);
    r.radio.foot = false;
    spin(kUpMs);
    r.radio.foot = true;
    spin(400);
    CHECK(st.moxActive());
    REFUSED("");
    r.radio.foot = false;
    spin(kUpMs);
    st.setHwPttEnabled(false);

    caseName = "xvtr-ways, TCI";
    press(r, Way::Tci);
    spin(150);
    CHECK(st.moxActive());
    line("split_enable:0,true;");
    CHECK(!st.splitEnabled());
    spin(120);
    CHECK(!st.moxActive());
    REFUSED(kStoppedText);
    letGo(r, Way::Tci);
    spin(100);

    caseName = "xvtr-ways, Protocol 2";
    r.radio.tick.stop();
    st.setP2DrivePath(true);
    st.setP2CwHost(true);
    st.setSplitEnabled(true);
    press(r, Way::Mox);
    spin(150);
    CHECK(!st.moxActive());
    REFUSED(kOutsideText);
    letGo(r, Way::Mox);
    st.setSplitEnabled(false);
    REFUSED("");
    press(r, Way::Mox);
    spin(150);
    CHECK(st.moxActive());
    st.setSplitEnabled(true);
    CHECK(!st.splitEnabled());
    spin(120);
    CHECK(!st.moxActive());
    REFUSED(kStoppedText);
    letGo(r, Way::Mox);
    st.setP2CwHost(false);
    st.setP2DrivePath(false);
    st.setXvtrSlots(nullptr);
}

// MCP's client is told the same, by the usual refusal.
static void xvtrMcp(Rig &r) {
    r.st.setOcAccessory(OcAccessory::Off);
    Slots xv(r);
    auto &st = r.st;
    lyra::mcp::EngineServices services;
    services.stream = &st;
    lyra::mcp::EngineTxPort port(services);
    lyra::mcp::TxGuard guard(&port);
    guard.setAllowed(true);
    struct Quiet : lyra::mcp::TxPort {                // the engine's answer, in a radio that streams
        lyra::mcp::EngineTxPort &from;
        explicit Quiet(lyra::mcp::EngineTxPort &p) : from(p) {}
        Radio radio() const override {
            Radio x = from.radio();
            x.streaming = x.consoleTxLive = true;
            x.mode = "USB";
            x.drivePct = x.tuneDrivePct = x.cwDrivePct = 5;
            x.bandProblem = x.twoToneBandProblem = QString();
            return x;
        }
        void keyDown(lyra::mcp::TxKind, const QString &) override {}
        void unkeyAll() override {}
        void releaseOwn(lyra::mcp::TxKind) override {}
    } quiet(port);
    lyra::mcp::TxGuard asks(&quiet);
    asks.setAllowed(true);
    using lyra::mcp::TxKind;
    const auto says = [&](TxKind kind, const char *why, int line) {
        const auto o = asks.refusal(kind);
        const QString message = o.value("message").toString();
        ++checks;
        if (message == QLatin1String(why) && o.value("error").toString() == (*why ? "tx_lockout" : "")) return;
        std::printf("FAIL [%s] line %d  MCP said '%s'\n", caseName, line, message.toUtf8().constData());
        ++failures;
    };
    r.mode(kUsb);
    simplexAt(r, k2m);
    says(TxKind::Mox, "", __LINE__);
    says(TxKind::Tune, "", __LINE__);
    splitAt(r, k2m, k20);
    says(TxKind::Mox, kOutsideText, __LINE__);
    says(TxKind::Tune, kOutsideText, __LINE__);
    splitAt(r, k2m, k70);
    says(TxKind::Mox, "", __LINE__);
    st.setRptActive(true);
    says(TxKind::Mox, kShiftText, __LINE__);
    st.setRptActive(false);
    xv.two(false, true);
    says(TxKind::Mox, kRxOnlyText, __LINE__);
    xv.two();
    simplexAt(r, 144000000);                          // only Tune leaves the slot there
    says(TxKind::Mox, "", __LINE__);
    says(TxKind::Tune, kOutsideText, __LINE__);
    st.setConvertLockout(true);
    says(TxKind::Mox, "a TX lockout is on", __LINE__);
    st.setConvertLockout(false);
    REFUSED("");                                      // the operator pressed nothing
    st.setXvtrSlots(nullptr);
}

// ---- A TCI client that goes away -------------------------------------------

template <auto C, auto P> struct Clients {
    friend QList<lyra::net::WebSocket *> &clientsOf(lyra::ui::TciServer &t) { return t.*C; }
    friend void pruneOf(lyra::ui::TciServer &t) { (t.*P)(); }
};
QList<lyra::net::WebSocket *> &clientsOf(lyra::ui::TciServer &);
void pruneOf(lyra::ui::TciServer &);
template struct Clients<&lyra::ui::TciServer::clients_, &lyra::ui::TciServer::pruneDeadClients>;

// What is written to a client's socket stays in it, with nobody to send it to.
template <auto S, auto O> struct Written {
    friend void keepsWhatItIsSent(lyra::net::TcpSocket &t) { t.*S = lyra::net::TcpSocket::State::Connected; }
    friend QByteArray &writtenTo(lyra::net::TcpSocket &t) { return t.*O; }
};
void keepsWhatItIsSent(lyra::net::TcpSocket &);
QByteArray &writtenTo(lyra::net::TcpSocket &);
template struct Written<&lyra::net::TcpSocket::state_, &lyra::net::TcpSocket::out_>;

// The server's own functions and its clients, and no socket: nothing listens.
struct TciRig {
    lyra::ui::TciServer tci;
    explicit TciRig(HL2Stream &st, lyra::ui::Prefs *pr = nullptr) : tci(pr, &st, nullptr, nullptr) {}
    lyra::net::WebSocket *joins() {
        auto *ws = new lyra::net::WebSocket(new lyra::net::TcpSocket, nullptr);
        ws->state_ = lyra::net::WebSocket::State::Connected;
        QObject::connect(ws, SIGNAL(textMessageReceived(QString)), &tci, SLOT(onTextMessage(QString)));
        QObject::connect(ws, SIGNAL(disconnected()), &tci, SLOT(onClientDisconnected()));
        clientsOf(tci).append(ws);
        return ws;
    }
    static void says(lyra::net::WebSocket *ws, const char *line) {
        emit ws->textMessageReceived(QString::fromLatin1(line));
    }
    // Told by its socket, or found by the server's own look at who is still there.
    void gone(lyra::net::WebSocket *ws, bool told) {
        ws->state_ = lyra::net::WebSocket::State::Unconnected;
        if (told) emit ws->disconnected(); else pruneOf(tci);
        CHECK(!clientsOf(tci).contains(ws));
    }
};

// What a client started stops with it, and nothing else does.
static void tciGone(Rig &r) {
    auto &st = r.st;
    TciRig t(st);
    auto *stays = t.joins();                          // a logger that only listens
    const std::string name = caseName;
    std::string in;
    const auto title = [&](const char *what, bool told) {
        in = name + ", " + what + (told ? ", told" : ", found");
        caseName = in.c_str();
    };
    const auto off = [&] { st.requestMox(false); spin(200); CHECK(!st.moxActive()); };
    for (const bool told : {true, false}) {
        r.mode(kUsb);
        for (const char *key : {"trx:0,true;", "trx:0,true,tci;", "tune:0,true;"}) {
            title(key, told);
            auto *ws = t.joins();
            t.says(ws, key);
            spin(200);
            CHECK(st.moxActive());
            t.gone(ws, told);
            spin(200);
            CHECK(!st.moxActive() && !st.keyIntentOrMox() && !st.tuneEnabled());
            SAME(r.radio.rfDuring(200), 0);
            off();
        }
        title("keyed just now", told);
        auto *ws = t.joins();
        t.says(ws, "trx:0,true;");
        t.gone(ws, told);
        spin(200);
        CHECK(!st.moxActive());
        off();

        // Somebody else's goes on, whatever the client did meanwhile or before.
        for (const char *key : {"", "trx:0,true;", "trx:0,true,tci;"}) {
            title((std::string("under the operator's MOX ") + key).c_str(), told);
            ws = t.joins();
            st.requestMox(true);
            spin(200);
            if (*key) t.says(ws, key);
            spin(100);
            t.gone(ws, told);
            spin(200);
            CHECK(st.moxActive() && r.radio.rfDuring(200) > 0);
            off();
        }
        title("after its own over", told);
        ws = t.joins();
        t.says(ws, "trx:0,true;");
        spin(200);
        t.says(ws, "trx:0,false;");
        spin(200);
        st.requestMox(true);
        spin(200);
        t.gone(ws, told);
        spin(200);
        CHECK(st.moxActive());
        off();

        title("after its own Tune", told);
        ws = t.joins();
        t.says(ws, "tune:0,true;");
        spin(200);
        t.says(ws, "tune:0,false;");
        spin(200);
        st.setTuneEnabled(true);
        st.requestMox(true);
        spin(200);
        t.gone(ws, told);
        spin(200);
        CHECK(st.moxActive() && st.tuneEnabled());
        off();

        title("the foot switch took over", told);
        ws = t.joins();
        t.says(ws, "trx:0,true;");
        spin(200);
        st.requestMoxFromHwPtt(true);
        t.gone(ws, told);
        spin(200);
        CHECK(st.moxActive());
        off();

        title("another client keys", told);
        ws = t.joins();
        auto *other = t.joins();
        t.says(ws, "trx:0,true,tci;");
        spin(200);
        t.says(other, "trx:0,true,tci;");
        t.gone(other, told);
        spin(200);
        CHECK(st.moxActive());
        t.gone(ws, told);
        spin(200);
        CHECK(!st.moxActive());
        off();

        title("Tune asked for under the operator's MOX", told);
        ws = t.joins();
        st.requestMox(true);
        spin(200);
        t.says(ws, "tune:0,true;");
        CHECK(!st.tuneEnabled());
        t.gone(ws, told);
        spin(200);
        CHECK(st.moxActive() && !st.tuneEnabled());
        off();

        // Text, by each way it comes.
        r.mode(kCwu);
        st.setCwKeyerSpeedWpm(25);
        spin(200);
        for (const char *text : {"cw_macros:0,PARIS PARIS PARIS;", "cw_msg:0,PARIS ,PARIS,PARIS;"}) {
            for (const bool terminal : {false, true}) {
                title((std::string(text) + (terminal ? ", terminal" : "")).c_str(), told);
                ws = t.joins();
                if (terminal) t.says(ws, "cw_terminal:true;");
                t.says(ws, text);
                t.says(ws, text);
                CHECK(r.radio.rfDuring(500) > 0);
                t.gone(ws, told);
                spin(150 + 3 * 48);                   // typed letters are waited for that long
                CHECK(!st.cwKeyerBusy() && !st.cwTerminal());
                SAME(lyra::wire::prn->tx[0].cwx_ptt, 0);
                SAME(r.radio.rfDuring(500), 0);
                st.setCwTerminal(false);
                st.abortCw();
                spin(300);
            }
        }
        title("text behind the operator's", told);    // E is 2 edges, T 2, all of N0CALL more
        for (const bool first : {true, false}) {
            ws = t.joins();
            Edges e;
            e.listen(st);
            if (first) st.sendCw("TTTTTTTTTT");
            t.says(ws, "cw_macros:0,N0CALL N0CALL;");
            t.says(ws, "cw_msg:0,,N0CALL,;");
            if (!first) st.sendCw("TTTTTTTTTT");
            untilEdges(e, 3);
            t.gone(ws, told);
            const size_t before = e.count;
            untilSent(r);
            if (first) SAME(e.list.size(), 20);
            else SAME((e.list.size() - before) / 2, 10);
        }
        title("its text is over, the operator's is not", told);
        ws = t.joins();
        t.says(ws, "cw_macros:0,E;");
        spin(500);
        Edges e;
        e.listen(st);
        st.sendCw("TTTTTTTTTT");
        untilEdges(e, 3);
        t.gone(ws, told);
        untilSent(r);
        SAME(e.list.size(), 20);
    }
    caseName = "tci-gone, the last one with the terminal on";
    auto *ws = t.joins();
    t.gone(stays, true);
    t.says(ws, "cw_terminal:true;");
    Edges e;
    e.listen(st);
    st.sendCw("TTTTTTTTTT");
    untilEdges(e, 3);
    t.gone(ws, true);
    untilSent(r);
    SAME(e.list.size(), 20);
    CHECK(!st.cwTerminal());

    // The server being switched off is all of them going.
    r.mode(kUsb);
    for (const char *key : {"trx:0,true;", "tune:0,true;"}) {
        in = name + ", server off, " + key;
        caseName = in.c_str();
        ws = t.joins();
        t.says(ws, key);
        spin(200);
        CHECK(st.moxActive());
        t.tci.stop();
        spin(200);
        CHECK(!st.moxActive());
        off();
    }
}

// Tune ends with the link, and its tone generator too: left on, the next voice over would
// send the tone in place of the voice.
static void tuneStop(Rig &r) {
    auto &st = r.st;
    bool tone = false;
    HL2Stream::TxControl tx;
    tx.setTune = [&tone](bool on) { tone = on; };
    st.registerTxControl(tx);
    r.mode(kUsb);
    spin(300);
    CHECK(st.setTuneEnabled(true));
    st.requestMox(true);
    spin(300);
    CHECK(st.moxActive() && tone);
    reconnect(r);                                     // on the air until its close()
    CHECK(!st.tuneEnabled() && !st.moxActive());
    CHECK(!tone);
    spin(500);
    st.requestMox(true);
    spin(300);
    CHECK(st.moxActive() && !tone);
    st.requestMox(false);
    spin(300);

    // Armed, and the link goes before MOX is there.
    CHECK(st.setTuneEnabled(true));
    CHECK(tone);
    st.close();
    CHECK(!st.tuneEnabled() && !tone);
    st.registerTxControl({});
}

// A frequency that doesn't fit is ignored.  Cut to 32 bits it would be another one.
static void tciFrequency(Rig &r) {
    auto &st = r.st;
    TciRig t(st);
    auto *ws = t.joins();
    st.setRx1FreqHz(14200000);
    spin(100);
    // 2^32 + 7.1 MHz, which 32 bits make 7.1 MHz of.
    for (const char *bad : {"dds:0,4302067296;", "vfo:0,0,4302067296;", "if:0,0,4302067296;",
                            "if:0,0,9223372036854775807;", "dds:0,0;", "dds:0,-14100000;", "vfo:0,0,-14100000;"}) {
        t.says(ws, bad);
        spin(50);
        SAME(st.rx1FreqHz(), 14200000);
    }
    t.says(ws, "dds:0,14100000;");
    spin(50);
    SAME(st.rx1FreqHz(), 14100000);
}

// Tune from a client is a carrier in place of what is on the air, so it is let into its
// own over and nobody else's.  Refused, the client is told that Tune is off.
static void tciTune(Rig &r) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::Off);
    st.setCwHangDelayMs(0);
    TciRig t(st);
    auto *ws = t.joins(), *other = t.joins();
    for (auto *c : {ws, other}) keepsWhatItIsSent(*c->tcp_);
    const std::string name = caseName;
    std::string in;
    const auto title = [&](const char *what) { in = name + ", " + what; caseName = in.c_str(); };
    const auto told = [](lyra::net::WebSocket *c, const char *line) { return writtenTo(*c->tcp_).contains(line); };
    const auto forget = [&] { for (auto *c : {ws, other}) writtenTo(*c->tcp_).clear(); };
    const auto off = [&] {
        r.radio.key(false);
        st.requestMox(false);
        spin(200);
        CHECK(!st.moxActive() && !st.tuneEnabled());
    };
    const auto refused = [&](int line, bool mox) {
        forget();
        t.says(ws, "tune:0,true;");
        spin(100);
        t.says(ws, "tune:0,false;");                  // which stops nobody else's either
        spin(100);
        ++checks;
        if (!st.tuneEnabled() && st.moxActive() == mox && told(ws, "tune:0,false;")
            && !told(ws, "tune:0,true;") && !told(other, "tune:0,"))
            return;
        std::printf("FAIL [%s] line %d  Tune %d, MOX %d, told off %d, on %d, the other %d\n", caseName, line,
                    st.tuneEnabled(), st.moxActive(), told(ws, "tune:0,false;"), told(ws, "tune:0,true;"),
                    told(other, "tune:0,"));
        ++failures;
    };

    simplexAt(r, k20);                                // plain HF: no transverter is set
    r.mode(kUsb);
    title("in receive");
    forget();
    t.says(ws, "tune:0,true;");
    spin(200);
    CHECK(st.moxActive() && st.tuneEnabled());
    CHECK(told(ws, "tune:0,true;") && !told(ws, "tune:0,false;"));
    t.says(ws, "tune:0,false;");
    spin(200);
    CHECK(!st.moxActive() && !st.tuneEnabled());

    title("its own TRX");
    for (const char *key : {"trx:0,true;", "trx:0,true,tci;"}) {
        t.says(ws, key);
        spin(200);
        forget();
        t.says(ws, "tune:0,true;");
        spin(100);
        CHECK(st.moxActive() && st.tuneEnabled());
        CHECK(told(ws, "tune:0,true;") && !told(ws, "tune:0,false;"));
        off();
    }

    title("the operator's MOX");
    st.requestMox(true);
    spin(200);
    refused(__LINE__, true);
    CHECK(r.radio.rfDuring(200) > 0);
    off();
    title("the operator's MOX, on its way");
    st.requestMox(true);
    refused(__LINE__, true);
    off();
    title("the operator's MOX, just let go");
    st.requestMox(true);
    spin(200);
    st.requestMox(false);
    refused(__LINE__, false);
    title("VOX");
    st.requestMoxFromVox(true);
    spin(200);
    refused(__LINE__, true);
    off();
    title("another client's TRX");
    t.says(other, "trx:0,true;");
    spin(200);
    refused(__LINE__, true);
    off();
    title("another client's, and it asked too");
    t.says(other, "trx:0,true;");
    spin(200);
    t.says(ws, "trx:0,true;");
    refused(__LINE__, true);
    off();
    title("the operator took over its own");
    t.says(ws, "trx:0,true;");
    spin(200);
    st.requestMoxFromHwPtt(true);
    refused(__LINE__, true);
    off();

    title("the KEY jack");
    t.says(ws, "trx:0,true;");                        // called off before the radio had it
    t.says(ws, "trx:0,false;");
    spin(200);
    r.mode(kCwu);
    spin(100);
    r.radio.key(true);
    spin(300);
    refused(__LINE__, false);
    title("the KEY jack, between two words");
    r.radio.key(true);
    spin(300);
    r.radio.key(false);
    spin(600);
    CHECK(!st.transmitting() && st.sending());
    refused(__LINE__, false);
    spin(2500);
    title("the KEY jack, after the over");
    t.says(ws, "tune:0,true;");
    spin(200);
    CHECK(st.moxActive() && st.tuneEnabled());
    off();

    title("a lock");
    r.mode(kUsb);
    st.setTxEnabled(false);
    refused(__LINE__, false);
    REFUSED("TX is off. Turn it on to transmit.");
    st.setTxEnabled(true);

    // At the low end of a transverter's band voice is in it and Tune is not.
    title("the end of a slot, its own TRX");
    {
        Slots xv(r);
        simplexAt(r, 144000000);
        t.says(ws, "trx:0,true;");
        spin(200);
        CHECK(st.moxActive());
        forget();
        t.says(ws, "tune:0,true;");
        spin(200);
        CHECK(st.moxActive() && !st.tuneEnabled());   // voice goes on
        CHECK(told(ws, "tune:0,false;"));
        SAME(sentHz(), 28000000);
        // The stream refuses it too, and stops: whoever asked has to know, or a MOX that
        // follows would undo the stop.
        CHECK(!st.setTuneEnabled(true));
        spin(200);
        CHECK(!st.moxActive() && !st.tuneEnabled());
        SAME(r.radio.rfDuring(200), 0);
        simplexAt(r, k2m);
        CHECK(st.setTuneEnabled(true) && st.setTuneEnabled(true));
        CHECK(!st.setTuneEnabled(false));
        simplexAt(r, k20);
        st.setXvtrSlots(nullptr);
    }
}

// ---- The watts cap, measured, for CW without MOX ---------------------------

// The rule is MOX's: over the cap by 30% for 200 ms folds the drive, and at the floor
// it is cut.  Here for key-down time, as an element is shorter than that.
static void cwWatts(Rig &r, const std::string &how) {
    auto &st = r.st;
    st.setTxDriveLevel(255);
    st.setFoldMinDrivePct(10);
    st.setMaxOutputW(1.0);
    st.setCapArmed(true);
    st.setCwKeyerSpeedWpm(25);
    TciRig t(st);
    auto *ws = t.joins();
    const bool mox = how == "mox-paddle";
    const auto start = [&] {
        if (mox) { st.requestMox(true); spin(200); }
        if (how == "typed") st.cwTypeAhead(QStringLiteral("PARIS ").repeated(40));
        else if (how == "macro") sendText(r, 25);
        else if (how == "tci") t.says(ws, ("cw_macros:0," + std::string(240, 'S') + ";").c_str());
        else if (how == "key" || how == "usb-key") r.radio.key(true);
        else r.radio.keyByHand(how == "dits" ? 45 : 25);
    };
    const auto over = [&](bool on, int ms) {          // the CW watch's, or MOX's: 2 s are part of it
        QElapsedTimer w; w.start();
        while (limitOf(st)->isActive() != on && w.elapsed() < ms) spin(5);
        CHECK(limitOf(st)->isActive() == on);
    };
    const auto stop = [&] {
        r.radio.key(false);
        st.abortCw();
        st.requestMox(false);
        over(false, 15000);
        spin(2700);
    };
    std::vector<double> at;
    QObject::connect(&st, &HL2Stream::swrProtectCut, &st, [&] { at.push_back(r.radio.ms); });
    r.radio.ditsOnly = how == "dits";
    r.mode(how == "usb-key" ? kUsb : kCwu);
    spin(100);
    r.radio.fwdW = 1.25;                              // MOX may have that as well
    start();
    spin(2500);
    CHECK(at.empty() && r.radio.rfDuring(500) > 0);
    stop();

    r.radio.fwdW = 3.0;
    const int full = st.txWireDriveByte();
    const auto once = QObject::connect(&st, &HL2Stream::swrProtectCut, &st, [&] { r.radio.fwdW = 1.0; });
    const double from = r.radio.ms;
    start();
    spin(2500);
    SAME(at.size(), 1);                               // one step was enough
    if (!at.empty()) std::printf("info: folded %.0f ms after it was asked for\n", at[0] - from);
    if (how == "key" || how == "usb-key")
        CHECK(!at.empty() && at[0] - from >= 390 && at[0] - from < 1200);   // 400, and a busy machine
    CHECK(st.txWireDriveByte() < full && r.radio.rfDuring(500) > 0);
    CHECK(st.swrProtectReason() == QLatin1String("PWR 3.0 W"));
    SHOWS("");
    stop();
    QObject::disconnect(once);
    at.clear();

    r.radio.fwdW = 3.0;                               // and now none is
    start();
    over(true, 2000);
    if (at.empty()) SAME(st.txWireDriveByte(), full);   // the operator's drive is back
    QElapsedTimer w; w.start();
    while (st.cwStopText().isEmpty() && w.elapsed() < 10000 && (!mox || st.moxActive())) spin(5);
    CHECK(at.size() > 2);
    spin(200);
    CHECK(!st.moxActive());
    SAME(r.radio.rfDuring(1500), 0);
    CHECK(st.swrProtectReason() == QLatin1String("PWR 3.0 W"));
    SHOWS("Stopped: 3.0 W is over your Max cap. Lower the drive, then key again.");
    stop();
    CHECK(paBit());
    SHOWS("");
}

// The cap is in calibrated watts, and what it is just now counts.
static void cwWattsCap(Rig &r) {
    auto &st = r.st;
    int acts = 0;
    QObject::connect(&st, &HL2Stream::swrProtectCut, &st, [&] { ++acts; });
    const auto trim = [&](double t) { for (int i = 0; i < 40; ++i) st.setPwrTrimForBand(i, t); };
    st.setSwrProtectEnabled(false);                   // the cap doesn't need it
    st.setTxDriveLevel(255);
    st.setMaxOutputW(1.0);
    r.mode(kCwu);
    r.radio.keyByHand(25);
    spin(2000);
    SAME(acts, 0);                                    // not armed
    trim(0.4);                                        // 1.2 W
    st.setCapArmed(true);
    spin(2000);
    SAME(acts, 0);
    trim(0.5);                                        // 1.5 W
    spin(1500);
    CHECK(acts > 0);
    r.radio.key(false);
    spin(2700);
    trim(1.0);
    st.setMaxOutputW(4.0);
    acts = 0;
    r.radio.keyByHand(25);
    spin(1500);
    SAME(acts, 0);
    st.setMaxOutputW(1.0);                            // in the middle of it
    spin(1500);
    CHECK(acts > 0);
    CHECK(st.swrProtectReason().startsWith(QLatin1String("PWR")));
}

// The power readings follow an element slowly, so each one goes through what the cap
// allows on its way up and down.  That is no carrier under the cap.  Over it the cap acts
// within 700 ms of key-down time, the 200 ms after key-down that don't count included;
// just under it, never.
static void wattsEdges(Rig &r, int wpm) {
    auto &st = r.st;
    int acts = 0;
    QObject::connect(&st, &HL2Stream::swrProtectCut, &st, [&] { ++acts; r.radio.fwdW = 2.5; });
    st.setTxDriveLevel(255);
    st.setFoldMinDrivePct(10);
    st.setMaxOutputW(2.0);                            // 2.6 W is over it
    st.setCapArmed(true);
    r.mode(kCwu);
    spin(100);
    const std::string name = caseName;
    for (const bool ditsOnly : {true, false}) {
        for (const int slow : {0, 10, 20, 50}) {
            const std::string in = name + (ditsOnly ? ", dits, " : ", text, ") + std::to_string(slow) + " ms";
            caseName = in.c_str();
            r.radio.ditsOnly = ditsOnly;
            r.radio.slowMs = slow;
            r.radio.fwdW = 5.0;
            acts = 0;
            const int before = r.radio.rfSamples;
            const auto downMs = [&] { return (r.radio.rfSamples - before) * r.radio.cycleMs(); };
            r.radio.keyByHand(wpm);
            QElapsedTimer t; t.start();
            while (!acts && downMs() < 1500 && t.elapsed() < 6000) spin(5);
            std::printf("info: %s: %s after %.0f ms of key-down\n", caseName, acts ? "acted" : "nothing", downMs());
            CHECK(acts == 1 && downMs() <= 700);
            r.radio.fwdW = 2.5;                       // on with it, just under
            acts = 0;
            spin(2000);
            SAME(acts, 0);
            CHECK(r.radio.rfDuring(300) > 0);
            r.radio.key(false);
            spin(2700);
        }
    }
    SAME(r.timeouts, 0);
}

// What clears it is a carrier back under the cap for as long as it takes to act: 200 ms
// of key-down time, also in many short elements.  Less than that is an edge.
static void wattsBack(Rig &r) {
    auto &st = r.st;
    int acts = 0;
    QObject::connect(&st, &HL2Stream::swrProtectCut, &st, [&] { ++acts; });
    st.setTxDriveLevel(255);
    st.setFoldMinDrivePct(10);
    st.setMaxOutputW(2.0);
    st.setCapArmed(true);
    r.mode(kCwu);
    r.radio.ditsOnly = true;
    r.radio.fwdW = 2.5;
    spin(100);
    const std::string name = caseName;
    for (const bool dits : {false, true}) {
        const std::string in = name + (dits ? ", dits" : ", key");
        caseName = in.c_str();
        const double times = dits ? 2.0 : 1.0;        // half of it is gaps
        const auto at = [&](double w, double downMs) { r.radio.fwdW = w; r.radio.run(downMs * times); };
        if (dits) r.radio.keyByHand(45); else r.radio.key(true);
        spin(900);
        acts = 0;
        for (int i = 0; i < 6; ++i) { at(5.0, 120); at(2.5, 400); }
        spin(100);
        SAME(acts, 0);
        for (int i = 0; i < 4; ++i) { at(5.0, 120); at(2.5, 50); }
        spin(100);
        CHECK(acts > 0);
        r.radio.key(false);
        spin(2700);
    }
}

// A key that closes under voice MOX makes a full carrier, and dots are shorter than MOX's
// own check needs.  The cap acts within the same 700 ms of key-down time, and SWR counts.
static void moxDots(Rig &r) {
    auto &st = r.st;
    int acts = 0;
    QObject::connect(&st, &HL2Stream::swrProtectCut, &st, [&] { ++acts; r.radio.fwdW = 2.5; });
    st.setTxDriveLevel(255);
    st.setFoldMinDrivePct(10);
    st.setMaxOutputW(2.0);                            // 2.6 W is over it
    st.setCapArmed(true);
    r.radio.quiet = true;                             // nobody speaks: only the key is on the air
    r.radio.ditsOnly = true;
    const std::string name = caseName;
    std::string in;
    const auto keyUp = [&] { r.radio.key(false); r.radio.dash = false; };
    for (const int mode : {kUsb, kDigu}) {
        for (const bool ring : {false, true}) {
            for (const int wpm : {12, 30, 45}) {      // at 45 a poll can meet a dit each time
                in = name + (mode == kUsb ? ", USB" : ", DIGU") + (ring ? ", ring, " : ", tip, ")
                    + std::to_string(wpm);
                caseName = in.c_str();
                r.mode(mode);
                r.radio.ring = ring;
                r.radio.fwdW = 5.0;
                acts = 0;
                st.requestMox(true);
                spin(400);
                CHECK(st.moxActive());
                const int before = r.radio.rfSamples;
                const auto downMs = [&] { return (r.radio.rfSamples - before) * r.radio.cycleMs(); };
                r.radio.keyByHand(wpm);
                QElapsedTimer t; t.start();
                while (!acts && downMs() < 1500 && t.elapsed() < 6000) spin(5);
                std::printf("info: %s: %s after %.0f ms of key-down\n", caseName, acts ? "acted" : "nothing", downMs());
                CHECK(acts == 1 && downMs() <= 700);
                CHECK(st.swrProtectReason() == QLatin1String("PWR 5.0 W"));
                r.radio.fwdW = 2.5;                   // just under it goes on
                acts = 0;
                spin(1500);
                SAME(acts, 0);
                CHECK(st.moxActive() && r.radio.rfDuring(300) > 0);
                keyUp();
                st.requestMox(false);
                spin(kUpMs + 200);
            }
        }
    }
    in = name + ", SWR";
    caseName = in.c_str();
    st.setCapArmed(false);
    r.radio.ring = false;
    r.radio.fwdW = Radio::kFwdW;
    r.mode(kUsb);
    r.radio.swr = 10.0;
    st.requestMox(true);
    spin(400);
    CHECK(st.moxActive() && !tripped(r));
    r.radio.keyByHand(25);
    spin(2000);
    CHECK(tripped(r) && !st.moxActive());
    SAME(r.radio.rfDuring(1000), 0);                  // and the key is stopped with it
    keyUp();
    r.radio.swr = 1.2;
    spin(2700);

    // Voice alone, by the foot switch on that line: its peaks go over the cap as ever.
    in = name + ", foot switch";
    caseName = in.c_str();
    st.setCapArmed(true);
    r.radio.quiet = false;
    st.setHwPttEnabled(true);
    r.radio.fwdW = 1.5;
    r.radio.foot = true;
    spin(400);
    CHECK(st.moxActive());
    acts = 0;
    for (int i = 0; i < 30; ++i) {
        r.radio.fwdW = 5.0;
        spin(20);
        r.radio.fwdW = 1.5;
        spin(60);
    }
    SAME(acts, 0);
    CHECK(st.moxActive());
    r.radio.foot = false;
    spin(300);
    st.setHwPttEnabled(false);
}

// Voice MOX at 0% drive with a key closed under it: raised, the slider would give the PA to
// that key, for a full carrier.  The PA waits for the key; then MOX goes on with its power.
static void zeroMoxKey(Rig &r) {
    auto &st = r.st;
    const std::string name = caseName;
    std::string in;
    const auto keyUp = [&] { r.radio.key(false); r.radio.dash = false; };
    r.radio.ditsOnly = true;                          // a paddle without a gap that could be its end
    enum class Key { Tip, Ring, Paddle };
    for (const int mode : {kUsb, kDigu}) {
        for (const Key key : {Key::Tip, Key::Ring, Key::Paddle}) {
            static const char *const by[] = {", tip", ", ring", ", paddle"};
            in = name + (mode == kUsb ? ", USB" : ", DIGU") + by[int(key)];
            caseName = in.c_str();
            r.mode(mode);
            st.setTxDriveLevel(0);
            st.requestMox(true);
            spin(200);
            CHECK(st.moxActive() && !paBit());
            if (key == Key::Tip) r.radio.key(true);
            else if (key == Key::Ring) r.radio.dash = true;
            else r.radio.keyByHand(12);
            spin(300);
            st.setTxDriveLevel(kDrive);
            CHECK(!paBit());                          // at once, and until it is up
            SAME(r.radio.rfDuring(600), 0);
            CHECK(st.moxActive() && !paBit());
            REFUSED(kHeldText);
            st.setTxDriveLevel(0);                    // down and up again is no way round it
            st.setTxDriveLevel(kDrive);
            CHECK(!paBit());
            keyUp();
            spin(kUpMs);
            CHECK(st.moxActive() && paBit());
            CHECK(r.radio.rfDuring(200) > 0);
            REFUSED("");
            st.requestMox(false);
            spin(200);
            CHECK(!st.moxActive() && paBit());
        }
    }
    // Tune has a drive of its own, and the PA with it: the slider takes nothing away.
    in = name + ", Tune";
    caseName = in.c_str();
    r.mode(kUsb);
    st.setTxDriveLevel(0);
    st.setTuneDriveOverride(64);
    st.setTuneEnabled(true);
    st.requestMox(true);
    spin(200);
    r.radio.key(true);
    spin(300);
    CHECK(st.moxActive() && paBit());
    st.setTxDriveLevel(kDrive);
    CHECK(paBit());
    spin(100);
    CHECK(st.moxActive() && paBit());
    r.radio.key(false);
    st.requestMox(false);
    spin(kUpMs);
    st.setTuneDriveOverride(-1);
    CHECK(paBit());
}

// Tune has a drive of its own at 0% too, and would bring the PA to a key that is closed then,
// in receive or under a MOX.  It waits for the key, and that MOX goes on as it was.
static void zeroMoxTune(Rig &r) {
    using lyra::engine::TxController;
    auto &st = r.st;
    TxController tx(&st);
    tx.setLive(true);
    TciRig t(st);
    auto *ws = t.joins();
    const std::string name = caseName;
    std::string in;
    r.radio.ditsOnly = true;                          // a paddle without a gap that could be its end
    st.setTxDriveLevel(0);
    st.setTuneDriveOverride(64);
    // The console's Tune ends a MOX that is up, so there it can only come before that.
    struct Ask { const char *what; std::function<void()> mox, tune; };
    const Ask ways[] = {
        {"console", [&] { st.requestMox(true); }, [&] { tx.press(TxController::Press::Tune); }},
        {"TCI", [&] { t.says(ws, "trx:0,true;"); }, [&] { t.says(ws, "tune:0,true;"); }},
        {"itself", [&] { st.requestMox(true); }, [&] { CHECK(!st.setTuneEnabled(true)); }}};
    for (const int mode : {kUsb, kDigu}) {
        for (const char *key : {"tip", "ring", "paddle"}) {
            for (const Ask &by : ways) {
                const bool early = *by.what == 'c';
                in = name + (mode == kUsb ? ", USB, " : ", DIGU, ") + key + ", " + by.what;
                caseName = in.c_str();
                r.mode(mode);
                if (!early) {
                    by.mox();
                    spin(200);
                    CHECK(st.moxActive() && !paBit());
                }
                if (*key == 't') r.radio.key(true);
                else if (*key == 'r') r.radio.dash = true;
                else r.radio.keyByHand(12);
                spin(300);
                if (early) by.mox();
                by.tune();
                CHECK(!st.tuneEnabled() && !paBit());
                REFUSED(kHeldText);
                SAME(r.radio.rfDuring(600), 0);
                CHECK(st.moxActive() && !st.tuneEnabled() && !paBit());
                REFUSED(kHeldText);                   // for as long as it is so
                r.radio.key(false);
                r.radio.dash = false;
                spin(kUpMs);
                REFUSED("");
                CHECK(st.moxActive() && !paBit());
                CHECK(st.setTuneEnabled(true));       // pressed again
                CHECK(paBit() && r.radio.rfDuring(200) > 0);
                st.requestMox(false);
                spin(200);
                CHECK(!st.moxActive() && !st.tuneEnabled() && !paBit());
            }
        }
    }
    // From receive, where Tune brings its own MOX.  With the key up it goes out as ever.
    st.setHwPttEnabled(false);
    for (const int mode : {kUsb, kDigu}) {
        for (const char *key : {"tip", "ring", "paddle"}) {
            for (const Ask &by : {ways[0], ways[1]}) {
                in = name + (mode == kUsb ? ", USB, " : ", DIGU, ") + key + ", from receive, " + by.what;
                caseName = in.c_str();
                r.mode(mode);
                if (*key == 't') r.radio.key(true);
                else if (*key == 'r') r.radio.dash = true;
                else r.radio.keyByHand(12);
                spin(300);
                by.tune();
                CHECK(!st.tuneEnabled() && !st.moxRequested() && !paBit());
                REFUSED(kHeldText);
                SAME(r.radio.rfDuring(600), 0);
                CHECK(!st.moxActive() && !st.tuneEnabled() && !paBit());
                REFUSED(kHeldText);
                r.radio.key(false);
                r.radio.dash = false;
                spin(kUpMs);
                REFUSED("");
                by.tune();
                spin(200);
                REFUSED("");
                CHECK(st.moxActive() && st.tuneEnabled() && paBit());
                SAME(st.driveInUseRaw(), 64);         // Tune's own
                CHECK(st.txWireDriveByte() > 0 && r.radio.rfDuring(200) > 0);
                st.requestMox(false);
                spin(200);
                CHECK(!st.moxActive() && !st.tuneEnabled() && !paBit());
            }
        }
    }
    // A foot switch that is still down after its MOX was ended is on the same line, and no key.
    st.setHwPttEnabled(true);
    for (const Ask &by : {ways[0], ways[1]}) {
        in = name + ", foot switch, from receive, " + by.what;
        caseName = in.c_str();
        r.mode(kUsb);
        r.radio.foot = true;
        spin(300);
        CHECK(st.moxActive() && !paBit());
        st.requestMox(false);
        spin(300);
        CHECK(!st.moxActive() && !paBit());
        by.tune();
        spin(200);
        REFUSED("");
        CHECK(st.moxActive() && st.tuneEnabled() && paBit());
        st.requestMox(false);
        r.radio.foot = false;
        spin(300);
        CHECK(!st.moxActive() && !st.tuneEnabled());
    }
    // And that of a MOX that is up.
    in = name + ", foot switch";
    caseName = in.c_str();
    r.mode(kUsb);
    r.radio.foot = true;
    spin(300);
    CHECK(st.moxActive() && !paBit());
    CHECK(st.setTuneEnabled(true));
    REFUSED("");
    CHECK(st.tuneEnabled() && paBit());
    r.radio.foot = false;
    st.requestMox(false);
    spin(300);
    CHECK(!st.moxActive() && !st.tuneEnabled());
    st.setHwPttEnabled(false);
    st.setTuneDriveOverride(-1);
    st.setTxDriveLevel(kDrive);
}

// SWR protection switched off in the middle of a transmission takes nothing else along.
static void swrOffMeanwhile(Rig &r, const std::string &how) {
    auto &st = r.st;
    int acts = 0;
    QObject::connect(&st, &HL2Stream::swrProtectCut, &st, [&] { ++acts; });
    const bool cw = how.rfind("cw-", 0) == 0;
    const std::string what = cw ? how.substr(3) : how;
    const auto start = [&] {
        r.mode(cw ? kCwu : kUsb);
        spin(100);
        if (cw) r.radio.keyByHand(25);
        else st.requestMox(true);
        spin(600);
        CHECK(r.radio.rfDuring(300) > 0);
    };
    if (what == "limit") {
        timeoutSecOf(st) = kLimitSec;
        QElapsedTimer t; t.start();
        start();
        st.setSwrProtectEnabled(false);
        expectTimeout(r, t);
        return;
    }
    st.setTxDriveLevel(255);
    st.setFoldMinDrivePct(10);
    st.setMaxOutputW(4.5);                            // the radio makes 3 W at any drive
    st.setCapArmed(true);
    if (what == "tune") {                             // the servo walks up to the cap
        const int band = lyra::paPowerBandIndexForFreq(14030000);
        st.setFullOutputForBand(band, 6.0);
        st.setMaxOutputW(2.0);
        r.radio.fwdW = 1.0;                           // well under it
        st.setTuneEnabled(true);
        start();
        st.setSwrProtectEnabled(false);
        const int was = st.txWireDriveByte();
        spin(2000);
        std::printf("info: Tune's byte %d, then %d\n", was, st.txWireDriveByte());
        CHECK(st.moxActive() && st.txWireDriveByte() > was);
        r.radio.fwdW = 3.0;                           // over it: down again
        const int up = st.txWireDriveByte();
        spin(1500);
        CHECK(st.moxActive() && st.txWireDriveByte() < up);
        return;
    }
    start();
    st.setSwrProtectEnabled(false);
    r.radio.swr = 10.0;                               // that is off
    spin(1500);
    SAME(acts, 0);
    CHECK(r.radio.rfDuring(300) > 0);
    st.setMaxOutputW(1.0);                            // and the cap is not
    spin(4000);
    CHECK(acts > 2);
    CHECK(st.swrProtectReason().startsWith(QLatin1String("PWR")));
    SAME(r.radio.rfDuring(1000), 0);
    if (cw) return;
    // On again in the middle of one: it counts from there.
    r.radio.swr = 1.2;
    st.setMaxOutputW(4.5);
    start();
    acts = 0;
    r.radio.swr = 10.0;
    st.setSwrProtectEnabled(true);
    spin(1500);
    SAME(acts, 1);
    CHECK(!st.moxActive() && st.swrProtectReason().startsWith(QLatin1String("SWR")));
}

// A band's saved drive, Tune's too, waits for the end of what is on the air.  In split,
// as VFO A is what has the band and it only moves under a carrier when VFO B transmits.
static void bandDrive(Rig &r, const std::string &how) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::Off);
    constexpr quint32 k15 = 21030000;
    lyra::ui::Prefs pr;
    lyra::ui::BandMemory bm(&pr, &st);
    st.setTxDriveLevel(60);
    pr.setTuneDrivePct(20);
    st.setRx1FreqHz(k15);
    st.setTxDriveLevel(200);
    pr.setTuneDrivePct(70);
    st.setRx1FreqHz(k20);                             // in receive at once
    SAME(st.txDriveLevel(), 60);
    SAME(pr.tuneDrivePct(), 20);
    splitAt(r, k20, k20 + 5000);

    const bool mox = how == "mox" || how == "tune";
    const auto start = [&] {
        if (how == "tune") st.setTuneEnabled(true);
        if (mox) st.requestMox(true);
        else if (how == "text") sendText(r, 15);
        else if (how == "key") r.radio.key(true);
        else r.radio.keyByHand(15);
        spin(300);
        CHECK(r.radio.rfDuring(300) > 0);
    };
    const auto stop = [&] {
        r.radio.key(false);
        st.abortCw();
        st.requestMox(false);
        spin(mox ? 300 : 2500);
    };
    const auto are = [&](int line, int drive, int tune) {
        ++checks;
        if (st.txDriveLevel() == drive && pr.tuneDrivePct() == tune) return;
        std::printf("FAIL [%s] line %d  drive %d, Tune's %d; want %d, %d\n", caseName, line,
                    st.txDriveLevel(), pr.tuneDrivePct(), drive, tune);
        ++failures;
    };
    int changes = 0;
    QObject::connect(&st, &HL2Stream::txDriveLevelChanged, &st, [&] { ++changes; });
    r.mode(mox ? kUsb : kCwu);
    spin(100);

    start();
    st.setRx1FreqHz(k15);
    SAME(st.rx1FreqHz(), k15);
    are(__LINE__, 60, 20);
    for (int i = 0; i < 20; ++i) { spin(150); if (st.txDriveLevel() != 60) break; }   // the gaps too
    are(__LINE__, 60, 20);
    CHECK(r.radio.rfDuring(1000) > 0);
    stop();
    are(__LINE__, 200, 70);
    SAME(changes, 1);

    // The operator's own setting stays, and only that.
    start();
    st.setRx1FreqHz(k20);
    st.setTxDriveLevel(90);
    stop();
    are(__LINE__, 90, 20);
    start();
    st.setRx1FreqHz(k15);
    pr.setTuneDrivePct(35);
    stop();
    are(__LINE__, 200, 35);
    st.setRx1FreqHz(k20);                             // and is what the band has now
    are(__LINE__, 90, 20);
    st.setRx1FreqHz(k15);
    are(__LINE__, 200, 35);

    // 17 m, never used, gets 0%, but not under the carrier.
    start();
    st.setRx1FreqHz(k17);
    spin(500);
    are(__LINE__, 200, 35);
    CHECK(r.radio.rfDuring(1000) > 0);
    stop();
    are(__LINE__, 0, 35);
    // Only the last one counts, and what comes in receive isn't undone later.
    st.setRx1FreqHz(k15);
    changes = 0;
    start();
    st.setRx1FreqHz(k17);
    st.setRx1FreqHz(k20);
    stop();
    are(__LINE__, 90, 20);
    SAME(changes, 1);
    start();
    st.setRx1FreqHz(k15);
    r.radio.key(false);
    st.abortCw();
    st.requestMox(false);
    spin(mox ? 40 : 350);
    st.setRx1FreqHz(k20);
    spin(2600);
    are(__LINE__, 90, 20);

    // MOX right after it goes out with the drive that shows, and the band's comes after that.
    start();
    st.setRx1FreqHz(k15);
    are(__LINE__, 90, 20);
    r.radio.key(false);
    st.abortCw();
    st.requestMox(false);
    if (mox) {
        QElapsedTimer t; t.start();
        while (st.moxActive() && t.elapsed() < 2000) QCoreApplication::processEvents();
        CHECK(!st.moxActive());
    } else {
        spin(500);                                    // still in the pause of the CW over
        are(__LINE__, 90, 20);
    }
    const int shown = st.txDriveLevel(), shownTune = pr.tuneDrivePct();
    st.requestMox(true);
    are(__LINE__, shown, shownTune);
    spin(200);
    CHECK(st.moxActive());
    are(__LINE__, shown, shownTune);
    st.requestMox(false);
    spin(300);
    are(__LINE__, 200, 35);
}

// In split the band changes in a word gap of a hand-keyed over, where nothing is on the air
// just now.  The over goes on, or a press ends the gap: the drive that shows is what goes
// out, and the band's comes once, in receive.
static void driveInGap(Rig &r) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::Off);
    st.setCwHangDelayMs(0);
    constexpr quint32 k15 = 21030000;
    lyra::ui::Prefs pr;
    lyra::ui::BandMemory bm(&pr, &st);
    st.setTxDriveLevel(60);
    pr.setTuneDrivePct(20);
    st.setRx1FreqHz(k15);
    st.setTxDriveLevel(200);
    pr.setTuneDrivePct(70);
    st.setRx1FreqHz(k20);
    splitAt(r, k20, k20 + 5000);
    int changes = 0;
    QObject::connect(&st, &HL2Stream::txDriveLevelChanged, &st, [&] { ++changes; });
    const auto are = [&](int line, int drive, int tune) {
        ++checks;
        if (st.txDriveLevel() == drive && pr.tuneDrivePct() == tune) return;
        std::printf("FAIL [%s] line %d  drive %d, Tune's %d; want %d, %d\n", caseName, line,
                    st.txDriveLevel(), pr.tuneDrivePct(), drive, tune);
        ++failures;
    };
    const auto word = [&] {                           // and into the gap after it
        r.radio.key(true);
        CHECK(r.radio.rfDuring(300) > 0);
        r.radio.key(false);
        spin(600);
        CHECK(!st.transmitting() && st.sending());
    };
    const std::string name = caseName;
    r.mode(kCwu);
    spin(100);

    word();
    st.setRx1FreqHz(k15);
    are(__LINE__, 60, 20);
    spin(200);
    are(__LINE__, 60, 20);
    word();                                           // the over goes on
    are(__LINE__, 60, 20);
    spin(600);
    are(__LINE__, 60, 20);
    SAME(changes, 0);
    spin(2000);
    are(__LINE__, 200, 70);
    SAME(changes, 1);

    for (const Way way : {Way::Mox, Way::Tune}) {
        const std::string in = name + ", " + nameOf(way);
        caseName = in.c_str();
        st.setRx1FreqHz(k20);                         // in receive at once
        are(__LINE__, 60, 20);
        word();
        st.setRx1FreqHz(k15);
        changes = 0;
        const int byte = st.txWireDriveByte();
        press(r, way);
        are(__LINE__, 60, 20);
        SAME(st.txWireDriveByte(), byte);
        spin(300);
        CHECK(st.moxActive());
        are(__LINE__, 60, 20);
        SAME(st.txWireDriveByte(), byte);
        SAME(changes, 0);
        letGo(r, way);
        spin(300);
        are(__LINE__, 200, 70);
        SAME(changes, 1);
    }
}

// Where VFO A transmits, the band's drive comes with it: into the pause of a CW over too, or
// the next press would send the old band's power into the new one.  Only a carrier that is
// up keeps its drive.
static void driveSimplex(Rig &r) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::Off);
    st.setCwHangDelayMs(0);
    constexpr quint32 k15 = 21030000;
    lyra::ui::Prefs pr;
    lyra::ui::BandMemory bm(&pr, &st);
    st.setTxDriveLevel(200);
    pr.setTuneDrivePct(70);
    st.setRx1FreqHz(k15);
    st.setTxDriveLevel(60);
    pr.setTuneDrivePct(20);
    simplexAt(r, k20);
    const std::string name = caseName;
    std::string in;
    for (const quint32 to : {k15, k17}) {             // 17 m, never used, gets 0%
        const int want = to == k15 ? 60 : 0;
        for (const char *by : {"MOX", "Tune", "KEY jack", "text"}) {
            in = name + (want ? ", low, " : ", never used, ") + by;
            caseName = in.c_str();
            const std::string how = by;
            r.mode(kCwu);
            st.setRx1FreqHz(k20);
            SAME(st.txDriveLevel(), 200);
            spin(100);
            const int high = st.txWireDriveByte();
            r.radio.key(true);
            CHECK(r.radio.rfDuring(300) > 0);
            r.radio.key(false);
            spin(900);                                // the display is back in receive
            CHECK(!st.transmitting() && st.sending());
            st.setRx1FreqHz(to);
            SAME(st.txFreqHz(), to);
            SAME(st.txDriveLevel(), want);
            SAME(pr.tuneDrivePct(), to == k15 ? 20 : 70);   // Tune's has no 0% of its own
            const int byte = st.txWireDriveByte();
            CHECK(byte < high);
            const int before = r.radio.rfSamples;
            if (how == "MOX") press(r, Way::Mox);
            else if (how == "Tune") press(r, Way::Tune);
            else if (how == "text") sendText(r, 25);
            else r.radio.key(true);
            int wrong = 0;
            for (int i = 0; i < 40; ++i) {
                if (st.txDriveLevel() != want || st.txWireDriveByte() != byte) ++wrong;
                spin(10);
            }
            SAME(wrong, 0);
            if (!want) SAME(r.radio.rfSamples - before, 0);
            else if (how == "MOX" || how == "Tune") CHECK(st.moxActive());   // no carrier of its own in CW
            else CHECK(r.radio.rfSamples > before);
            r.radio.key(false);
            letGo(r, Way::Mox);
            spin(2600);
            SAME(st.txDriveLevel(), want);
        }
    }

    // The KEY jack in USB, where nothing refuses the jump under it.
    in = name + ", under a key";
    caseName = in.c_str();
    r.mode(kUsb);
    st.setRx1FreqHz(k20);
    r.radio.key(true);
    CHECK(r.radio.rfDuring(300) > 0);
    st.setRx1FreqHz(k15);
    SAME(st.txFreqHz(), k15);
    CHECK(r.radio.rfDuring(300) > 0);
    SAME(st.txDriveLevel(), 200);
    r.radio.key(false);
    spin(kUpMs);                                      // and not the 2 s of an over
    SAME(st.txDriveLevel(), 60);
    CHECK(st.sending());
    spin(2600);

    // MOX that is asked for but not up yet comes up with the new one.
    in = name + ", before MOX is up";
    caseName = in.c_str();
    st.setRx1FreqHz(k20);
    SAME(st.txDriveLevel(), 200);
    st.requestMox(true);
    CHECK(!lyra::wire::XmitBit);
    st.setRx1FreqHz(k15);
    SAME(st.txDriveLevel(), 60);
    spin(200);
    CHECK(st.moxActive());
    SAME(st.txDriveLevel(), 60);
    st.requestMox(false);
    spin(300);
}

// Split, the shift or VFO B changes while a band's drive waits, and with it the band that
// transmits.  The drive that shows was for the band before that: the next carrier has the
// new one.
static void driveSplitMoves(Rig &r) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::Off);
    st.setCwHangDelayMs(0);
    constexpr quint32 k15 = 21030000;
    lyra::ui::Prefs pr;
    lyra::ui::BandMemory bm(&pr, &st);
    st.setTxDriveLevel(200);
    st.setRx1FreqHz(k15);
    st.setTxDriveLevel(60);
    const std::string name = caseName;
    std::string in;
    const auto begin = [&](const char *what, int mode, quint32 b) {
        in = name + ", " + what;
        caseName = in.c_str();
        r.mode(mode);
        splitAt(r, k20, b);
        SAME(st.txDriveLevel(), 200);
        spin(100);
    };
    const auto pause = [&] {                          // of a hand-keyed over
        r.radio.key(true);
        CHECK(r.radio.rfDuring(300) > 0);
        r.radio.key(false);
        spin(900);
        CHECK(!st.transmitting() && st.sending());
    };
    // Now, at the press and through MOX; then in receive.
    const auto are = [&](int now, int then) {
        SAME(st.txDriveLevel(), now);
        press(r, Way::Mox);
        SAME(st.txDriveLevel(), now);
        spin(200);
        CHECK(st.moxActive());
        SAME(st.txDriveLevel(), now);
        letGo(r, Way::Mox);
        spin(300);
        SAME(st.txDriveLevel(), then);
    };
    struct Move { const char *what; std::function<void()> now; };
    for (const Move &m : {Move{"split off", [&] { st.setSplitEnabled(false); }},
                          Move{"repeater shift", [&] { st.setRptActive(true); }},
                          Move{"VFO B follows", [&] { st.setVfoBHz(k15 + 5000); }}}) {
        begin(m.what, kCwu, k20 + 5000);
        pause();
        st.setRx1FreqHz(k15);
        SAME(st.txDriveLevel(), 200);                 // so far only receive has moved
        m.now();
        are(60, 60);
    }
    // As the console swaps: VFO B first.  15 m transmits then, and 20 m shows.
    begin("swapped", kCwu, k20 + 5000);
    pause();
    st.setRx1FreqHz(k15);
    SAME(st.txDriveLevel(), 200);
    st.setVfoBHz(k15);
    st.setRx1FreqHz(k20);
    are(60, 200);
    // With nothing waiting: 20 m transmits after it, with its drive.
    begin("swap alone", kCwu, k15);
    pause();
    st.setVfoBHz(k20);
    st.setRx1FreqHz(k15);
    are(200, 60);

    begin("split off under a key", kCwu, k20 + 5000);
    r.radio.key(true);
    CHECK(r.radio.rfDuring(300) > 0);
    st.setRx1FreqHz(k15);
    st.setSplitEnabled(false);
    CHECK(!st.splitEnabled() && r.radio.rfDuring(300) > 0);
    SAME(st.txDriveLevel(), 200);
    r.radio.key(false);
    spin(kUpMs);
    CHECK(st.sending());
    SAME(st.txDriveLevel(), 60);
    spin(2600);

    // And under MOX, pressed again at any moment on its way down.
    for (const int at : {2, 8, 14, 18, 22, 26, 30, 40}) {
        const std::string what = "split off under MOX, again after " + std::to_string(at);
        begin(what.c_str(), kUsb, k20 + 5000);
        st.requestMox(true);
        spin(200);
        CHECK(st.moxActive());
        st.setRx1FreqHz(k15);
        st.setSplitEnabled(false);
        SAME(st.txDriveLevel(), 200);
        st.requestMox(false);
        bool again = false, down = false, wrong = false;
        QElapsedTimer t; t.start();
        while (t.elapsed() < 200) {
            QCoreApplication::processEvents();
            if (!lyra::wire::XmitBit) down = true;
            else if (down && st.txDriveLevel() != 60) wrong = true;
            if (!again && t.elapsed() >= at) { again = true; st.requestMox(true); }
        }
        CHECK(!wrong && st.moxActive());
        SAME(st.txDriveLevel(), down ? 60 : 200);     // or it was one carrier all along
        st.requestMox(false);
        spin(300);
        SAME(st.txDriveLevel(), 60);
    }
}

// What the operator sets while a band's drive waits counts instead of it, also when it is
// the value that shows already: only the setting says that it is wanted.  From TCI that value
// says nothing, as programs repeat what they see.  A different one counts there too.
static void driveSetAgain(Rig &r) {
    auto &st = r.st;
    st.setOcAccessory(OcAccessory::Off);
    constexpr quint32 k15 = 21030000;
    lyra::ui::Prefs pr;
    lyra::ui::BandMemory bm(&pr, &st);
    TciRig t(st, &pr);
    auto *ws = t.joins();
    r.mode(kUsb);
    st.setTxDriveLevel(51);                           // 20%
    pr.setTuneDrivePct(20);
    splitAt(r, k20, k20 + 5000);
    const std::string name = caseName;
    struct Set { const char *what; std::function<void()> now; int drive, tune; };
    for (const Set &s : {Set{"nothing", [] {}, 200, 70},
                         Set{"TCI repeats", [&] { t.says(ws, "drive:0,20;"); }, 200, 70},
                         Set{"TCI repeats Tune's", [&] { t.says(ws, "tune_drive:0,20;"); }, 200, 70},
                         Set{"TCI drive", [&] { t.says(ws, "drive:0,40;"); }, 102, 70},
                         Set{"TCI Tune drive", [&] { t.says(ws, "tune_drive:0,30;"); }, 200, 30},
                         Set{"the slider", [&] { st.setTxDriveLevel(51); }, 51, 70},
                         Set{"Tune's slider", [&] { pr.setTuneDrivePct(20); }, 200, 20}}) {
        const std::string in = name + ", " + s.what;
        caseName = in.c_str();
        st.setRx1FreqHz(k15);
        st.setTxDriveLevel(200);
        pr.setTuneDrivePct(70);
        st.setRx1FreqHz(k20);
        SAME(st.txDriveLevel(), 51);
        SAME(pr.tuneDrivePct(), 20);
        st.requestMox(true);
        spin(200);
        CHECK(st.moxActive());
        st.setRx1FreqHz(k15);
        s.now();
        SAME(st.txDriveLevel(), s.drive == 200 ? 51 : s.drive);   // what is set shows at once
        SAME(pr.tuneDrivePct(), s.tune == 70 ? 20 : s.tune);
        st.requestMox(false);
        spin(300);
        SAME(st.txDriveLevel(), s.drive);
        SAME(pr.tuneDrivePct(), s.tune);
        st.setRx1FreqHz(k20);
        SAME(st.txDriveLevel(), 51);
        SAME(pr.tuneDrivePct(), 20);
        st.setRx1FreqHz(k15);                         // and it is what the band has now
        SAME(st.txDriveLevel(), s.drive);
        SAME(pr.tuneDrivePct(), s.tune);
        st.setRx1FreqHz(k20);
    }

    // A band never used gets 0%, whatever a program repeats: also a level that is no whole
    // percent, and one that the limit holds below what it asks for.  Nothing is saved there.
    const auto saved = [](const char *key) {
        return QSettings().contains(lyra::rig::scope::rigKey(QStringLiteral("band_mem/") + QLatin1String(key)));
    };
    CHECK(saved("20m/txDrive") && saved("20m/tuneDrive"));
    struct Repeat { const char *what; int raw, max; const char *says; };
    for (const Repeat &p : {Repeat{"20%", 51, 100, "drive:0,20;"},
                            Repeat{"19.6%", 50, 100, "drive:0,20;"},
                            Repeat{"at the limit", 128, 50, "drive:0,100;"}}) {
        const std::string in = name + ", never used, " + p.what;
        caseName = in.c_str();
        splitAt(r, k20, k20 + 5000);
        st.setMaxDrivePct(p.max);
        st.setTxDriveLevel(p.raw);
        SAME(st.txDriveLevel(), p.raw);
        st.requestMox(true);
        spin(200);
        CHECK(st.moxActive());
        st.setRx1FreqHz(k17);
        t.says(ws, p.says);
        t.says(ws, "tune_drive:0,20;");
        SAME(st.txDriveLevel(), p.raw);
        CHECK(!saved("17m/txDrive") && !saved("17m/tuneDrive"));
        st.requestMox(false);
        spin(300);
        SAME(st.txDriveLevel(), 0);
        st.setSplitEnabled(false);
        st.requestMox(true);                          // on 17 m now
        spin(200);
        CHECK(st.moxActive());
        SAME(st.txDriveLevel(), 0);
        SAME(st.txWireDriveByte(), 0);
        st.requestMox(false);
        spin(300);
        CHECK(!saved("17m/txDrive") && !saved("17m/tuneDrive"));
        st.setRx1FreqHz(k20);
        st.setMaxDrivePct(100);
    }
}

// What shows during a fold is the fold's.  A TCI program that sets just that wants to stay
// there, and the end of the fold must not bring back the higher drive from before it.
static void driveSetFolded(Rig &r) {
    auto &st = r.st;
    int acts = 0;
    QObject::connect(&st, &HL2Stream::swrProtectCut, &st, [&] {
        ++acts;
        r.radio.swr = 1.2;                            // one step is enough
        r.radio.fwdW = 2.5;
    });
    st.setFoldMinDrivePct(10);
    st.setSwrProtectAction(1);
    st.setMaxOutputW(2.0);                            // 2.6 W is over it
    TciRig t(st);
    auto *ws = t.joins();
    r.mode(kUsb);
    const std::string name = caseName;
    for (const bool watts : {false, true}) {
        for (const bool set : {false, true}) {
            const std::string in = name + (watts ? ", watts" : ", SWR") + (set ? ", set" : ", not set");
            caseName = in.c_str();
            st.setCapArmed(watts);
            st.setTxDriveLevel(200);
            acts = 0;
            r.radio.swr = watts ? 1.2 : 10.0;
            r.radio.fwdW = watts ? 5.0 : Radio::kFwdW;
            st.requestMox(true);
            spin(1500);
            SAME(acts, 1);
            CHECK(st.moxActive() && st.txDriveLevel() < 200);
            const int pct = qRound(st.txDriveLevel() * 100.0 / 255.0);
            if (set) t.says(ws, ("drive:0," + std::to_string(pct) + ";").c_str());
            spin(100);
            st.requestMox(false);
            spin(300);
            st.requestMox(true);
            spin(200);
            CHECK(st.moxActive());
            SAME(st.txDriveLevel(), set ? qRound(pct * 255.0 / 100.0) : 200);
            st.requestMox(false);
            spin(300);
            SAME(acts, 1);
        }
    }
    st.setCapArmed(false);
}

// Tune, 2-Tone or noise let go before the wire has MOX: the next MOX is a plain one.
static void quickRelease(Rig &r) {
    auto &st = r.st;
    r.mode(kUsb);
    const auto armed = [&] { return st.tuneEnabled() || st.twoToneEnabled() || st.noiseEnabled(); };
    const auto plain = [&](int line) {
        ++checks;
        spin(100);
        st.requestMox(true);
        spin(200);
        if (!st.moxActive() || armed()) {
            std::printf("FAIL [%s] line %d  MOX %d, Tune %d, 2-Tone %d, noise %d\n", caseName, line,
                        st.moxActive(), st.tuneEnabled(), st.twoToneEnabled(), st.noiseEnabled());
            ++failures;
        }
        st.requestMox(false);
        spin(200);
    };
    TciRig t(st);
    auto *ws = t.joins();
    t.says(ws, "tune:0,true;");
    CHECK(st.tuneEnabled());
    t.says(ws, "tune:0,false;");
    CHECK(!st.tuneEnabled());
    plain(__LINE__);
    CHECK(!st.moxActive());

    struct Way { const char *name; std::function<void(HL2Stream &, bool)> arm; bool (HL2Stream::*is)() const; };
    for (const Way &w : {Way{"quick-release, Tune", &HL2Stream::setTuneEnabled, &HL2Stream::tuneEnabled},
                         Way{"quick-release, 2-Tone", &HL2Stream::setTwoToneEnabled, &HL2Stream::twoToneEnabled},
                         Way{"quick-release, noise", &HL2Stream::setNoiseEnabled, &HL2Stream::noiseEnabled}}) {
        caseName = w.name;
        w.arm(st, true);
        st.requestMox(true);
        spin(3);
        st.requestMox(false);
        CHECK(!armed());
        spin(60);
        CHECK(!st.moxActive() && !lyra::wire::XmitBit);
        plain(__LINE__);
        // MOX again before that delay is over is a plain one too.
        w.arm(st, true);
        st.requestMox(true);
        spin(3);
        st.requestMox(false);
        plain(__LINE__);
        // A lock does the same as letting go.
        w.arm(st, true);
        st.requestMox(true);
        spin(3);
        st.setTxEnabled(false);
        CHECK(!armed());
        st.setTxEnabled(true);
        plain(__LINE__);
        // Armed and keyed as always: it stays for the whole of it, and goes with it.
        w.arm(st, true);
        spin(50);
        CHECK((st.*w.is)());
        st.requestMox(false);                         // nothing was keyed
        CHECK((st.*w.is)());
        st.requestMox(true);
        spin(200);
        CHECK(st.moxActive() && (st.*w.is)());
        st.requestMox(false);
        spin(200);
        CHECK(!st.moxActive() && !armed());
    }
}

// Text sent right after a tune: the first sample that keys is on the new frequency, wherever
// the round robin of the commands is.  The real EP2 writer, a datagram at a time; the radio
// takes each USB frame of it in order, the command and then its 63 samples.
static void tuneText(Rig &r) {
    using namespace lyra::wire;
    auto &st = r.st;
    static double lr[1440], iq[1440];
    static char out[1440];
    static eer peer{};
    prn->outLRbufp = lr;
    prn->outIQbufp = iq;
    prn->OutBufp = out;
    pcm->xmtr[0].peer = &peer;
    for (HANDLE &h : prn->hsendEventHandles) h = ::CreateSemaphore(nullptr, 0, 1, nullptr);
    for (HANDLE &h : prn->hobbuffsRun) if (!h) h = ::CreateSemaphore(nullptr, 0, 1, nullptr);

    int hz = 0, drive = 0, keyHz = 0, late = 0, lateDrive = 0;
    bool pa = false, keyed = false;
    wireOut = [&](const std::uint8_t *p) {
        io_keep_running = 0;                          // the writer's thread ends with this one
        for (int half = 0; half < 2; ++half, p += 512) {
            const int address = (p[3] >> 1) & 0x3f;
            if (address == 0x01) hz = p[4] << 24 | p[5] << 16 | p[6] << 8 | p[7];
            if (address == 0x09) { drive = p[4]; pa = (p[5] & 0x08) != 0; }
            for (int i = 0; i < 63; ++i) {
                if (!(p[8 + 8 * i + 5] & 1)) continue;
                if (!std::exchange(keyed, true)) { keyHz = hz; CHECK(pa); }
                late += hz != sentHz();
                lateDrive += drive != prn->tx[0].drive_level;
            }
        }
    };
    const auto datagrams = [](int n) {
        while (n--) {
            for (HANDLE h : prn->hsendEventHandles) ::ReleaseSemaphore(h, 1, nullptr);
            io_keep_running = 1;
            sendProtocol1Samples(nullptr);
        }
    };

    r.radio.tick.stop();                              // no RF seen: it would refuse the next band change
    r.mode(kCwu);
    st.setOcAccessory(OcAccessory::Off);              // another band with no filter to wait for
    st.setCwKeyerSpeedWpm(5);
    st.setXitOffsetHz(900);
    st.setVfoBHz(14052000);
    const std::string name = caseName;
    struct Way { const char *what; std::function<void()> act; bool tunes = true, drives = false; };
    int worst = 0, worstDrive = 0;
    for (const Way &w : {Way{"VFO A", [&] { st.setRx1FreqHz(14052000); }},
                         Way{"another band", [&] { st.setRx1FreqHz(k40); }},
                         Way{"split on", [&] { st.setSplitEnabled(true); }},
                         Way{"XIT on", [&] { st.setXitEnabled(true); }},
                         Way{"CW pitch", [&] { st.setCwPitchHz(500); }},
                         Way{"CWL", [&] { r.mode(3); }},
                         Way{"drive", [&] { st.setTxDriveLevel(20); }, false, true},
                         Way{"VFO A and drive", [&] { st.setRx1FreqHz(k40); st.setTxDriveLevel(20); }, true, true}}) {
        const std::string in = name + ", " + w.what;
        caseName = in.c_str();
        for (int step = 0; step < 19; ++step) {       // an odd round: both halves at every place
            r.mode(kCwu);
            st.setXitEnabled(false);
            st.setCwPitchHz(700);
            st.setTxDriveLevel(kDrive);
            simplexAt(r, k20);
            spin(5);
            restart_control_frames();
            keyed = false;
            datagrams(40 + step);
            const int hzWas = sentHz(), driveWas = prn->tx[0].drive_level;
            CHECK(!keyed && hz == hzWas && drive == driveWas && pa);
            keyHz = late = lateDrive = 0;

            w.act();
            CHECK(st.sendCw("T"));
            QElapsedTimer t; t.start();
            while (!prn->tx[0].cwx && t.elapsed() < 2000) std::this_thread::yield();
            CHECK((sentHz() != hzWas) == w.tunes);
            CHECK((prn->tx[0].drive_level != driveWas) == w.drives);
            datagrams(12);
            CHECK(keyed && prn->tx[0].cwx);           // all of them within that one element
            SAME(keyHz, sentHz());
            SAME(late, 0);
            CHECK(lateDrive <= (w.tunes ? 63 : 0));   // behind the frequency in one datagram
            worst = std::max(worst, late);
            worstDrive = std::max(worstDrive, lateDrive);
            st.abortCw();
            while (st.cwKeyerBusy()) spin(1);
        }
    }
    caseName = "tune-text";
    std::printf("info: behind the key, the frequency up to %.1f ms, the drive up to %.1f ms\n",
                worst / 48.0, worstDrive / 48.0);
    SAME(r.timeouts, 0);
}

int main(int argc, char **argv) {
#ifdef __APPLE__
    setpriority(PRIO_DARWIN_PROCESS, 0, 0);   // a background job's policy makes timers up to 100 ms late
#endif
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
    const bool saved = c == "filter-saved";
    if (saved) {
        QSettings().setValue("rx/freqHz", k40);
        QSettings().setValue("tx/vfoBHz", k20);
        QSettings().setValue("tx/splitEnabled", true);
    }
    lyra::wire::prn = new lyra::wire::RadioNet();
    lyra::wire::prbpfilter = new lyra::wire::RbpFilter();
    lyra::wire::prbpfilter2 = new lyra::wire::RbpFilter2();
    HL2Stream st;
    Radio radio;
    Rig r{st, radio};
    QObject::connect(&st, &HL2Stream::txTimeoutFired, &st, [&r] { ++r.timeouts; });
    if (!saved) st.setRx1FreqHz(14030000);
    if (!saved) st.setTxFreqHz(14030000);
    st.setTxEnabled(true);
    if (c != "startup-inhibit") st.setTxInhibit(false);
    st.setPaEnabled(true);
    if (c != "zero-connect") st.setTxDriveLevel(kDrive);   // CW needs some
    st.setSwrProtectEnabled(true);
    st.setSwrProtectAction(0);                // Cut
    runningOf(st) = true;
    pollOf(st).start();

    caseName = argv[1];
    judgeLater = c.rfind("gap-", 0) == 0 && bare_timer::virtualMac();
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
    else if (c == "p2-text-after-mox") p2TextAfterMox(r);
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
    else if (c == "filter-rows") filterRows(r);
    else if (c == "filter-offsets") filterOffsets(r);
    else if (c == "filter-text") filterText(r);
    else if (c == "filter-keyjack") filterKeyJack(r);
    else if (c == "filter-ends") filterEnds(r);
    else if (c == "filter-mox") filterMox(r);
    else if (c == "filter-foot") filterFoot(r);
    else if (c == "filter-changes-mox") filterChanges(r, On::Mox);
    else if (c == "filter-changes-tune") filterChanges(r, On::Tune);
    else if (c == "filter-changes-key") filterChanges(r, On::Key);
    else if (c == "filter-changes-text") filterChanges(r, On::Text);
    else if (c == "filter-settle") filterSettle(r, true);
    else if (c == "filter-settle-band") filterSettle(r, false);
    else if (c == "filter-cancel") filterCancel(r);
    else if (c == "filter-mox-gap") filterMoxGap(r, false);
    else if (c == "filter-mox-gap-split") filterMoxGap(r, true);
    else if (c == "filter-mox-time") filterMoxTime(r);
    else if (c == "filter-back") filterBack(r);
    else if (c == "filter-recall") filterRecall(r);
    else if (c == "stuck-filter") filterStuck(r);
    else if (c == "filter-told") filterTold(r);
    else if (c == "filter-leave-cw") filterLeaveCw(r);
    else if (c == "filter-later") filterLater(r);
    else if (c == "filter-one-frequency") filterOneFrequency(r);
    else if (c == "filter-saved") filterSaved(r);
    else if (c == "filter-p2") filterP2(r);
    else if (c == "gap-messages") gapMessages(r);
    else if (c == "gap-ten") gapTen(r);
    else if (c == "gap-speeds") gapSpeeds(r);
    else if (c == "gap-queue") gapQueue(r);
    else if (c == "gap-stop") gapStop(r);
    else if (c == "gap-hold") gapHold(r);
    else if (c == "gap-typed") gapTyped(r);
    else if (c == "gap-tci") gapTci(r);
    else if (c == "send-result") sendResult(r);
    else if (c == "host-keyed") hostKeyed(r);
    else if (c == "zero-text") zeroText(r);
    else if (c == "zero-key") zeroKey(r);
    else if (c == "zero-tune") zeroTune(r);
    else if (c == "zero-fold") zeroFold(r);
    else if (c == "zero-filter") zeroFilter(r);
    else if (c == "zero-connect") zeroConnect(r);
    else if (c == "zero-p2") zeroP2(r);
    else if (c.rfind("lna-", 0) == 0) autoLna(r, c.substr(4));
    else if (c == "xvtr-outside") xvtrOutside(r);
    else if (c == "xvtr-two") xvtrTwo(r);
    else if (c == "xvtr-shift") xvtrShift(r);
    else if (c == "xvtr-edges") xvtrEdges(r);
    else if (c == "xvtr-normal") xvtrNormal(r);
    else if (c == "xvtr-mcp") xvtrMcp(r);
    else if (c == "xvtr-changes-mox") xvtrChanges(r, On::Mox);
    else if (c == "xvtr-changes-tune") xvtrChanges(r, On::Tune);
    else if (c == "xvtr-changes-key") xvtrChanges(r, On::Key);
    else if (c == "xvtr-changes-text") xvtrChanges(r, On::Text);
    else if (c == "xvtr-moves") xvtrMoves(r);
    else if (c == "xvtr-ways") xvtrWays(r);
    else if (c == "xvtr-reconnect") xvtrReconnect(r);
    else if (c == "xvtr-repeater") xvtrRepeater(r);
    else if (c == "stuck-xvtr") xvtrStuck(r);
    else if (c == "tci-gone") tciGone(r);
    else if (c == "tci-tune") tciTune(r);
    else if (c == "tci-frequency") tciFrequency(r);
    else if (c == "tune-stop") tuneStop(r);
    else if (c == "zero-any-mode") zeroAnyMode(r);
    else if (c == "cap-any-mode") capAnyMode(r);
    else if (c == "key-line-watch" || c == "stuck-key-line-watch") keyLineWatch(r, false);
    else if (c == "dash-line-watch") keyLineWatch(r, true);
    else if (c == "foot-no-watch") footNoWatch(r);
    else if (c == "cw-watts-cap") cwWattsCap(r);
    else if (c == "watts-edges-12") wattsEdges(r, 12);
    else if (c == "watts-edges-20") wattsEdges(r, 20);
    else if (c == "watts-edges-30") wattsEdges(r, 30);
    else if (c == "watts-edges-45") wattsEdges(r, 45);
    else if (c == "watts-back") wattsBack(r);
    else if (c == "mox-dots") moxDots(r);
    else if (c == "zero-mox-key") zeroMoxKey(r);
    else if (c == "zero-mox-tune") zeroMoxTune(r);
    else if (c.rfind("band-drive-", 0) == 0) bandDrive(r, c.substr(11));
    else if (c == "drive-in-gap") driveInGap(r);
    else if (c == "drive-simplex") driveSimplex(r);
    else if (c == "drive-split-moves") driveSplitMoves(r);
    else if (c == "drive-set-again") driveSetAgain(r);
    else if (c == "drive-set-folded") driveSetFolded(r);
    else if (c == "quick-release") quickRelease(r);
    else if (c == "tune-text") tuneText(r);
    else if (c.rfind("swr-off-", 0) == 0) swrOffMeanwhile(r, c.substr(8));
    else if (c.rfind("cw-watts-", 0) == 0) cwWatts(r, c.substr(9));
    else if (c == "rekey-swr") rekey(r, Cut::Swr);
    else if (c == "rekey-floor") rekey(r, Cut::Floor);
    else if (c == "rekey-watts") rekey(r, Cut::Watts);
    else return 2;

    std::printf("cw_protection %s: %d checks, %d failed", argv[1], checks, failures);
    if (lateEdges) std::printf(", %d late", lateEdges);
    std::printf("\n");
    st.abortCw();
    int result = failures ? 1 : 0;
    if (lateEdges) {
        const bool skip = !failures && bare_timer::notMeasurable();
        std::printf(skip ? "not measurable here: the %d marked LATE above\n"
                         : "FAIL: the %d marked LATE above\n", lateEdges);
        result = skip ? bare_timer::kSkipped : 1;
    }
    std::fflush(stdout);
    tmp.remove();
    std::_Exit(result);                     // the engine's own quit order is EngineHost's
}

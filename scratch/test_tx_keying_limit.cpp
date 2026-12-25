// No path through the TR sequencer leaves the wire keyed outside the transmit
// time limit, and a TCI key-down that comes while an over is ending starts the
// next one.  The sequencer, the limit and the TCI TRX command are Lyra's own
// code, cut out of src/hl2_stream.cpp and src/tci_server.cpp by CMake; what they
// switch is stood in for here.
//   ctest --test-dir build -R '^tx_keying_limit$'
#include "engine/TxRules.h"

#include <QCoreApplication>
#include <QElapsedTimer>
#include <QDateTime>
#include <QObject>
#include <QPointer>
#include <QString>
#include <QStringList>
#include <QTimer>

#include <atomic>
#include <cstdio>
#include <functional>
#include <mutex>
#include <optional>

namespace lyra::wire { int XmitBit = 0; }

namespace lyra::ipc {

class HL2Stream : public QObject {
    Q_OBJECT
public:
    enum class PttSource : std::uint8_t { Manual, HwPtt, Tci, Serial, Vox, Keyer };

    HL2Stream() {
        txSafetyTimer_ = new QTimer(this);
        txSafetyTimer_->setSingleShot(true);
        connect(txSafetyTimer_, &QTimer::timeout, this, &HL2Stream::onTxSafetyTimeout);
        connect(this, &HL2Stream::moxActiveChanged, this, [this](bool on) {
            edges += on ? '+' : '-';
            if (on) armTxSafetyTimer(); else cancelTxSafetyTimer();
        });
        connect(this, &HL2Stream::logLine, this, [this](const QString &s) { reached(s); });
        txControl_.start = [this] { txa = true; ++starts; };
        txControl_.stop = [this] { txa = false; reached(QStringLiteral("tx stop")); };
    }
    void key(bool on) { requestMox(on, PttSource::Manual, lyra::engine::txrules::Source::Console); }
    void requestMox(bool on, PttSource = PttSource::Manual) { key(on); }
    void requestMox(bool on, PttSource source, lyra::engine::txrules::Source gate);
    void requestMoxFromTci(bool on) { requestMox(on, PttSource::Tci, lyra::engine::txrules::Source::Tci); }
    bool keyDownAllowed(lyra::engine::txrules::Source, bool = false, bool = false) { return allowed; }
    std::atomic<bool> tuneEnabled_{false};
    bool moxActive() const { return moxActive_; }
    bool afterKeyup(std::function<void()> next);
    bool subEnabled() const { return false; }
    PttSource pttSource() const { return pttSource_; }

    // Runs `then` once, when the sequencer next reports `text`.
    void when(const QString &text, std::function<void()> then) { text_ = text; then_ = std::move(then); }
    bool limited() const { return txSafetyTimer_->isActive(); }
    int attenuator() const { return txStepAttnDb_; }
    void setTxStepAttnDb(int db) { txStepAttnDb_ = db; }

    bool txa = false, inject = false, allowed = true;
    int starts = 0;
    std::string edges;
    int txTimeoutSec_ = 600;
    bool moxActive_ = false;

signals:
    void moxActiveChanged(bool on);
    void moxIntentPulse();
    void carrierDown();
    void txTimeoutFired();
    void logLine(const QString &s);

private:
    void reached(const QString &s) {
        if (!then_ || !s.contains(text_)) return;
        auto then = std::move(then_);
        then_ = nullptr;
        then();
    }
    void safetyLog(const QString &s) { reached(s); }
    void refreshPsWire() { reached(lyra::wire::XmitBit ? QStringLiteral("wire on") : QStringLiteral("wire off")); }
    void applyRx2GroundBit(bool) {}
    void updateOcPattern(bool) {}
    void syncPaHold_() {}
    void syncDriveByte_() {}
    void disarmTestSignals_() {}
    void setInjectTxIq(bool on) { inject = on; }

    void fsmAdvance();
    void restoreTxStepAttn();
    void fsmKeydownPostMox();
    void fsmKeydownSettled();
    void fsmKeyupPostSpace();
    void fsmKeyupTxOff();
    void fsmKeyupSettled();
    void armTxSafetyTimer();
    void cancelTxSafetyTimer();
    void onTxSafetyTimeout();
    void armSwrProtect() {}

    static constexpr int kAttOnTxDisabledDb = 0;
    struct { std::function<void()> start, stop; } txControl_;
    std::mutex txControlMtx_;
    std::atomic<bool> mox_{false}, keyIntent_{false};
    std::atomic<int> txStepAttnDb_{0};
    std::atomic<PttSource> pttSource_{PttSource::Manual};
    bool requestedMox_ = false, fsmRunning_ = false, attOnTxEnabled_ = true, txTimeoutBypass_ = false;
    std::optional<int> savedTxStepAttn_;
    std::function<void()> afterKeyup_;
    int attOnTxDb_ = 31;
    int moxDelayMs_ = 1, rfDelayMs_ = 1, spaceMoxDelayMs_ = 1, txStopDelayMs_ = 1, pttOutDelayMs_ = 1;
    QTimer *txSafetyTimer_ = nullptr, *swrEvalTimer_ = nullptr;
    QString text_;
    std::function<void()> then_;
};

#include "tx_keying_from_hl2_stream.inc"

}  // namespace lyra::ipc

namespace lyra::net { class WebSocket : public QObject {}; }
namespace lyra::ui { struct Prefs { QString micSource() const { return QStringLiteral("mic1"); } }; }
namespace lyra::audio {
static bool g_tciHeld = false;   // TX hears the TCI app and not the operator's mic
void holdTxForTci(bool on, const QString &) { g_tciHeld = on; }
bool txHeldForTci() { return g_tciHeld; }
}

class TciServer : public QObject {
    Q_OBJECT
public:
    explicit TciServer(lyra::ipc::HL2Stream *s) : stream_(s) {
        connect(s, &lyra::ipc::HL2Stream::moxActiveChanged, this, &TciServer::onMoxActiveChanged);
        // Whatever is keyed with TX off the app's audio has the mic on the air.
        connect(s, &lyra::ipc::HL2Stream::moxActiveChanged, this, [this](bool on) {
            if (on && !lyra::audio::g_tciHeld) micOnAir = true;
        });
    }
    void trx(const char *on) { dispatch(&app, QStringLiteral("TRX"), {QStringLiteral("0"), QLatin1String(on), QStringLiteral("tci")}); }
    void leaves() { clients_.removeAll(&app); }

    lyra::net::WebSocket app;
    QList<lyra::net::WebSocket *> clients_{&app};
    QPointer<lyra::net::WebSocket> txAudioOwner_, voiceSessionWs_;
    QString told;      // what every client heard
    bool micOnAir = false;

signals:
    void statusMessage(const QString &s);

private:
    void dispatch(lyra::net::WebSocket *ws, const QString &cmd, const QStringList &args);
    void onMoxActiveChanged(bool on);
    void releaseTciAudioHold();
    void broadcastNow(const QString &s) { told += s + QLatin1Char(' '); }
    void sendTo(lyra::net::WebSocket *, const QString &) {}
    static int parseChannel(const QString &s, bool *ok) { return s.toInt(ok); }
    static bool parseBool(const QString &s) { return s == QLatin1String("true"); }

    lyra::ipc::HL2Stream *stream_;
    lyra::ui::Prefs settings_, *prefs_ = &settings_;
    int chronoOutstanding_ = 0;
    qint64 chronoLastInboundMs_ = 0;
    QTimer timer_, *chronoTimer_ = &timer_;
};

void TciServer::dispatch(lyra::net::WebSocket *ws, const QString &cmd, const QStringList &args) {
#include "trx_from_tci_server.inc"
}
#include "edges_from_tci_server.inc"

static int g_failures = 0;
static void check(const char *name, bool ok) {
    std::printf("  %-66s %s\n", name, ok ? "ok" : "FAIL");
    if (!ok) ++g_failures;
}

static void run(int ms = 60) {
    QElapsedTimer t;
    t.start();
    while (t.elapsed() < ms) QCoreApplication::processEvents(QEventLoop::AllEvents, 5);
}

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    using lyra::ipc::HL2Stream;
    using lyra::wire::XmitBit;
    {
        HL2Stream s;
        s.key(true);
        run();
        check("a key-down transmits inside the time limit", XmitBit && s.txa && s.inject && s.limited());
        s.key(false);
        run();
        check("a key-up unkeys", !XmitBit && !s.txa && !s.limited() && s.edges == "+-");
    }
    {
        HL2Stream s;
        s.when("wire on", [&] { s.key(false); });
        s.key(true);
        run();
        check("a key-down cancelled with the wire on unkeys", !XmitBit && !s.txa && !s.moxActive_);
    }
    {
        HL2Stream s;
        s.when("wire on", [&] {
            s.key(false);
            s.when("cancelled mid-rf_delay", [&] { s.key(true); });
        });
        s.key(true);
        run();
        check("one that follows a cancelled one transmits", XmitBit && s.txa && s.inject && s.moxActive_);
        check("and is inside the time limit", s.limited() && s.edges == "+");
        s.key(false);
        run();
        check("and unkeys", !XmitBit && !s.txa && !s.moxActive_);
    }
    {
        HL2Stream s;
        s.key(true);
        run();
        s.when("space_mox_delay", [&] { s.key(true); });
        s.key(false);
        run();
        check("a re-key in the space window just carries on", XmitBit && s.txa && s.limited() && s.starts == 1 && s.edges == "+");
        s.key(false);
        run();
    }
    {
        HL2Stream s;
        s.txTimeoutSec_ = 0;   // runs out at once
        s.when("space_mox_delay", [&] { s.key(true); });
        s.key(true);
        run();
        check("a re-key as the time limit unkeys is limited too", !XmitBit && !s.txa && !s.moxActive_);
    }
    {
        // PureSignal puts its own attenuator value on once an over is up.
        HL2Stream s;
        s.setTxStepAttnDb(7);
        QObject::connect(&s, &HL2Stream::moxActiveChanged, [&](bool on) { if (on) s.setTxStepAttnDb(-28); });
        s.key(true);
        run();
        check("PureSignal's attenuator value is on during an over", s.attenuator() == -28);
        s.when("wire off", [&] { s.key(true); });
        s.key(false);
        run();
        check("a re-key in the last of a key-up transmits", XmitBit && s.txa && s.limited());
        s.key(false);
        run();
        check("and the receive attenuator value comes back after it", !XmitBit && s.attenuator() == 7);
        s.key(true);
        run();
        s.key(false);
        run();
        check("and after the over that follows", s.attenuator() == 7);
        s.when("mox_delay", [&] { s.key(false); });
        s.key(true);
        run();
        check("and after a cancelled key-down", s.attenuator() == 7);
        s.setTxStepAttnDb(3);
        s.key(true);
        run();
        s.key(false);
        run();
        check("a value set in receive is the one that comes back next", s.attenuator() == 3);
    }
    // The three stages of a key-up, by what the sequencer reports in each.
    for (const char *stage : {"space_mox_delay", "tx stop", "wire off"}) {
        std::printf(" a TCI app keys again at '%s'\n", stage);
        const QString at = QLatin1String(stage);
        const auto onAir = [](HL2Stream &s, TciServer &t) {
            return XmitBit && s.txa && s.limited() && t.txAudioOwner_ == &t.app && lyra::audio::g_tciHeld;
        };
        const auto offAir = [](HL2Stream &s, TciServer &t) {
            return !XmitBit && !s.txa && !s.moxActive_ && !t.txAudioOwner_ && !lyra::audio::g_tciHeld;
        };
        {
            HL2Stream s;
            TciServer t(&s);
            t.trx("true");
            run();
            s.when(at, [&] { t.trx("true"); });
            t.trx("false");
            run(120);
            check("its next over goes out, with its audio and a time limit", onAir(s, t));
            check("as an over of its own, and every client is told", s.edges == "+-+" && t.told == QLatin1String("trx:0,true trx:0,false trx:0,true "));
            t.trx("true");
            run();
            check("asking again while it is on changes nothing", onAir(s, t) && s.edges == "+-+");
            t.trx("false");
            run(120);
            check("it unkeys, and the mic was never on the air", offAir(s, t) && !t.micOnAir);
        }
        {
            HL2Stream s;
            TciServer t(&s);
            t.trx("true");
            run();
            s.when(at, [&] { t.trx("true"); t.trx("false"); });
            t.trx("false");
            run(120);
            check("its own unkey after that wins", offAir(s, t) && s.edges == "+-");
        }
        {
            HL2Stream s;
            TciServer t(&s);
            t.trx("true");
            run();
            s.when(at, [&] { t.trx("true"); s.key(false); });
            t.trx("false");
            run(120);
            check("so does the operator's", offAir(s, t) && s.edges == "+-");
        }
        {
            HL2Stream s;
            TciServer t(&s);
            t.trx("true");
            run();
            s.when(at, [&] { t.trx("true"); s.allowed = false; });
            t.trx("false");
            run(120);
            check("TX switched off meanwhile: not keyed", !XmitBit && !s.moxActive_ && !lyra::audio::g_tciHeld);
        }
        {
            HL2Stream s;
            TciServer t(&s);
            t.trx("true");
            run();
            s.when(at, [&] { t.trx("true"); t.leaves(); });
            t.trx("false");
            run(120);
            check("the app has left: not keyed", offAir(s, t));
        }
        {
            HL2Stream s;
            TciServer t(&s);
            t.voiceSessionWs_ = &t.app;
            t.trx("true");
            run();
            s.when(at, [&] { t.trx("true"); t.voiceSessionWs_ = nullptr; });
            t.trx("false");
            run(120);
            check("its voice session has ended: not keyed", offAir(s, t) && s.edges == "+-");
        }
        {
            HL2Stream s;
            TciServer t(&s);
            s.key(true);
            run();
            s.when(at, [&] { t.trx("true"); });
            s.key(false);
            run(120);
            check("after the operator's own over it is one of its own too", onAir(s, t) && s.edges == "+-+");
            t.trx("false");
            run(120);
        }
    }
    std::printf("%s (%d failures)\n", g_failures ? "FAILED" : "OK", g_failures);
    return g_failures ? 1 : 0;
}

#include "test_tx_keying_limit.moc"

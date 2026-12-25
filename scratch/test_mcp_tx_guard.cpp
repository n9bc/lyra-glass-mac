// Offline test for the MCP transmit guard (src/mcp/McpTxGuard.h): every
// refusal before a key-down, the time limit, the drive cap and the band check
// while keyed, and the cases that unkey and block MCP transmit until the
// operator re-arms.  A fake radio port records the guard's key-downs and
// releases; a fake clock moves time.  Nothing here reaches a radio.
//   build: cmake --build build --target test_mcp_tx_guard
//   run:   build/test_mcp_tx_guard   (or ctest -R '^mcp_tx_guard$')
#include "mcp/McpTxGuard.h"

#include <QCoreApplication>
#include <QJsonArray>
#include <QJsonObject>
#include <QStringList>

#include <cstdio>
#include <memory>

using namespace lyra::mcp;

static int g_failures = 0;

static void check(const char *name, bool ok, const QString &detail = QString())
{
    std::printf("  %-62s %s\n", name, ok ? "PASS" : "FAIL");
    if (ok) return;
    ++g_failures;
    if (!detail.isEmpty()) std::printf("    %s\n", qUtf8Printable(detail));
}

namespace {

struct FakePort : TxPort {
    Radio r;
    QStringList calls;
    TxGuard *guard = nullptr;

    FakePort()
    {
        r.streaming = true;
        r.consoleTxLive = true;
        r.mode = QStringLiteral("USB");
        r.drivePct = 20;
        r.tuneDrivePct = 20;
        r.cwDrivePct = 20;
        r.cwWpm = 20;
        r.txHz = 14200000;
    }
    Radio radio() const override { return r; }
    void keyDown(TxKind k, const QString &text) override
    {
        calls << (QStringLiteral("key:") + txKindName(k) + (text.isEmpty() ? QString() : QStringLiteral(":") + text));
        // TxController::pressed fires for the guard's own press too; the
        // engine wiring hands it on, and the guard must ignore it.
        if (guard && guard->inOwnPress()) guard->consolePress(QStringLiteral("MOX"));
    }
    void unkeyAll() override
    {
        calls << QStringLiteral("unkey");
        // VOX and the noise generator stay as they are.
        r.mox = r.tune = r.twoTone = r.cwKeying = false;
        if (guard && guard->inOwnPress()) guard->consolePress(QStringLiteral("PTT"));
    }
    void releaseOwn(TxKind k) override
    {
        calls << (QStringLiteral("release:") + txKindName(k));
        // Only what MCP armed: another source's MOX stays.
        switch (k) {
        case TxKind::Tune: r.tune = false; break;
        case TxKind::TwoTone: r.twoTone = false; break;
        case TxKind::Cw: r.cwKeying = false; break;
        case TxKind::Mox:
        case TxKind::None: break;
        }
        if (guard && guard->inOwnPress()) guard->consolePress(QStringLiteral("TUN"));
    }
    // The radio answers a key-down the way HL2Stream reports it.
    void confirm(TxKind k)
    {
        switch (k) {
        case TxKind::Mox: r.mox = true; break;
        case TxKind::Tune: r.mox = true; r.tune = true; break;
        case TxKind::TwoTone: r.mox = true; r.twoTone = true; break;
        case TxKind::Cw: r.cwKeying = true; break;
        case TxKind::None: break;
        }
    }
};

struct Rig {
    FakePort port;
    qint64 now = 100000;
    std::unique_ptr<TxGuard> guard;

    explicit Rig(bool allowed = true)
    {
        guard = std::make_unique<TxGuard>(&port);
        port.guard = guard.get();
        guard->setClock([this] { return now; });
        TxLimits l;
        l.maxSeconds = 30;
        l.maxDrivePct = 25;
        guard->setLimits(l);
        guard->setAllowed(allowed);
    }
    QString code(const QJsonObject &o) const { return o.value(QStringLiteral("error")).toString(); }
    QString state() const { return guard->status().value(QStringLiteral("state")).toString(); }
    void advance(qint64 ms)
    {
        now += ms;
        guard->poll();
    }
    // Keys and confirms, as a normal key-down goes.
    QJsonObject keyOnAir(TxKind k, std::optional<int> secs = std::nullopt, const QString &text = QString())
    {
        const QJsonObject o = guard->key(k, secs, text, QStringLiteral("test-client"));
        port.confirm(k);
        advance(50);
        return o;
    }
};

}  // namespace

static void testRefusals()
{
    std::printf("refused before key-down\n");
    {
        Rig g(false);
        const QJsonObject o = g.guard->key(TxKind::Mox, 5, {}, {});
        check("not allowed by the operator", g.code(o) == QLatin1String("not_allowed") && g.port.calls.isEmpty());
    }
    {
        Rig g;
        g.port.r.streaming = false;
        check("radio not streaming", g.code(g.guard->key(TxKind::Mox, 5, {}, {})) == QLatin1String("not_streaming"));
    }
    {
        Rig g;
        g.port.r.consoleTxLive = false;
        check("console TX switch off", g.code(g.guard->key(TxKind::Mox, 5, {}, {})) == QLatin1String("console_tx_off"));
    }
    {
        Rig g;
        g.port.r.mox = true;
        check("the operator is transmitting", g.code(g.guard->key(TxKind::Tune, 5, {}, {})) == QLatin1String("busy"));
        g.port.r.mox = false;
        g.port.r.cwKeying = true;
        check("the CW keyer is sending", g.code(g.guard->key(TxKind::Mox, 5, {}, {})) == QLatin1String("busy"));
        g.port.r.cwKeying = false;
        g.port.r.twoTone = true;
        check("2-Tone armed", g.code(g.guard->key(TxKind::Mox, 5, {}, {})) == QLatin1String("busy"));
        g.port.r.twoTone = false;
        g.port.r.noise = true;
        const QJsonObject o = g.guard->key(TxKind::Mox, 5, {}, {});
        check("the noise generator armed", g.code(o) == QLatin1String("busy")
                                               && o.value(QStringLiteral("message")).toString().contains(QLatin1String("test signal")));
        g.port.r.noise = false;
        g.port.r.vox = true;
        check("VOX on", g.code(g.guard->key(TxKind::Tune, 5, {}, {})) == QLatin1String("vox_on"));
        check("... nothing keyed", g.port.calls.isEmpty());
    }
    {
        Rig g;
        g.port.r.txInhibit = true;
        check("TX inhibit", g.code(g.guard->key(TxKind::Mox, 5, {}, {})) == QLatin1String("tx_inhibit"));
        g.port.r.txInhibit = false;
        g.port.r.swrTripped = true;
        check("SWR tripped", g.code(g.guard->key(TxKind::Mox, 5, {}, {})) == QLatin1String("swr_tripped"));
        g.port.r.swrTripped = false;
        g.port.r.txLockout = true;
        check("a TX lockout", g.code(g.guard->key(TxKind::Mox, 5, {}, {})) == QLatin1String("tx_lockout"));
        g.port.r.txLockoutWhy = QStringLiteral("the console's words");
        const auto o = g.guard->key(TxKind::Mox, 5, {}, {});
        check("... and in the console's words", g.code(o) == QLatin1String("tx_lockout")
                                                     && o.value(QStringLiteral("message")).toString() == g.port.r.txLockoutWhy);
        g.port.r.txLockout = false;
        g.port.r.txLockoutWhy.clear();
        g.port.r.tuneLockoutWhy = QStringLiteral("only Tune");
        check("... or for TUNE alone", g.code(g.guard->key(TxKind::Tune, 5, {}, {})) == QLatin1String("tx_lockout")
                                           && g.guard->refusal(TxKind::Mox).isEmpty());
    }
    {
        Rig g;
        check("send_cw in USB", g.code(g.guard->key(TxKind::Cw, {}, QStringLiteral("CQ"), {})) == QLatin1String("wrong_mode"));
        g.port.r.mode = QStringLiteral("CWU");
        g.port.r.cwDriveZero = true;
        check("send_cw at 0% drive", g.code(g.guard->key(TxKind::Cw, {}, QStringLiteral("CQ"), {})) == QLatin1String("drive_zero"));
        g.port.r.cwDriveZero = false;
        check("set_mox in CW", g.code(g.guard->key(TxKind::Mox, 5, {}, {})) == QLatin1String("wrong_mode"));
        g.port.r.cwFilter = true;
        const QJsonObject o = g.guard->key(TxKind::Cw, {}, QStringLiteral("CQ"), {});
        check("send_cw, split across filters",
              g.code(o) == QLatin1String("cw_split_filter")
                  && o.value(QStringLiteral("message")).toString().contains(QLatin1String("Turn split off")));
        g.port.r.cwXit = true;
        check("send_cw, XIT on another filter",
              g.guard->key(TxKind::Cw, {}, QStringLiteral("CQ"), {}).value(QStringLiteral("message")).toString()
                  == QLatin1String("XIT puts transmit on another filter. Turn XIT off, or make it smaller."));
        check("... nothing keyed", g.port.calls.isEmpty());
        g.port.r.mode = QStringLiteral("USB");
        check("set_mox, split across filters: MOX moves them itself",
              g.code(g.guard->key(TxKind::Mox, 5, {}, {})) != QLatin1String("cw_split_filter"));
        g.guard->stop(QStringLiteral("test"), {});
    }
    {
        Rig g;
        g.port.r.mode = QStringLiteral("AM");
        check("2-Tone in AM", g.code(g.guard->key(TxKind::TwoTone, 5, {}, {})) == QLatin1String("wrong_mode"));
        g.port.r.mode = QString();
        check("no mode at all", g.code(g.guard->key(TxKind::Tune, 5, {}, {})) == QLatin1String("wrong_mode"));
    }
    {
        Rig g;
        g.port.r.bandProblem = QStringLiteral("Out of band: 14.400 MHz is outside 20m");
        const QJsonObject o = g.guard->key(TxKind::Tune, 5, {}, {});
        check("out of band", g.code(o) == QLatin1String("out_of_band")
                                 && o.value(QStringLiteral("message")).toString().contains(QLatin1String("outside 20m")));
    }
    {
        Rig g;
        g.port.r.twoToneBandProblem = QStringLiteral("Out of band: the 1900 Hz tone is outside 20m");
        const QJsonObject o = g.guard->key(TxKind::TwoTone, 5, {}, {});
        check("2-Tone's tones out of band", g.code(o) == QLatin1String("out_of_band")
                                                && o.value(QStringLiteral("message")).toString().contains(QLatin1String("1900 Hz")));
        check("... while MOX in the same filter is fine", g.guard->refusal(TxKind::Mox).isEmpty());
    }
    {
        Rig g;
        g.port.r.mode = QStringLiteral("CWU");
        g.port.r.drivePct = 10;
        g.port.r.cwDrivePct = 30.6;   // the HL2's CW carrier at 10 % drive
        const QJsonObject o = g.guard->key(TxKind::Cw, {}, QStringLiteral("TEST"), {});
        check("CW held to the cap at the power it keys at", g.code(o) == QLatin1String("drive_above_cap")
                                                                && o.value(QStringLiteral("message")).toString().contains(QLatin1String("as hot as")));
        g.port.r.cwDrivePct = 25;
        check("... and allowed at the cap", g.guard->refusal(TxKind::Cw, QStringLiteral("TEST")).isEmpty());
    }
    {
        Rig g;
        g.port.r.drivePct = 30;
        check("drive above MCP's cap", g.code(g.guard->key(TxKind::Mox, 5, {}, {})) == QLatin1String("drive_above_cap"));
        check("... TUNE goes by its own drive", g.guard->refusal(TxKind::Tune).isEmpty());
        g.port.r.drivePct = 10;
        g.port.r.tuneDrivePct = 40;
        check("TUNE drive above the cap", g.code(g.guard->key(TxKind::Tune, 5, {}, {})) == QLatin1String("drive_above_cap"));
        g.port.r.tuneDrivePct = 25;
        check("drive exactly at the cap is allowed", g.guard->refusal(TxKind::Tune).isEmpty());
    }
    {
        Rig g;
        g.port.r.mode = QStringLiteral("CWU");
        check("send_cw with no text", g.code(g.guard->key(TxKind::Cw, {}, QStringLiteral("   "), {})) == QLatin1String("no_text"));
        check("a character the keyer cannot send",
              g.code(g.guard->key(TxKind::Cw, {}, QStringLiteral("CQ #1"), {})) == QLatin1String("bad_text"));
        check("over 200 characters",
              g.code(g.guard->key(TxKind::Cw, {}, QString(201, QLatin1Char('E')), {})) == QLatin1String("too_long"));
        // 23.2 s of keying at 20 WPM and weight 50, 32.2 s at weight 90
        // (CwMorse stretches the marks), with a 30 s limit.
        const QString digits = QStringLiteral("0000 0000 0000 0000 0");
        check("weight 50: in time", g.guard->refusal(TxKind::Cw, digits).isEmpty());
        g.port.r.cwWeight = 90;
        check("weight 90: the same text takes too long", g.code(g.guard->key(TxKind::Cw, {}, digits, {})) == QLatin1String("too_long"));
        g.port.r.cwWeight = 50;
        g.port.r.cwWpm = 5;
        check("too slow to finish within the limit",
              g.code(g.guard->key(TxKind::Cw, {}, QStringLiteral("CQ CQ CQ DE N0CALL N0CALL K"), {})) == QLatin1String("too_long"));
        check("nothing was keyed by any refusal", g.port.calls.isEmpty());
    }
    {
        check("morse units: E", TxGuard::morseUnits(QStringLiteral("E")) == 1);
        check("morse units: EE", TxGuard::morseUnits(QStringLiteral("EE")) == 5);
        check("morse units: E E", TxGuard::morseUnits(QStringLiteral("E E")) == 9);
        check("morse units: PARIS (no trailing gap)", TxGuard::morseUnits(QStringLiteral("paris")) == 43);
        QChar bad;
        check("morse units: unsendable", TxGuard::morseUnits(QStringLiteral("A~"), &bad) == -1 && bad == QLatin1Char('~'));
    }
}

static void testKeyDown()
{
    std::printf("key-down and the time limit\n");
    {
        Rig g;
        const QJsonObject o = g.guard->key(TxKind::Mox, 10, {}, QStringLiteral("claude-code"));
        check("MOX requested", o.value(QStringLiteral("state")).toString() == QLatin1String("requested")
                                   && g.port.calls == QStringList{QStringLiteral("key:mox")});
        check("its own press does not count as the operator's", !g.guard->blocked() && g.guard->keyed());
        g.port.confirm(TxKind::Mox);
        g.advance(40);
        check("on air once the radio keys", g.state() == QLatin1String("on_air") && g.guard->onAir());
        check("10 s granted", g.guard->status().value(QStringLiteral("seconds_granted")).toInt() == 10);
        g.advance(9000);
        check("still on air at 9 s", g.guard->onAir());
        g.advance(1000);
        check("unkeyed at the limit", !g.guard->keyed() && g.port.calls.last() == QLatin1String("unkey"));
        check("... not blocked", !g.guard->blocked());
        check("... and says why", g.guard->status().value(QStringLiteral("last_end")).toString().contains(QLatin1String("10 s limit")));
        const QJsonObject again = g.guard->key(TxKind::Mox, 5, {}, {});
        check("a second key-down waits a moment", g.code(again) == QLatin1String("cooldown"));
        g.advance(1000);
        check("... then is allowed", g.guard->refusal(TxKind::Mox).isEmpty());
    }
    {
        Rig g;
        g.guard->key(TxKind::Tune, 999, {}, {});
        check("seconds above the limit get the limit", g.guard->status().value(QStringLiteral("seconds_granted")).toInt() == 30);
    }
    {
        Rig g;
        g.guard->key(TxKind::Tune, {}, {}, {});
        check("no seconds: the limit", g.guard->status().value(QStringLiteral("seconds_granted")).toInt() == 30);
    }
    {
        Rig g;
        g.keyOnAir(TxKind::Tune, 10);
        g.advance(8000);
        const QJsonObject ext = g.guard->key(TxKind::Tune, 20, {}, {});
        check("the same kind again sets a new end from now", ext.value(QStringLiteral("extended")).toBool()
                                                                 && qAbs(g.guard->secondsLeft() - 20.0) < 0.2);
        g.guard->key(TxKind::Tune, 30, {}, {});
        check("... never past the limit from key-down",
              qAbs(g.guard->secondsLeft() - (30.0 - 8.05)) < 0.2, QString::number(g.guard->secondsLeft()));
        g.guard->key(TxKind::Tune, 2, {}, {});
        check("... and can be made shorter", qAbs(g.guard->secondsLeft() - 2.0) < 0.2);
        g.guard->key(TxKind::Tune, 30, {}, {});
        check("... without a second key-down", g.port.calls.count(QStringLiteral("key:tune")) == 1);
        g.advance(22000);
        check("... and ends at the limit", !g.guard->keyed());
    }
    {
        Rig g;
        g.keyOnAir(TxKind::Tune, 10);
        const QJsonObject o = g.guard->key(TxKind::Mox, 10, {}, {});
        check("another kind while keyed is refused", g.code(o) == QLatin1String("busy") && g.guard->onAir());
    }
    {
        Rig g;
        g.guard->key(TxKind::Mox, 10, {}, {});
        g.advance(1000);
        check("waiting for the radio to key", g.state() == QLatin1String("requested"));
        g.advance(600);
        check("ended when the radio never keyed", !g.guard->keyed() && g.port.calls.last() == QLatin1String("unkey"));
        check("... not blocked", !g.guard->blocked());
    }
    {
        Rig g;
        g.keyOnAir(TxKind::Mox, 30);
        TxLimits l;
        l.maxSeconds = 5;
        l.maxDrivePct = 25;
        g.guard->setLimits(l);
        g.advance(5000);
        check("a shorter limit applies to a key-down already running", !g.guard->keyed());
    }
    {
        Rig g;
        g.port.r.mode = QStringLiteral("CWL");
        const QJsonObject o = g.guard->key(TxKind::Cw, {}, QStringLiteral("cq test"), QStringLiteral("x"));
        check("CW requested with its text", o.value(QStringLiteral("state")).toString() == QLatin1String("requested")
                                                && g.port.calls == QStringList{QStringLiteral("key:cw:cq test")});
        g.port.confirm(TxKind::Cw);
        g.advance(100);
        check("CW on air while the keyer sends", g.guard->onAir());
        g.port.r.cwKeying = false;
        g.advance(100);
        check("CW ends when the text is sent", !g.guard->keyed() && !g.guard->blocked());
        check("... without an abort", !g.port.calls.contains(QStringLiteral("unkey")));
    }
    {
        Rig g;
        g.port.r.mode = QStringLiteral("CWU");
        g.keyOnAir(TxKind::Cw, {}, QStringLiteral("TEST"));
        g.advance(30000);
        check("CW aborted at the limit", !g.guard->keyed() && g.port.calls.last() == QLatin1String("unkey"));
    }
}

static void testWhileKeyed()
{
    std::printf("while keyed\n");
    {
        Rig g;
        g.keyOnAir(TxKind::Mox, 20);
        g.port.r.drivePct = 50;
        g.advance(100);
        check("drive raised above the cap unkeys", !g.guard->keyed() && !g.guard->blocked());
    }
    {
        Rig g;
        g.keyOnAir(TxKind::Tune, 20);
        g.port.r.drivePct = 80;   // TUNE goes by its own drive
        g.advance(100);
        check("... TUNE keeps going on the MOX drive", g.guard->onAir());
        g.port.r.tuneDrivePct = 26;
        g.advance(100);
        check("... and stops on its own drive", !g.guard->keyed());
    }
    {
        Rig g;
        g.port.r.mode = QStringLiteral("CWU");
        g.keyOnAir(TxKind::Cw, {}, QStringLiteral("TEST DE N0CALL"));
        g.port.r.cwDrivePct = 26;
        g.advance(100);
        check("CW stops when its keyed power rises above the cap", !g.guard->keyed() && !g.guard->blocked());
    }
    {
        Rig g;
        g.keyOnAir(TxKind::TwoTone, 20);
        g.port.r.twoToneBandProblem = QStringLiteral("Out of band");
        g.advance(100);
        check("2-Tone stops when its tones leave the band", !g.guard->keyed() && !g.guard->blocked());
    }
    {
        Rig g;
        g.keyOnAir(TxKind::Mox, 20);
        g.port.r.bandProblem = QStringLiteral("Out of band");
        g.advance(100);
        check("a band-plan objection unkeys", !g.guard->keyed() && !g.guard->blocked());
    }
    {
        Rig g;
        g.keyOnAir(TxKind::Mox, 20);
        g.port.r.mode = QStringLiteral("CWU");
        g.advance(100);
        check("a mode change that does not suit unkeys", !g.guard->keyed());
    }
    {
        Rig g;
        g.keyOnAir(TxKind::Mox, 20);
        g.guard->setAllowed(false);
        check("the operator turning MCP transmit off unkeys at once",
              !g.guard->keyed() && g.port.calls.last() == QLatin1String("unkey"));
        g.guard->setAllowed(true);
        check("... and it can key again after", !g.guard->blocked());
    }
    struct Case {
        const char *name;
        void (*apply)(FakePort &);
    };
    const Case blocking[] = {
        {"console TX switch off -> unkey and block", [](FakePort &p) { p.r.consoleTxLive = false; }},
        {"radio stopped streaming -> unkey and block", [](FakePort &p) { p.r.streaming = false; }},
        {"TX inhibit -> unkey and block", [](FakePort &p) { p.r.txInhibit = true; }},
        {"SWR trip -> unkey and block", [](FakePort &p) { p.r.swrTripped = true; }},
        {"a lockout -> unkey and block", [](FakePort &p) { p.r.txLockout = true; }},
        {"unkeyed outside MCP -> block", [](FakePort &p) { p.r.mox = false; }},
        {"TUNE armed over MCP's MOX -> block", [](FakePort &p) { p.r.tune = true; }},
        {"the CW keyer starts -> block", [](FakePort &p) { p.r.cwKeying = true; }},
        {"VOX comes on -> unkey and block", [](FakePort &p) { p.r.vox = true; }},
        {"the noise generator armed -> block", [](FakePort &p) { p.r.noise = true; }},
    };
    for (const Case &c : blocking) {
        Rig g;
        g.keyOnAir(TxKind::Mox, 20);
        c.apply(g.port);
        g.advance(100);
        check(c.name, !g.guard->keyed() && g.guard->blocked() && g.port.calls.last() == QLatin1String("unkey"));
        check("... and the next key-down is refused", g.code(g.guard->key(TxKind::Mox, 5, {}, {})) == QLatin1String("blocked"));
    }
    {
        Rig g;
        g.keyOnAir(TxKind::Mox, 20);
        g.port.r.txLockout = true;
        g.port.r.txLockoutWhy = QStringLiteral("the console's words");
        g.advance(100);
        check("a lockout with words of its own -> block, and says them",
              g.guard->blocked() && g.guard->blockReason() == g.port.r.txLockoutWhy);
    }
    {
        Rig g;
        g.keyOnAir(TxKind::Mox, 20);
        g.port.r.manualSource = false;   // a hardware PTT keyed over MCP's MOX
        g.advance(100);
        check("hardware PTT takes the key -> block", !g.guard->keyed() && g.guard->blocked());
        check("... without unkeying the PTT's MOX", !g.port.calls.contains(QStringLiteral("unkey")) && g.port.r.mox
                                                        && g.port.calls.last() == QLatin1String("release:mox"));
    }
    {
        Rig g;
        g.keyOnAir(TxKind::Tune, 20);
        g.port.r.manualSource = false;   // a PTT over MCP's TUNE
        g.advance(100);
        check("PTT over MCP's TUNE -> block, TUNE released", !g.guard->keyed() && g.guard->blocked() && !g.port.r.tune);
        check("... and the PTT's MOX stays", g.port.r.mox && !g.port.calls.contains(QStringLiteral("unkey"))
                                                 && g.port.calls.last() == QLatin1String("release:tune"));
    }
    {
        Rig g;
        g.keyOnAir(TxKind::Mox, 20);
        g.guard->consolePress(QStringLiteral("MOX"));
        check("a console press releases at once", !g.guard->keyed() && g.port.calls.last() == QLatin1String("unkey"));
        check("... and blocks MCP transmit", g.guard->blocked()
                                                 && g.guard->blockReason().contains(QLatin1String("pressed MOX")));
        g.advance(5000);
        check("... until the operator re-arms", g.code(g.guard->key(TxKind::Mox, 5, {}, {})) == QLatin1String("blocked"));
        g.guard->rearm();
        check("re-armed", !g.guard->blocked() && g.guard->refusal(TxKind::Mox).isEmpty());
    }
    {
        Rig g;
        g.guard->consolePress(QStringLiteral("MOX"));
        check("a console press while MCP is idle changes nothing", !g.guard->blocked());
    }
    {
        Rig g;
        g.keyOnAir(TxKind::TwoTone, 20);
        g.guard->operatorStop();
        check("the badge's Stop releases and blocks", !g.guard->keyed() && g.guard->blocked());
        g.guard->setAllowed(false);
        g.guard->setAllowed(true);
        check("turning Allow off and on re-arms", !g.guard->blocked());
    }
    {
        Rig g;
        g.guard->operatorStop();
        check("Stop while idle still releases and blocks", g.port.calls.last() == QLatin1String("unkey") && g.guard->blocked());
        g.guard->setAllowed(true);
        check("writing Allow on again does not re-arm", g.guard->blocked());
    }
    {
        Rig g;
        g.port.r.mox = true;   // the operator's own MOX
        g.guard->operatorStop();
        check("Stop while idle releases another key and blocks",
              g.port.calls.last() == QLatin1String("unkey") && g.guard->blocked());
    }
    {
        Rig g;
        g.port.r.mode = QStringLiteral("CWU");
        g.keyOnAir(TxKind::Cw, {}, QStringLiteral("TEST DE N0CALL"));
        g.port.r.mox = true;
        g.port.r.manualSource = false;
        g.advance(100);
        check("PTT keyed during MCP CW -> abort and block", !g.guard->keyed() && g.guard->blocked());
        check("... the CW aborted, the PTT's MOX left", g.port.calls.last() == QLatin1String("release:cw")
                                                          && !g.port.calls.contains(QStringLiteral("unkey")) && g.port.r.mox);
    }
    {
        Rig g;
        g.port.r.mode = QStringLiteral("CWU");
        g.keyOnAir(TxKind::Cw, {}, QStringLiteral("TEST DE N0CALL"));
        g.port.r.mox = true;   // a P2 rig's keyer raises MOX itself
        g.advance(100);
        check("the keyer's own MOX during MCP CW keeps sending", g.guard->onAir());
        g.port.r.mox = false;
        g.port.r.cwKeying = false;
        g.advance(100);
        check("... and ends when the text is sent", !g.guard->keyed() && !g.guard->blocked());
    }
}

static void testStop()
{
    std::printf("stop\n");
    {
        Rig g;
        g.keyOnAir(TxKind::Mox, 20);
        const QJsonObject o = g.guard->stop(QStringLiteral("stop_transmit"), QStringLiteral("c"));
        check("stop unkeys MCP's key-down", !g.guard->keyed() && o.value(QStringLiteral("was_keyed")).toBool()
                                                && g.port.calls.last() == QLatin1String("unkey"));
        check("... without blocking", !g.guard->blocked());
    }
    {
        Rig g(false);
        g.port.r.mox = true;   // the operator's own MOX
        g.guard->operatorStop();
        g.port.r.mox = true;
        const QJsonObject o = g.guard->stop(QStringLiteral("stop_transmit"), {});
        check("stop releases any key, even blocked and not allowed",
              o.value(QStringLiteral("stopped")).toBool() && g.port.calls.last() == QLatin1String("unkey")
                  && o.value(QStringLiteral("was_keyed")).toBool());
    }
    {
        Rig g;
        g.port.r.vox = true;   // armed, not keyed
        const QJsonObject o = g.guard->stop(QStringLiteral("set_mox off"), {});
        check("stop with nothing keyed still releases, and leaves VOX on",
              g.port.calls == QStringList{QStringLiteral("unkey")} && g.port.r.vox
                  && o.value(QStringLiteral("stopped")).toBool() && !o.value(QStringLiteral("was_keyed")).toBool());
    }
    {
        auto port = std::make_unique<FakePort>();
        {
            TxGuard guard(port.get());
            guard.setAllowed(true);
            guard.key(TxKind::Mox, 5, {}, {});
        }
        check("the guard going away unkeys", port->calls.last() == QLatin1String("unkey"));
    }
    {
        Rig g;
        g.keyOnAir(TxKind::Mox, 20);
        const QJsonObject s = g.guard->status();
        check("status while keyed", s.value(QStringLiteral("state")).toString() == QLatin1String("on_air")
                                        && s.value(QStringLiteral("kind")).toString() == QLatin1String("mox")
                                        && s.value(QStringLiteral("client")).toString() == QLatin1String("test-client")
                                        && s.value(QStringLiteral("limits")).toObject().value(QStringLiteral("max_seconds")).toInt() == 30);
        check("events kept", !s.value(QStringLiteral("events")).toArray().isEmpty());
    }
}

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);   // for the guard's QTimer
    testRefusals();
    testKeyDown();
    testWhileKeyed();
    testStop();
    std::printf(g_failures ? "mcp_tx_guard: %d FAILED\n" : "mcp_tx_guard: all passed\n", g_failures);
    return g_failures ? 1 : 0;
}

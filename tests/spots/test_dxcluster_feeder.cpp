// DX cluster feeder on loopback (ticket 03: the feeder moved from QTcpSocket
// to lyra::net::TcpSocket).  A fake cluster node on 127.0.0.1 prompts for a
// login, checks the call it gets, then sends spot lines split across writes.
// Seam: DxClusterFeeder's settings + the real SpotStore's allSpots().  No radio.
#include "dxcluster_feeder.h"
#include "net/TcpSocket.h"
#include "prefs.h"
#include "spotstore.h"
#include "check.h"

#include <CoreFoundation/CoreFoundation.h>

#include <QCoreApplication>
#include <QElapsedTimer>
#include <QSettings>
#include <QTemporaryDir>
#include <QTimer>
#include <QVariantMap>

#include <arpa/inet.h>
#include <fcntl.h>
#include <functional>
#include <memory>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include "hl2_stream.h"
#include "wdsp_engine.h"
bool lyra::ipc::HL2Stream::txBlocksBandJump(quint32, bool) { return false; }
void lyra::ipc::HL2Stream::setRx1FreqHz(quint32) {}
void lyra::ipc::HL2Stream::setVfoBHz(quint32) {}
void lyra::ipc::HL2Stream::setSplitEnabled(bool) {}
void lyra::ipc::HL2Stream::setRptActive(bool) {}
int lyra::dsp::WdspEngine::cwMarkerOffsetForMode(const QString &) const { return 0; }

using lyra::net::TcpServer;
using lyra::net::TcpSocket;
using lyra::ui::DxClusterFeeder;
using lyra::ui::Prefs;
using lyra::ui::SpotStore;

// Qt's event loop plus the CFRunLoop, which drains GCD's main queue (the
// resolver calls back there).
static bool spin(const std::function<bool()> &done, int ms = 5000) {
    QElapsedTimer t;
    t.start();
    while (!done() && t.elapsed() < ms) {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 5);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
    }
    return done();
}

static QVariantMap spotOf(const SpotStore &s, const QString &call) {
    for (const QVariant &v : s.allSpots())
        if (v.toMap().value("call").toString() == call) return v.toMap();
    return {};
}

static void configure(std::uint16_t port, bool enabled) {
    QSettings s;
    s.setValue("spots/telnet/enabled", enabled);
    s.setValue("spots/telnet/host", "127.0.0.1");
    s.setValue("spots/telnet/port", int(port));
    s.setValue("spots/telnet/login_call", "n0call");
    s.setValue("spots/telnet/login_commands", "set/name Test");
}

TEST(logs_in_and_turns_cluster_lines_into_spots) {
    TcpServer node;
    CHECK(node.listen(lyra::net::kLoopbackIpv4, 0));
    TcpSocket *peer = nullptr;
    QByteArray fromFeeder;
    QObject::connect(&node, &TcpServer::newConnection, [&] {
        while (TcpSocket *c = node.nextPendingConnection()) {
            peer = c;
            QObject::connect(c, &TcpSocket::readyRead, [&, c] {
                const bool hadCall = fromFeeder.contains("\r\n");
                fromFeeder += c->readAll();
                // Like a real node, greet on a new line once the call is in.
                if (!hadCall && fromFeeder.contains("\r\n")) c->write("\r\nHello N0CALL\r\n");
            });
            c->write("Welcome to the test node\r\nPlease enter your call: ");
        }
    });
    configure(node.serverPort(), true);

    Prefs p;
    SpotStore store(&p, nullptr, nullptr);
    DxClusterFeeder feeder(&store, &p);   // enabled in settings: connects at once

    // The prompt has no newline; the feeder must still answer it, upper-cased.
    CHECK(spin([&] { return fromFeeder.contains("N0CALL\r\n"); }));
    // Login commands follow after the MOTD delay.
    CHECK(spin([&] { return fromFeeder.contains("set/name Test\r\n"); }));
    if (!peer) return;

    // One spot split mid-line across two writes, then a non-spot line.
    peer->write("DX de W3LPL:     14025.0  DL1ABC       CW up 2               12");
    spin([] { return false; }, 100);
    peer->write("34Z\r\nW3LPL de NODE 2034Z >\r\n");
    peer->write("DX de K1TTT-#:   7074.0  JA1XYZ       FT8 -12 dB             2035Z\r\n");
    CHECK(spin([&] { return !spotOf(store, "JA1XYZ").isEmpty(); }));

    const QVariantMap cw = spotOf(store, "DL1ABC");
    CHECK(cw.value("freqHz").toDouble() == 14025000.0);
    CHECK(cw.value("mode").toString() == "CW");
    CHECK(cw.value("source").toString() == "telnet");
    CHECK(cw.value("text").toString() == "CW up 2  de W3LPL");   // time stamp dropped
    CHECK(cw.value("spotter").toString() == "W3LPL");   // kept apart for the logbook's DX coach
    CHECK(spotOf(store, "JA1XYZ").value("mode").toString() == "FT8");
    CHECK(spotOf(store, "JA1XYZ").value("spotter").toString() == "K1TTT-#");
    CHECK(store.allSpots().size() == 2);   // the prompt line is not a spot

    // Turning it off drops the connection and its spots.
    bool peerGone = false;
    QObject::connect(peer, &TcpSocket::disconnected, [&] { peerGone = true; });
    feeder.setEnabled(false);
    CHECK(store.allSpots().isEmpty());
    CHECK(spin([&] { return peerGone; }));
}

TEST(stays_off_until_enabled) {
    TcpServer node;
    CHECK(node.listen(lyra::net::kLoopbackIpv4, 0));
    int accepted = 0;
    QObject::connect(&node, &TcpServer::newConnection, [&] {
        while (node.nextPendingConnection()) ++accepted;
    });
    configure(node.serverPort(), false);

    Prefs p;
    SpotStore store(&p, nullptr, nullptr);
    DxClusterFeeder feeder(&store, &p);
    spin([] { return false; }, 300);
    CHECK(accepted == 0);
    feeder.setEnabled(true);
    CHECK(spin([&] { return accepted == 1; }));
}

// ---- What the operator is told when it does not work --------------------

static DxClusterFeeder::Pace quick() {
    DxClusterFeeder::Pace p;
    p.connectMs = 400;
    p.firstRetryMs = 60;
    p.lastRetryMs = 200;
    p.loginMs = 100;
    return p;
}

// A port on this Mac that nothing listens on.
static std::uint16_t closedPort() {
    TcpServer s;
    s.listen(lyra::net::kLoopbackIpv4, 0);
    return s.serverPort();
}

TEST(says_when_nothing_answers_and_gives_the_attempt_up) {
    // A listener whose queue is full: macOS drops the next call, as a firewall does.
    const int srv = ::socket(AF_INET, SOCK_STREAM, 0);
    sockaddr_in a{};
    a.sin_len = sizeof a;
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t len = sizeof a;
    CHECK(::bind(srv, reinterpret_cast<sockaddr *>(&a), sizeof a) == 0 && ::listen(srv, 1) == 0);
    ::getsockname(srv, reinterpret_cast<sockaddr *>(&a), &len);
    int full[8];
    for (int &f : full) {
        f = ::socket(AF_INET, SOCK_STREAM, 0);
        ::fcntl(f, F_SETFL, O_NONBLOCK);
        ::connect(f, reinterpret_cast<sockaddr *>(&a), sizeof a);
    }
    const int port = ntohs(a.sin_port);
    configure(std::uint16_t(port), true);
    Prefs p;
    SpotStore store(&p, nullptr, nullptr);
    DxClusterFeeder feeder(&store, &p, nullptr, quick());
    CHECK(feeder.status() == QStringLiteral("Connecting to 127.0.0.1 on port %1…").arg(port));
    CHECK(!feeder.failing());
    CHECK(spin([&] { return feeder.failing(); }, 3000));
    CHECK(feeder.status().startsWith(QStringLiteral("No answer from 127.0.0.1 on port %1. Trying again at ").arg(port)));
    CHECK(feeder.port() == port);   // the operator's own setting is left alone
    for (int f : full) ::close(f);
    ::close(srv);
}

TEST(says_when_the_port_is_refused_and_waits_longer_each_time) {
    const int port = closedPort();
    configure(std::uint16_t(port), true);
    Prefs p;
    SpotStore store(&p, nullptr, nullptr);
    DxClusterFeeder feeder(&store, &p, nullptr, quick());
    QVector<int> gaps;
    int last = 0;
    QObject::connect(&feeder, &DxClusterFeeder::statusChanged, [&](const QString &) {
        if (feeder.failing() && feeder.retryMs() != last) gaps << (last = feeder.retryMs());
    });
    CHECK(spin([&] { return gaps.size() >= 3; }));
    CHECK(gaps.mid(0, 3) == (QVector<int>{60, 120, 200}));
    // The reason stays on show while it waits, and while it tries again.
    CHECK(!spin([&] {
        return !feeder.failing()
               || !feeder.status().startsWith(QStringLiteral("127.0.0.1 refused the connection on port %1. Trying again ").arg(port));
    }, 1000));
    // The operator pressing Reconnect starts from the shortest wait again.
    feeder.reconnectNow();
    CHECK(spin([&] { return feeder.retryMs() == 60; }));
}

TEST(says_when_the_host_is_unknown) {
    configure(7300, false);
    Prefs p;
    SpotStore store(&p, nullptr, nullptr);
    DxClusterFeeder feeder(&store, &p, nullptr, quick());
    feeder.setHost("no such host");   // a space is in no name, so nothing is asked of the network
    feeder.setEnabled(true);
    CHECK(spin([&] { return feeder.failing(); }));
    CHECK(feeder.status().startsWith(QStringLiteral("Can't find no such host. Check the name, and that this Mac is online. Trying again at ")));
}

// A node that prompts, reads the call, answers `reply` and, when `hangsUp`, closes.
static QString refusalOf(const QByteArray &reply, bool hangsUp) {
    TcpServer node;
    node.listen(lyra::net::kLoopbackIpv4, 0);
    QObject::connect(&node, &TcpServer::newConnection, [&] {
        while (TcpSocket *c = node.nextPendingConnection()) {
            QObject::connect(c, &TcpSocket::readyRead, [&, c] {
                if (!c->readAll().contains("\r\n")) return;
                c->write(reply);
                if (hangsUp) c->disconnectFromHost();
            });
            c->write("login: ");
        }
    });
    configure(node.serverPort(), true);
    Prefs p;
    SpotStore store(&p, nullptr, nullptr);
    DxClusterFeeder feeder(&store, &p, nullptr, quick());
    spin([&] { return feeder.failing(); }, 1500);
    return feeder.failing() ? feeder.status() : QString();
}

TEST(says_when_the_login_is_refused) {
    const QString start = QStringLiteral("127.0.0.1 refused the login as N0CALL");
    CHECK(refusalOf("Sorry N0CALL is an invalid callsign\r\n", true)
              .startsWith(start + QStringLiteral(": Sorry N0CALL is an invalid callsign. Trying again at ")));
    CHECK(refusalOf("", true).startsWith(start + QStringLiteral(". Trying again at ")));   // hangs up without a word
    CHECK(refusalOf("login: ", false).startsWith(start + QStringLiteral(". Trying again at ")));   // asks again
    CHECK(refusalOf("password: ", false).startsWith(start + QStringLiteral(": it asks for a password. Trying again at ")));
    CHECK(refusalOf("Hello N0CALL, this is TEST\r\nLast login: 3-Dec-2026\r\nN0CALL de TEST >", false).isEmpty());
}

TEST(a_session_that_ends_after_it_worked_is_not_a_refused_login) {
    TcpServer node;
    CHECK(node.listen(lyra::net::kLoopbackIpv4, 0));
    TcpSocket *peer = nullptr;
    QObject::connect(&node, &TcpServer::newConnection, [&] {
        while (TcpSocket *c = node.nextPendingConnection()) {
            if (!peer) peer = c;
            QObject::connect(c, &TcpSocket::readyRead, [c] {
                if (c->readAll().contains("N0CALL")) c->write("Hello N0CALL\r\n");
            });
            c->write("login: ");
        }
    });
    configure(node.serverPort(), true);
    Prefs p;
    SpotStore store(&p, nullptr, nullptr);
    DxClusterFeeder feeder(&store, &p, nullptr, quick());
    CHECK(spin([&] { return feeder.status() == QStringLiteral("Logged in to 127.0.0.1 as N0CALL"); }));
    if (!peer) return;
    peer->write("DX de W3LPL:     14025.0  DL1ABC       CW      1234Z\r\n");
    CHECK(spin([&] { return feeder.status() == QStringLiteral("1 spot(s)"); }));
    peer->disconnectFromHost();
    CHECK(spin([&] { return feeder.failing(); }));
    CHECK(feeder.status().startsWith(QStringLiteral("127.0.0.1 closed the connection. Trying again at ")));
    feeder.setEnabled(false);
    CHECK(feeder.status() == QStringLiteral("Off"));
    CHECK(!feeder.failing());
}

// ---- Slow, silent and half-dead nodes -----------------------------------

// A feeder signed in as N0CALL on a node whose answers the test writes.
struct FakeNode {
    TcpServer server;
    TcpSocket *peer = nullptr;
    int connections = 0;
    QByteArray got;
    std::function<void(TcpSocket *)> onConnect, onData;
    Prefs prefs;
    std::unique_ptr<SpotStore> store;
    std::unique_ptr<DxClusterFeeder> feeder;
    QStringList said;

    void start(DxClusterFeeder::Pace pace) {
        server.listen(lyra::net::kLoopbackIpv4, 0);
        QObject::connect(&server, &TcpServer::newConnection, &server, [this] {
            while (TcpSocket *c = server.nextPendingConnection()) {
                peer = c;
                ++connections;
                got.clear();
                QObject::connect(c, &TcpSocket::readyRead, c, [this, c] {
                    got += c->readAll();
                    if (onData) onData(c);
                });
                if (onConnect) onConnect(c);
            }
        });
        configure(server.serverPort(), true);
        store = std::make_unique<SpotStore>(&prefs, nullptr, nullptr);
        feeder = std::make_unique<DxClusterFeeder>(store.get(), &prefs, nullptr, pace);
        QObject::connect(feeder.get(), &DxClusterFeeder::statusChanged, feeder.get(), [this](const QString &s) { said << s; });
    }
    bool everFailed() const {
        for (const QString &s : said) if (s.contains(QStringLiteral("Trying again"))) return true;
        return false;
    }
};
static const QString kLoggedIn = QStringLiteral("Logged in to 127.0.0.1 as N0CALL");
static void quietly(int ms) { spin([] { return false; }, ms); }

// Its first prompt comes after the call was sent without one.
TEST(a_slow_node_that_reads_the_call_it_already_has_is_logged_in_to) {
    FakeNode n;
    n.onData = [&n](TcpSocket *c) {
        if (n.got != "N0CALL\r\n") return;
        c->write("Welcome to the slow node\r\nlogin: ");
        QTimer::singleShot(30, c, [c] { c->write("\r\nHello N0CALL\r\n"); });
    };
    n.start(quick());
    CHECK(spin([&] { return n.said.contains(kLoggedIn); }));
    quietly(200);
    CHECK(!n.everFailed() && n.connections == 1);
    CHECK(n.feeder->status() == kLoggedIn);
}

TEST(a_slow_node_that_dropped_the_early_call_is_sent_it_again) {
    FakeNode n;
    bool asked = false;
    n.onData = [&](TcpSocket *c) {
        if (!asked) {
            asked = true;
            n.got.clear();   // typed before the prompt, so thrown away
            c->write("Please enter your call: ");
        } else if (n.got.contains("N0CALL\r\n")) {
            c->write("\r\nHello N0CALL\r\n");
        }
    };
    n.start(quick());
    CHECK(spin([&] { return n.feeder->status() == kLoggedIn; }));
    CHECK(spin([&] { return n.got.contains("set/name Test\r\n"); }));   // its commands too, once it is in
    CHECK(!n.everFailed() && n.connections == 1);
}

TEST(a_slow_node_that_asks_again_after_its_prompt_was_answered_refused_the_login) {
    FakeNode n;
    n.onData = [&n](TcpSocket *c) { if (n.got.endsWith("N0CALL\r\n")) c->write("login: "); };
    n.start(quick());
    CHECK(spin([&] { return n.feeder->failing(); }));
    CHECK(n.feeder->status().startsWith(QStringLiteral("127.0.0.1 refused the login as N0CALL. Trying again at ")));
}

TEST(a_node_that_never_answers_the_login_is_given_up) {
    FakeNode n;
    DxClusterFeeder::Pace p = quick();
    p.loginLimitMs = 400;
    n.start(p);
    CHECK(spin([&] { return n.feeder->failing(); }, 2000));
    CHECK(n.got.startsWith("N0CALL\r\n"));
    CHECK(n.feeder->status().startsWith(QStringLiteral("127.0.0.1 did not answer the login. Trying again at ")));
    CHECK(spin([&] { return n.connections == 2; }));
}

TEST(a_node_that_objects_and_stays_connected_refused_the_login) {
    FakeNode n;
    n.onConnect = [](TcpSocket *c) { c->write("login: "); };
    n.onData = [](TcpSocket *c) { c->write("Sorry, N0CALL is not allowed here\r\n"); };
    DxClusterFeeder::Pace p = quick();
    p.loginLimitMs = 400;
    n.start(p);
    CHECK(spin([&] { return n.feeder->failing(); }, 2000));
    CHECK(n.feeder->status().startsWith(QStringLiteral("127.0.0.1 refused the login as N0CALL: Sorry, N0CALL is not allowed here. Trying again at ")));
}

TEST(a_node_that_answers_in_its_own_way_is_kept) {
    // No line end after the greeting; and a greeting that starts like an objection.
    for (const char *greeting : {"N0CALL de TEST 24-Dec-2026 1234Z >", "Sorry about last night's outage\r\nHello N0CALL\r\n"}) {
        FakeNode n;
        n.onConnect = [](TcpSocket *c) { c->write("login: "); };
        n.onData = [&, first = true](TcpSocket *c) mutable { if (first) c->write(greeting); first = false; };
        DxClusterFeeder::Pace p = quick();
        p.loginLimitMs = 300;
        n.start(p);
        quietly(700);
        CHECK(!n.everFailed() && n.connections == 1);
        CHECK(n.feeder->status() == kLoggedIn);
    }
}

TEST(a_quiet_node_is_probed_and_kept_and_a_dead_one_is_given_up) {
    for (const bool answers : {true, false}) {
        FakeNode n;
        n.onConnect = [](TcpSocket *c) { c->write("login: "); };
        bool in = false;
        n.onData = [&](TcpSocket *c) {
            if (!in) { in = true; c->write("Hello N0CALL\r\n"); }
            else if (answers && n.got.endsWith("\r\n\r\n")) c->write("N0CALL de TEST >");
        };
        DxClusterFeeder::Pace p = quick();
        p.probeMs = 100;
        p.quietMs = 450;
        n.start(p);
        if (answers) {
            quietly(1200);
            CHECK(n.got.count("\r\n\r\n") > 0);
            CHECK(!n.everFailed() && n.connections == 1);
            // Its answer to a probe has no line end, and the next spot follows on the same line.
            n.peer->write("DX de W3LPL:     14025.0  DL1ABC       CW      1234Z\r\n");
            CHECK(spin([&] { return !spotOf(*n.store, "DL1ABC").isEmpty(); }));
        } else {
            CHECK(spin([&] { return n.feeder->failing(); }, 3000));
            CHECK(n.feeder->status().startsWith(QStringLiteral("Nothing more came from 127.0.0.1. Trying again at ")));
        }
    }
}

TEST(a_banner_that_mentions_a_callsign_is_not_a_prompt) {
    for (const char *prompt : {"login: ", "Please enter your call:", "Your callsign? ", "call >", "Enter your call sign: > ",
                               "login: \xff\xfb\x01"}) {   // and "I will echo"
        FakeNode n;
        n.onConnect = [prompt](TcpSocket *c) {
            c->write("Welcome. Log in with your callsign, not a nickname\r\nUse your own callsign");
            QTimer::singleShot(60, c, [c, prompt] { c->write(QByteArray("\r\n") + prompt); });
        };
        bool early = true;
        n.onData = [&](TcpSocket *c) { if (n.got == "N0CALL\r\n") c->write("Hello N0CALL\r\n"); };
        DxClusterFeeder::Pace p = quick();
        p.loginMs = 2000;   // the prompt is answered, not the wait for one
        n.start(p);
        quietly(40);
        early = n.got.isEmpty();
        CHECK(early);
        CHECK(spin([&] { return n.feeder->status() == kLoggedIn; }, 1000));
        CHECK(!n.everFailed() && n.connections == 1);
    }
}

TEST(a_banner_line_that_looks_like_a_prompt_does_not_make_the_real_one_a_refusal) {
    FakeNode n;
    n.onConnect = [](TcpSocket *c) {
        c->write("Log in with your call:\r\n");
        QTimer::singleShot(60, c, [c] { c->write("login: "); });
    };
    n.onData = [&n, in = false](TcpSocket *c) mutable {
        if (!in && n.got.count("N0CALL\r\n") == 1) { in = true; QTimer::singleShot(90, c, [c] { c->write("Hello N0CALL\r\n"); }); }
    };
    n.start(quick());
    CHECK(spin([&] { return n.feeder->status() == kLoggedIn; }));
    quietly(150);
    CHECK(!n.everFailed() && n.feeder->status() == kLoggedIn);
}

TEST(the_login_commands_go_once_unless_the_login_is_repeated) {
    // Its prompt comes after the commands went out; it reads them after the call it already has.
    for (const bool keptThem : {true, false}) {
        FakeNode n;
        bool asked = false;
        n.onData = [&](TcpSocket *c) {
            if (!asked && n.got.contains("set/name Test\r\n")) {
                asked = true;
                if (!keptThem) n.got.clear();
                c->write("login: ");
                if (keptThem) QTimer::singleShot(30, c, [c] { c->write("\r\nHello N0CALL\r\n"); });
            } else if (asked && !keptThem && n.got == "N0CALL\r\n") {
                c->write("Hello N0CALL\r\n");
            }
        };
        n.start(quick());
        CHECK(spin([&] { return asked && n.feeder->status() == kLoggedIn; }));
        quietly(1800);   // the commands go 1.5 s after the call
        CHECK(n.got.count("N0CALL\r\n") == 1);
        CHECK(n.got.count("set/name Test\r\n") == 1);
        CHECK(!n.everFailed() && n.connections == 1);
    }
}

TEST(only_a_session_that_lasted_starts_the_wait_again) {
    for (const bool lasts : {false, true}) {
        FakeNode n;
        n.onConnect = [](TcpSocket *c) { c->write("login: "); };
        n.onData = [&](TcpSocket *c) {
            if (n.got != "N0CALL\r\n") return;
            c->write("Hello N0CALL\r\nDX de W3LPL:     14025.0  DL1ABC       CW      1234Z\r\n");
            QTimer::singleShot(lasts ? 200 : 20, c, [c] { c->disconnectFromHost(); });
        };
        DxClusterFeeder::Pace p = quick();
        p.steadyMs = 120;
        QVector<int> waits;
        n.start(p);
        QObject::connect(n.feeder.get(), &DxClusterFeeder::statusChanged, n.feeder.get(), [&](const QString &s) {
            if (s.contains(QStringLiteral("Trying again at"))) waits << n.feeder->retryMs();
        });
        CHECK(spin([&] { return waits.size() >= 4; }));
        CHECK(waits.mid(0, 4) == (lasts ? QVector<int>{60, 60, 60, 60} : QVector<int>{60, 120, 200, 200}));
    }
}

// ---- What a node writes is not trusted ----------------------------------

TEST(a_frequency_that_is_none_is_no_spot_and_a_comment_is_kept_short) {
    FakeNode n;
    n.onConnect = [](TcpSocket *c) { c->write("login: "); };
    n.onData = [first = true](TcpSocket *c) mutable { if (first) c->write("Hello N0CALL\r\n"); first = false; };
    n.start(quick());
    CHECK(spin([&] { return n.feeder->status() == kLoggedIn; }));
    if (!n.peer) return;
    int i = 0;
    for (const char *khz : {"inf", "nan", "-14025.0", "0", "0.5", "1e300", "300000000"})
        n.peer->write("DX de W3LPL:  " + QByteArray(khz) + "  K" + QByteArray::number(i++) + "ABC  CW  1234Z\r\n");
    n.peer->write("DX de W3LPL:  10489540.0  DL0SAT  CW  1234Z\r\n");
    n.peer->write("DX de W3LPL:  136.5  DL0LF  CW " + QByteArray(500, 'x') + "  1234Z\r\n");
    CHECK(spin([&] { return !spotOf(*n.store, "DL0LF").isEmpty(); }));
    CHECK(n.store->allSpots().size() == 2);
    CHECK(spotOf(*n.store, "DL0SAT").value("freqHz").toDouble() == 10489540000.0);
    CHECK(spotOf(*n.store, "DL0LF").value("text").toString() == "CW " + QString(77, 'x') + "  de W3LPL");
}


TEST(only_a_call_is_taken_for_one) {
    FakeNode n;
    n.onConnect = [](TcpSocket *c) { c->write("login: "); };
    n.onData = [first = true](TcpSocket *c) mutable { if (first) c->write("Hello N0CALL\r\n"); first = false; };
    n.start(quick());
    CHECK(spin([&] { return n.feeder->status() == kLoggedIn; }));
    if (!n.peer) return;
    n.peer->write("DX de W3LPL:  14025.0  <b>K1ABC</b>  CW  1234Z\r\n"
                  "DX de W3LPL:  14025.0  K1ABC\x1b[31m  CW  1234Z\r\n"
                  "DX de W3LPL:  14025.0  K1ABC\xe9  CW  1234Z\r\n"
                  "DX de W3LPL:  14025.0  ABCDEFGHIJKLMNOPQ  CW  1234Z\r\n"
                  "DX de W3LPL:  14025.0  vp2e/dl1abc/p  CW\x07 up 1  1234Z\x07\x07\r\n");
    CHECK(spin([&] { return !n.store->allSpots().isEmpty(); }));
    quietly(100);
    CHECK(n.store->allSpots().size() == 1);
    CHECK(spotOf(*n.store, "VP2E/DL1ABC/P").value("text").toString() == QStringLiteral("CW up 1  de W3LPL"));
}

TEST(the_nodes_complaint_is_shown_as_one_short_plain_line) {
    const QString said = refusalOf("Sorry\x1b[31m\t\tnot\x07 allowed " + QByteArray(400, 'x') + "\r\n", true);
    CHECK(said.contains(QStringLiteral(": Sorry[31m not allowed xxx")));
    CHECK(said.size() < 180);
    for (const QChar c : said) CHECK(c.isPrint());
}

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    QCoreApplication::setOrganizationName("LyraTest-DxCluster");
    QCoreApplication::setApplicationName("LyraTest-DxCluster");
    QTemporaryDir tmp;
    if (!tmp.isValid()) return 2;
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, tmp.path());
    return runAll();
}

// Offline test for the MCP server over a real loopback socket
// (src/mcp/McpServer.h): initialize, tools/list, tools/call, notifications,
// keep-alive and pipelining, the Host / Origin / Content-Type / token
// refusals, the operator's switches and their persistence, and the guard's
// allow switch following the server.  A test tool registry stands in for the
// engine's tools; a fake port stands in for the radio.  Settings go to a
// temporary folder.
//   build: cmake --build build --target test_mcp_server
//   run:   build/test_mcp_server   (or ctest -R '^mcp_server$')
#include "mcp/McpServer.h"
#include "mcp/McpTxGuard.h"

#include <QCoreApplication>
#include <QElapsedTimer>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSettings>
#include <QTemporaryDir>

#include <arpa/inet.h>
#include <cerrno>
#include <cstdio>
#include <fcntl.h>
#include <memory>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

using namespace lyra::mcp;

static int g_failures = 0;

static void check(const char *name, bool ok, const QString &detail = QString())
{
    std::printf("  %-60s %s\n", name, ok ? "PASS" : "FAIL");
    if (ok) return;
    ++g_failures;
    if (!detail.isEmpty()) std::printf("    %s\n", qUtf8Printable(detail));
}

namespace {

struct FakePort : TxPort {
    Radio r;
    int unkeys = 0;
    FakePort()
    {
        r.streaming = true;
        r.consoleTxLive = true;
        r.mode = QStringLiteral("USB");
        r.drivePct = 10;
        r.tuneDrivePct = 10;
        r.cwDrivePct = 10;
        r.txHz = 7100000;
    }
    Radio radio() const override { return r; }
    void keyDown(TxKind, const QString &) override { r.mox = true; }
    void unkeyAll() override
    {
        ++unkeys;
        r.mox = false;
    }
    void releaseOwn(TxKind) override {}
};

struct Response {
    int status = 0;
    QByteArray head;
    QByteArray body;
    bool closed = false;
    QJsonObject json() const { return QJsonDocument::fromJson(body).object(); }
};

// A listening socket on 127.0.0.1, port chosen by the OS: plain BSD
// sockets, so the server under test is checked by code that is not its own.
struct Listener {
    int fd = -1;
    quint16 port = 0;
    Listener()
    {
        fd = ::socket(AF_INET, SOCK_STREAM, 0);
        sockaddr_in a{};
        a.sin_len = sizeof a;
        a.sin_family = AF_INET;
        a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        socklen_t l = sizeof a;
        if (::bind(fd, reinterpret_cast<sockaddr *>(&a), sizeof a) == 0 && ::listen(fd, 4) == 0
            && ::getsockname(fd, reinterpret_cast<sockaddr *>(&a), &l) == 0)
            port = ntohs(a.sin_port);
    }
    ~Listener() { if (fd >= 0) ::close(fd); }
};

quint16 freePort()
{
    return Listener().port;
}

// Reads whole responses from a socket, pumping the event loop so the server
// (same thread) can answer.  Plain non-blocking BSD socket.
class Client {
public:
    explicit Client(quint16 port, bool ipv6 = false)
    {
        int rc = -1;
        if (ipv6) {
            fd_ = ::socket(AF_INET6, SOCK_STREAM, 0);
            sockaddr_in6 a{};
            a.sin6_len = sizeof a;
            a.sin6_family = AF_INET6;
            a.sin6_port = htons(port);
            a.sin6_addr = in6addr_loopback;
            rc = ::connect(fd_, reinterpret_cast<sockaddr *>(&a), sizeof a);
        } else {
            fd_ = ::socket(AF_INET, SOCK_STREAM, 0);
            sockaddr_in a{};
            a.sin_len = sizeof a;
            a.sin_family = AF_INET;
            a.sin_port = htons(port);
            a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
            rc = ::connect(fd_, reinterpret_cast<sockaddr *>(&a), sizeof a);
        }
        const int one = 1;
        ::setsockopt(fd_, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
        // Blocking connect: a loopback listener completes the handshake in
        // the kernel, before the server (same thread) accepts.  Reads and
        // writes are non-blocking from here on.
        ::fcntl(fd_, F_SETFL, O_NONBLOCK);
        open_ = rc == 0;
        for (int i = 0; open_ && i < 5; ++i) QCoreApplication::processEvents(QEventLoop::AllEvents, 5);
    }
    ~Client() { if (fd_ >= 0) ::close(fd_); }
    bool connected() const { return open_; }
    void send(const QByteArray &raw)
    {
        qsizetype off = 0;
        QElapsedTimer t;
        t.start();
        while (open_ && off < raw.size() && t.elapsed() < 5000) {
            const ssize_t n = ::send(fd_, raw.constData() + off, size_t(raw.size() - off), 0);
            if (n > 0) { off += n; continue; }
            if (n < 0 && errno != EAGAIN) { open_ = false; break; }
            QCoreApplication::processEvents(QEventLoop::AllEvents, 5);
        }
    }
    Response read(int timeoutMs = 2000)
    {
        Response r;
        QElapsedTimer t;
        t.start();
        for (;;) {
            pull();
            const qsizetype end = buf_.indexOf("\r\n\r\n");
            if (end >= 0) {
                const QByteArray head = buf_.left(end);
                qsizetype len = 0;
                for (const QByteArray &line : head.split('\n')) {
                    const QByteArray l = line.trimmed().toLower();
                    if (l.startsWith("content-length:")) len = l.mid(15).trimmed().toLongLong();
                }
                if (buf_.size() >= end + 4 + len) {
                    r.head = head;
                    r.status = head.mid(9, 3).toInt();
                    r.body = buf_.mid(end + 4, len);
                    buf_.remove(0, end + 4 + len);
                    break;
                }
            }
            if (t.elapsed() > timeoutMs) break;
            QCoreApplication::processEvents(QEventLoop::AllEvents, 10);
        }
        // Give a closing server a moment.
        for (int i = 0; i < 10 && open_; ++i) {
            QCoreApplication::processEvents(QEventLoop::AllEvents, 5);
            pull();
        }
        r.closed = !open_;
        return r;
    }
    void waitClosed(int timeoutMs = 1000)
    {
        QElapsedTimer t;
        t.start();
        while (open_ && t.elapsed() < timeoutMs) {
            QCoreApplication::processEvents(QEventLoop::AllEvents, 10);
            pull();
        }
    }
    bool isClosed() { pull(); return !open_; }

private:
    // Whatever has arrived; EOF or an error marks the socket closed.
    void pull()
    {
        char chunk[65536];
        while (open_) {
            const ssize_t n = ::recv(fd_, chunk, sizeof chunk, 0);
            if (n > 0) { buf_.append(chunk, n); continue; }
            if (n == 0 || errno != EAGAIN) open_ = false;
            break;
        }
    }

    int fd_ = -1;
    bool open_ = false;
    QByteArray buf_;
};

QByteArray request(quint16 port, const QByteArray &body, const QByteArray &extra = QByteArray(),
                   const QByteArray &method = "POST", const QByteArray &path = "/mcp")
{
    QByteArray r = method + ' ' + path + " HTTP/1.1\r\nHost: 127.0.0.1:" + QByteArray::number(port) + "\r\n";
    if (!extra.contains("Content-Type")) r += "Content-Type: application/json\r\n";
    r += "Accept: application/json, text/event-stream\r\n";
    r += extra;
    r += "Content-Length: " + QByteArray::number(body.size()) + "\r\n\r\n" + body;
    return r;
}

QByteArray rpc(int id, const QString &method, const QJsonObject &params = {})
{
    QJsonObject m;
    m.insert(QStringLiteral("jsonrpc"), QStringLiteral("2.0"));
    m.insert(QStringLiteral("id"), id);
    m.insert(QStringLiteral("method"), method);
    if (!params.isEmpty()) m.insert(QStringLiteral("params"), params);
    return QJsonDocument(m).toJson(QJsonDocument::Compact);
}

QByteArray callTool(int id, const QString &name, const QJsonObject &args = {})
{
    QJsonObject p;
    p.insert(QStringLiteral("name"), name);
    p.insert(QStringLiteral("arguments"), args);
    return rpc(id, QStringLiteral("tools/call"), p);
}

QJsonObject toolData(const Response &r, bool *isError = nullptr)
{
    const QJsonObject res = r.json().value(QStringLiteral("result")).toObject();
    if (isError) *isError = res.value(QStringLiteral("isError")).toBool();
    return QJsonDocument::fromJson(res.value(QStringLiteral("content")).toArray().at(0).toObject()
                                       .value(QStringLiteral("text")).toString().toUtf8()).object();
}

void addTestTools(McpServer &server, int *reads, int *sets, QString *who)
{
    Tool whoTool;
    whoTool.name = QStringLiteral("who");
    whoTool.kind = ToolKind::Read;
    whoTool.handler = [&server, who](const QJsonObject &) {
        *who = server.currentClient();
        return ToolResult::ok({});
    };
    server.registry().add(whoTool);
    Tool echo;
    echo.name = QStringLiteral("get_state");
    echo.description = QStringLiteral("test");
    echo.kind = ToolKind::Read;
    echo.handler = [reads](const QJsonObject &) {
        ++*reads;
        return ToolResult::ok(QJsonObject{{QStringLiteral("running"), true}});
    };
    server.registry().add(echo);
    Tool set;
    set.name = QStringLiteral("set_frequency");
    set.kind = ToolKind::Control;
    set.inputSchema = schema::object({{QStringLiteral("hz"), schema::number(QStringLiteral("Hz"), 0, 6e9)}});
    set.handler = [sets](const QJsonObject &a) {
        ++*sets;
        return ToolResult::ok(a);
    };
    server.registry().add(set);
}

}  // namespace

int main(int argc, char **argv)
{
    QTemporaryDir tmp;
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QCoreApplication app(argc, argv);
    QCoreApplication::setOrganizationName(QStringLiteral("LyraTest"));
    QCoreApplication::setApplicationName(QStringLiteral("test_mcp_server"));

    const quint16 port = freePort();
    int reads = 0, sets = 0;

    std::printf("settings\n");
    {
        McpServer fresh;
        check("off by default", !fresh.enabled() && !fresh.isListening() && fresh.statusText() == QLatin1String("Off"));
        check("control on, transmit off by default", fresh.allowControl() && !fresh.allowTransmit());
        check("default port and limits", fresh.port() == McpServer::kDefaultPort && fresh.txMaxSeconds() == 30
                                             && fresh.txMaxDrivePct() == 25);
        fresh.setTxMaxSeconds(500);
        check("the time limit is at most 120 s", fresh.txMaxSeconds() == 120);
        fresh.setTxMaxSeconds(30);
        fresh.setTxMaxDrivePct(-5);
        check("the drive cap is at least 0", fresh.txMaxDrivePct() == 0);
        fresh.setTxMaxDrivePct(25);
        fresh.setPort(80);
        check("ports below 1024 are not taken", fresh.port() == 1024);
        fresh.setPort(port);
    }
    {
        McpServer again;
        check("the port is kept across launches", again.port() == port);
    }
    {
        // Another program holds the port: the status says why, and a new
        // port is tried at once.
        Listener squatter;
        McpServer taken;
        taken.setPort(squatter.port);
        taken.setEnabled(true);
        check("a taken port: not listening, and the status says so",
              !taken.isListening() && taken.statusText().startsWith(QLatin1String("Cannot listen")),
              taken.statusText());
        const quint16 other = freePort();
        taken.setPort(other);
        check("... a new port is tried at once", taken.isListening(), taken.statusText());
        taken.setEnabled(false);
        taken.setPort(port);
    }

    McpServer server;
    QString who = QStringLiteral("unset");
    addTestTools(server, &reads, &sets, &who);
    FakePort fp;
    TxGuard guard(&fp);
    server.setTxGuard(&guard);
    server.setServerVersion(QStringLiteral("1.2.3"));
    check("the guard is not allowed while the server is off", !guard.allowed());

    server.setEnabled(true);
    check("listening once enabled", server.isListening(), server.lastError());
    check("the status says where", server.statusText().contains(QStringLiteral("http://127.0.0.1:%1/mcp").arg(port)));

    std::printf("protocol over HTTP\n");
    {
        Client c(port);
        check("a client connects", c.connected());
        QJsonObject init;
        init.insert(QStringLiteral("protocolVersion"), QStringLiteral("2025-06-18"));
        init.insert(QStringLiteral("capabilities"), QJsonObject());
        init.insert(QStringLiteral("clientInfo"), QJsonObject{{QStringLiteral("name"), QStringLiteral("test-client")},
                                                               {QStringLiteral("version"), QStringLiteral("0.1")}});
        c.send(request(port, rpc(1, QStringLiteral("initialize"), init)));
        const Response r = c.read();
        check("initialize -> 200 JSON", r.status == 200 && r.head.contains("Content-Type: application/json"));
        const QJsonObject res = r.json().value(QStringLiteral("result")).toObject();
        check("serverInfo lyra 1.2.3",
              res.value(QStringLiteral("serverInfo")).toObject().value(QStringLiteral("version")).toString() == QLatin1String("1.2.3"));
        check("the instructions name the limits",
              res.value(QStringLiteral("instructions")).toString().contains(QLatin1String("30 s")));
        check("no session id is issued", !r.head.toLower().contains("mcp-session-id"));
        check("the client is named", server.lastClient() == QLatin1String("test-client"));

        c.send(request(port, R"({"jsonrpc":"2.0","method":"notifications/initialized"})"));
        const Response n = c.read();
        check("a notification -> 202 on the same connection", n.status == 202 && n.body.isEmpty() && !n.closed);

        c.send(request(port, rpc(2, QStringLiteral("tools/list")), "MCP-Protocol-Version: 2025-06-18\r\n"));
        const Response l = c.read();
        check("tools/list", l.status == 200
                                && l.json().value(QStringLiteral("result")).toObject().value(QStringLiteral("tools")).toArray().size() == 3);

        c.send(request(port, callTool(30, QStringLiteral("who"))));
        c.read();
        check("a tool sees the asking client's name", who == QLatin1String("test-client"), who);
        {
            Client other(port);
            other.send(request(port, callTool(31, QStringLiteral("who"))));
            other.read();
            check("... and a connection that never initialized is unnamed, not the last client's",
                  who.isEmpty() && server.lastClient() == QLatin1String("test-client"), who);
        }
        check("... and no name outside a request", server.currentClient().isEmpty());

        c.send(request(port, callTool(3, QStringLiteral("get_state"))));
        bool err = true;
        const QJsonObject d = toolData(c.read(), &err);
        check("a read tool runs", !err && d.value(QStringLiteral("running")).toBool() && reads == 1);

        // Two requests in one write: both answered, in order.
        c.send(request(port, callTool(4, QStringLiteral("set_frequency"), {{QStringLiteral("hz"), 7074000}}))
               + request(port, rpc(5, QStringLiteral("ping"))));
        const Response a = c.read();
        const Response b = c.read();
        check("pipelined requests answered in order",
              a.json().value(QStringLiteral("id")).toInt() == 4 && b.json().value(QStringLiteral("id")).toInt() == 5 && sets == 1);

        server.setAllowControl(false);
        c.send(request(port, callTool(6, QStringLiteral("set_frequency"), {{QStringLiteral("hz"), 7074000}})));
        const QJsonObject refused = toolData(c.read(), &err);
        check("control off refuses a control tool", err && refused.value(QStringLiteral("error")).toString() == QLatin1String("not_allowed")
                                                        && sets == 1);
        c.send(request(port, callTool(7, QStringLiteral("get_state"))));
        toolData(c.read(), &err);
        check("... but reads still work", !err && reads == 2);
        server.setAllowControl(true);

        c.send(request(port, rpc(8, QStringLiteral("ping")), "MCP-Protocol-Version: 1999-01-01\r\n"));
        check("an unsupported MCP-Protocol-Version -> 400", c.read().status == 400);

        c.send(request(port, "{oops"));
        const Response bad = c.read();
        check("bad JSON -> 400 -32700", bad.status == 400
                                            && bad.json().value(QStringLiteral("error")).toObject().value(QStringLiteral("code")).toInt() == -32700);

        c.send(request(port, rpc(9, QStringLiteral("ping")), "Connection: close\r\n"));
        const Response closing = c.read();
        c.waitClosed();
        check("Connection: close is honoured", closing.status == 200 && c.isClosed());
    }

    std::printf("the door\n");
    {
        Client c(port);
        QByteArray raw = request(port, rpc(1, QStringLiteral("ping")));
        raw.replace("Host: 127.0.0.1:" + QByteArray::number(port), "Host: evil.example:" + QByteArray::number(port));
        c.send(raw);
        const Response r = c.read();
        check("a DNS-rebinding Host -> 421, and closed", r.status == 421 && (r.closed || (c.waitClosed(), c.isClosed())));
    }
    {
        Client c(port);
        c.send(request(port, rpc(1, QStringLiteral("ping")), "Origin: https://evil.example\r\n"));
        check("a web page's Origin -> 403", c.read().status == 403);
    }
    {
        Client c(port);
        c.send(request(port, rpc(1, QStringLiteral("ping")), "Content-Type: text/plain\r\n"));
        check("text/plain -> 415", c.read().status == 415);
    }
    {
        Client c(port);
        c.send(request(port, QByteArray(), QByteArray(), "GET"));
        const Response r = c.read();
        check("GET -> 405, Allow: POST, kept alive", r.status == 405 && r.head.contains("Allow: POST") && !r.closed);
        c.send(request(port, rpc(2, QStringLiteral("ping")), QByteArray(), "POST", "/other"));
        check("another path -> 404", c.read().status == 404);
    }
    {
        Client c(port);
        c.send("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: 18\r\n"
               "Expect: 100-continue\r\n\r\n");
        const Response cont = c.read(500);
        check("Expect: 100-continue gets 100", cont.status == 100);
        c.send(R"({"jsonrpc":"2.0",})");
        const Response r = c.read();
        check("... then the answer", r.status == 400);
    }
    {
        server.setToken(QStringLiteral("abc123"));
        Client c(port);
        c.send(request(port, rpc(1, QStringLiteral("ping"))));
        const Response r = c.read();
        check("with a token set, none -> 401", r.status == 401 && r.head.contains("WWW-Authenticate"));
        Client c2(port);
        c2.send(request(port, rpc(2, QStringLiteral("ping")), "Authorization: Bearer abc123\r\n"));
        check("the right token -> 200", c2.read().status == 200);
        server.setToken(QString());
    }
    {
        Client c6(port, /*ipv6=*/true);
        if (c6.connected()) {
            QByteArray raw = request(port, rpc(1, QStringLiteral("ping")));
            raw.replace("Host: 127.0.0.1", "Host: [::1]");
            c6.send(raw);
            check("[::1] answers too", c6.read().status == 200);
        } else {
            std::printf("  (no IPv6 loopback here; [::1] not tested)\n");
        }
    }

    std::printf("tool switches\n");
    {
        int keys = 0;
        Tool mox;
        mox.name = QStringLiteral("set_mox");
        mox.kind = ToolKind::Transmit;
        mox.handler = [&guard, &keys](const QJsonObject &) {
            ++keys;
            guard.key(TxKind::Mox, 5, QString(), QStringLiteral("test"));
            return ToolResult::ok({});
        };
        server.registry().add(mox);
        Tool stopTool;
        stopTool.name = QStringLiteral("stop_transmit");
        stopTool.kind = ToolKind::Stop;
        stopTool.handler = [&guard](const QJsonObject &) {
            guard.stop(QStringLiteral("stop_transmit"), QString());
            return ToolResult::ok({});
        };
        server.registry().add(stopTool);

        check("every tool starts on", server.toolEnabled(QStringLiteral("set_frequency"))
                                          && server.toolEnabled(QStringLiteral("get_state"))
                                          && server.toolEnabled(QStringLiteral("set_mox"))
                                          && server.toolsOff().isEmpty());
        check("stop_transmit has no switch", !server.setToolEnabled(QStringLiteral("stop_transmit"), false)
                                                 && server.toolEnabled(QStringLiteral("stop_transmit")));
        check("an unknown tool has no switch", !server.setToolEnabled(QStringLiteral("nope"), false));

        Client c(port);
        bool err = false;
        const int setsBefore = sets;
        check("a control tool turns off", server.setToolEnabled(QStringLiteral("set_frequency"), false)
                                              && !server.toolEnabled(QStringLiteral("set_frequency")));
        c.send(request(port, callTool(40, QStringLiteral("set_frequency"), {{QStringLiteral("hz"), 7074000}})));
        QJsonObject d = toolData(c.read(), &err);
        check("... and a call to it is refused with tool_disabled",
              err && d.value(QStringLiteral("error")).toString() == QLatin1String("tool_disabled")
                  && d.value(QStringLiteral("message")).toString() == QLatin1String("turned off in Lyra's settings")
                  && sets == setsBefore,
              QString::fromUtf8(QJsonDocument(d).toJson(QJsonDocument::Compact)));
        c.send(request(port, rpc(41, QStringLiteral("tools/list"))));
        bool listed = false;
        for (const QJsonValue &v : c.read().json().value(QStringLiteral("result")).toObject()
                                       .value(QStringLiteral("tools")).toArray())
            listed |= v.toObject().value(QStringLiteral("name")).toString() == QLatin1String("set_frequency");
        check("... but it stays in tools/list", listed);
        check("... and toolsOff names it", server.toolsOff() == QStringList{QStringLiteral("set_frequency")});
        {
            McpServer reread;
            check("... kept across launches", !reread.toolEnabled(QStringLiteral("set_frequency"))
                                                  && reread.toolEnabled(QStringLiteral("get_state")));
        }

        server.setToolEnabled(QStringLiteral("set_frequency"), true);
        server.setAllowControl(false);
        c.send(request(port, callTool(42, QStringLiteral("set_frequency"), {{QStringLiteral("hz"), 7074000}})));
        d = toolData(c.read(), &err);
        check("tool on, group off: refused by the group switch",
              err && d.value(QStringLiteral("error")).toString() == QLatin1String("not_allowed") && sets == setsBefore);
        server.setAllowControl(true);
        c.send(request(port, callTool(43, QStringLiteral("set_frequency"), {{QStringLiteral("hz"), 7074000}})));
        toolData(c.read(), &err);
        check("both on: it runs", !err && sets == setsBefore + 1);

        server.setToolEnabled(QStringLiteral("get_state"), false);
        const int readsBefore = reads;
        c.send(request(port, callTool(44, QStringLiteral("get_state"))));
        d = toolData(c.read(), &err);
        check("a read tool turns off too", err && d.value(QStringLiteral("error")).toString() == QLatin1String("tool_disabled")
                                               && reads == readsBefore);
        server.setToolEnabled(QStringLiteral("get_state"), true);

        // Turning a transmit tool off refuses new calls but leaves its key-down.
        server.setAllowTransmit(true);
        c.send(request(port, callTool(45, QStringLiteral("set_mox"))));
        toolData(c.read(), &err);
        check("a transmit tool keys while both switches are on", !err && keys == 1 && guard.keyed());
        server.setToolEnabled(QStringLiteral("set_mox"), false);
        check("turning it off leaves the key-down running", guard.keyed() && fp.r.mox);
        c.send(request(port, callTool(46, QStringLiteral("set_mox"))));
        d = toolData(c.read(), &err);
        check("... and refuses its next call", err && d.value(QStringLiteral("error")).toString() == QLatin1String("tool_disabled")
                                                   && keys == 1);
        c.send(request(port, callTool(47, QStringLiteral("stop_transmit"))));
        toolData(c.read(), &err);
        check("... while stop_transmit still unkeys", !err && !guard.keyed() && !fp.r.mox);
        server.setToolEnabled(QStringLiteral("set_mox"), true);
        guard.rearm();
        QElapsedTimer cool;
        cool.start();
        while (cool.elapsed() < TxGuard::kCooldownMs + 100) QCoreApplication::processEvents(QEventLoop::AllEvents, 20);
        c.send(request(port, callTool(48, QStringLiteral("set_mox"))));
        toolData(c.read(), &err);
        check("on again, it keys", !err && keys == 2 && guard.keyed(), QString::fromUtf8(QJsonDocument(guard.status()).toJson(QJsonDocument::Compact)));
        server.setToolEnabled(QStringLiteral("set_mox"), false);
        server.setAllowTransmit(false);
        check("allow transmit off still unkeys at once, tool switch or not", !guard.keyed() && !fp.r.mox);
        server.setToolEnabled(QStringLiteral("set_mox"), true);
        guard.rearm();
        cool.restart();
        while (cool.elapsed() < TxGuard::kCooldownMs + 100) QCoreApplication::processEvents(QEventLoop::AllEvents, 20);
    }

    std::printf("transmit switches\n");
    {
        check("transmit not allowed by default", !guard.allowed());
        server.setAllowTransmit(true);
        check("allowing transmit reaches the guard", guard.allowed());
        guard.key(TxKind::Mox, 5, QString(), QStringLiteral("test"));
        check("the guard keys", guard.keyed() && fp.r.mox);
        server.stop();
        check("stopping the server ends the key-down", !guard.keyed() && !fp.r.mox && fp.unkeys >= 1);
        check("... and closes the port", !server.isListening());
        server.start();
        server.setEnabled(false);
        check("turning the server off disallows transmit", !guard.allowed());
        server.setEnabled(true);
        check("... and on again allows it", guard.allowed() && server.isListening());
        server.setTxMaxSeconds(12);
        server.setTxMaxDrivePct(5);
        check("the limits reach the guard", guard.limits().maxSeconds == 12 && guard.limits().maxDrivePct == 5);
        McpServer reread;
        check("the switches are kept across launches", reread.enabled() && reread.allowTransmit()
                                                          && reread.txMaxSeconds() == 12 && reread.txMaxDrivePct() == 5);
        server.setAllowTransmit(false);
        server.setEnabled(false);
        Client gone(port);
        check("off: nothing listens", !gone.connected());
    }

    std::printf("backups\n");
    {
        server.setToken(QStringLiteral("keep-me"));
        server.setAllowTransmit(true);
        server.setAllowControl(true);
        server.setTxMaxSeconds(30);
        server.setTxMaxDrivePct(25);
        server.setToolEnabled(QStringLiteral("set_frequency"), true);
        const QVariantMap r = server.restorableSettings();
        check("a backup gets every restorable setting, defaults included",
              r.value(QStringLiteral("mcp/tx_max_seconds")).toInt() == 30
                  && r.value(QStringLiteral("mcp/tx_max_drive_pct")).toInt() == 25
                  && r.value(QStringLiteral("mcp/allow_control")).toBool()
                  && r.value(QStringLiteral("mcp/port")).toInt() == int(server.port())
                  && r.value(QStringLiteral("mcp/tools/set_frequency")).toBool()
                  && r.contains(QStringLiteral("mcp/tools/get_state")),
              QStringList(r.keys()).join(QLatin1Char(' ')));
        check("... but no token, enabled, allow_transmit or stop_transmit switch",
              !r.contains(QStringLiteral("mcp/token")) && !r.contains(QStringLiteral("mcp/enabled"))
                  && !r.contains(QStringLiteral("mcp/allow_transmit"))
                  && !r.contains(QStringLiteral("mcp/tools/stop_transmit")));

        // What a restore writes: INI text values, one of them unreadable.
        const quint16 portBefore = server.port();
        {
            QSettings st;
            st.setValue(QStringLiteral("mcp/tx_max_seconds"), QStringLiteral("20"));
            st.setValue(QStringLiteral("mcp/tx_max_drive_pct"), QStringLiteral("40"));
            st.setValue(QStringLiteral("mcp/allow_control"), QStringLiteral("false"));
            st.setValue(QStringLiteral("mcp/tools/set_frequency"), QStringLiteral("false"));
            st.setValue(QStringLiteral("mcp/port"), QStringLiteral("not a port"));
            st.setValue(QStringLiteral("mcp/token"), QStringLiteral("restored-token"));
            st.setValue(QStringLiteral("mcp/allow_transmit"), false);
        }
        server.reloadRestorableSettings();
        check("a restore takes effect in the running server",
              server.txMaxSeconds() == 20 && server.txMaxDrivePct() == 40 && !server.allowControl()
                  && !server.toolEnabled(QStringLiteral("set_frequency"))
                  && guard.limits().maxSeconds == 20 && guard.limits().maxDrivePct == 40);
        check("... an unreadable port keeps the current one", server.port() == portBefore);
        check("... and the token and allow_transmit stay as they were",
              server.token() == QLatin1String("keep-me") && server.allowTransmit());
        server.setAllowControl(true);
        server.setToolEnabled(QStringLiteral("set_frequency"), true);
        server.setAllowTransmit(false);
        server.setToken(QString());
    }

    std::printf(g_failures ? "mcp_server: %d FAILED\n" : "mcp_server: all passed\n", g_failures);
    return g_failures ? 1 : 0;
}

// Lyra — MCP server: Lyra's tools for an MCP client (Claude Code, Claude
// Desktop, an agent) over the Streamable HTTP transport, at
// http://127.0.0.1:<port>/mcp.
//
// Off by default.  It listens on the loopback interface only and answers
// requests that name a loopback host (McpHttp.h admit()), so neither another
// machine nor a web page reaches it; an access token can be required too.
// Each POST carries JSON-RPC and is answered with JSON (no event stream, no
// sessions).
//
// The operator's switches, persisted under "mcp/" in QSettings:
//   enabled          listen at all (off)
//   port             47810
//   allow_control    Control tools may change settings (on)
//   allow_transmit   Transmit tools may key, through McpTxGuard (off)
//   token            required as "Authorization: Bearer <token>" when set
//   tx_max_seconds   the longest MCP key-down, 1 .. 120 (30)
//   tx_max_drive_pct the most drive MCP may key at, 0 .. 100 (25)
//   tools/<name>     one tool's own switch (on); every tool but stop_transmit
//                    has one.  A tool runs only while its switch and its
//                    group's (allow_control, allow_transmit) are on; a
//                    turned-off tool stays in tools/list and is refused with
//                    "tool_disabled".  Turning a transmit tool off refuses its
//                    new calls but leaves a running key-down to its limit.
//
// Every call is logged as "[mcp] ...", every key-down by the guard as
// "[mcp-tx] ...".  Built by EngineHost.  No Qt Widgets.  Main thread only.
//
// It handles one request per event-loop pass, so a client pipelining many
// cannot hold the main thread, and stops reading a connection while more
// than kMaxUnsentBytes of its answers wait to be sent.  A request must
// arrive whole within kRequestTimeoutMs of its first byte (else 408), a
// connection idle for kIdleCloseMs is closed, and one told to close that has
// not gone kCloseGraceMs later (its client is not reading) is aborted.

#pragma once

#include "mcp/McpHttp.h"
#include "mcp/McpProtocol.h"
#include "mcp/McpTool.h"

#include <QDateTime>
#include <QHash>
#include <QObject>
#include <QPointer>
#include <QSet>
#include <QString>
#include <QVariantMap>

#include <optional>

namespace lyra::net { class TcpServer; class TcpSocket; }
class QTimer;

namespace lyra::mcp {

class TxGuard;

class McpServer : public QObject {
    Q_OBJECT
public:
    static constexpr quint16 kDefaultPort = 47810;
    static constexpr int kMaxConnections = 16;
    static constexpr int kIdleCloseMs = 120 * 1000;
    static constexpr int kRequestTimeoutMs = 30 * 1000;
    static constexpr int kCloseGraceMs = 5 * 1000;
    static constexpr qint64 kMaxUnsentBytes = 8 * 1024 * 1024;

    explicit McpServer(QObject *parent = nullptr);
    ~McpServer() override;

    ToolRegistry &registry() { return registry_; }
    const ToolRegistry &registry() const { return registry_; }
    void setServerVersion(const QString &v);

    // The guard the transmit tools key through (not owned).  The server
    // passes it allow_transmit and the limits, and stops it when it stops.
    void setTxGuard(TxGuard *g);
    TxGuard *txGuard() const;

    bool enabled() const { return enabled_; }
    void setEnabled(bool on);            // starts or stops
    quint16 port() const { return port_; }
    void setPort(int p);                 // 1024 .. 65535; restarts when enabled
    bool allowControl() const { return allowControl_; }
    void setAllowControl(bool on);
    bool allowTransmit() const { return allowTransmit_; }
    void setAllowTransmit(bool on);
    QString token() const { return token_; }
    void setToken(const QString &t);
    int txMaxSeconds() const { return txMaxSeconds_; }
    void setTxMaxSeconds(int s);
    int txMaxDrivePct() const { return txMaxDrivePct_; }
    void setTxMaxDrivePct(int p);

    // Tool switches.  Every tool but stop_transmit (ToolKind::Stop) has one,
    // on by default.  toolEnabled is true for a tool with no switch and for a
    // name the registry does not hold.  setToolEnabled is false (and changes
    // nothing) for those.  Turning a transmit tool's switch off does not end
    // its key-down; allow_transmit off does.
    static bool hasToolSwitch(const Tool &t) { return t.kind != ToolKind::Stop; }
    bool toolEnabled(const QString &name) const;
    bool setToolEnabled(const QString &name, bool on);
    // The tools turned off, in registry order.
    QStringList toolsOff() const;
    // The refusal a call to t gets now, before its handler runs: its tool
    // switch ("tool_disabled"), then Allow control for a Control tool
    // ("not_allowed").  Allow transmit is the guard's to check.  nullopt when
    // it may run.
    std::optional<ToolResult> refusal(const Tool &t) const;
    // The message a turned-off tool is refused with.
    static QString toolDisabledMessage();

    // Backups.  Every setting a backup carries, keyed as QSettings files it
    // and at its current value, defaults included: port, allow_control, the
    // time limit, the drive cap and every tool switch.  Never the token,
    // enabled or allow_transmit (backup::isMachineSpecificKey).
    QVariantMap restorableSettings() const;
    // After a restore has written those keys: re-reads them and applies each
    // through its setter, so validation, logging and a port change's restart
    // happen as usual.  The token, enabled and allow_transmit stay as they
    // are, and so does a value that is missing or not a number.
    void reloadRestorableSettings();

    // Listens on 127.0.0.1:port (and [::1]:port when it can).  False (and
    // lastError) when 127.0.0.1 cannot be had.
    bool start();
    // Closes every connection and ends MCP's key-down, if any.
    void stop();
    bool isListening() const;
    QString lastError() const { return lastError_; }

    // "http://127.0.0.1:47810/mcp"
    QString endpoint() const;
    // One line for the settings card: off / listening / why not.
    QString statusText() const;
    // The last client that named itself at initialize (the console's badge).
    QString lastClient() const { return lastClient_; }
    // The name the client of the request being handled gave at initialize;
    // empty outside a request, or when that connection never initialized.
    QString currentClient() const { return current_ ? current_->name : QString(); }
    QDateTime lastRequestUtc() const { return lastRequestUtc_; }
    int connectionCount() const { return int(conns_.size()); }
    quint64 callCount() const { return calls_; }

    // What initialize tells the client: what the tools do and the rules.
    QString instructions() const;

signals:
    void statusChanged();

private:
    struct Conn {
        HttpParser parser;
        QByteArray buf;
        ClientInfo client;
        qint64 lastActiveMs = 0;      // the last bytes in or out
        qint64 requestStartMs = -1;   // the first byte of the request arriving; -1: none
        qint64 closingSinceMs = -1;   // told to close; -1: open
        bool passQueued = false;      // the next request waits for the next pass
        bool inRequest = false;       // a request of this connection is being handled
        bool waitingToSend = false;   // reading paused for kMaxUnsentBytes
    };

    void onNewConnection(lyra::net::TcpServer *server);
    void onReadyRead(lyra::net::TcpSocket *s);
    void onBytesWritten(lyra::net::TcpSocket *s);
    void onDisconnected(lyra::net::TcpSocket *s);
    // Reads and handles at most one request, and queues a pass for the next.
    void pump(lyra::net::TcpSocket *s, Conn *c);
    void queuePass(lyra::net::TcpSocket *s, Conn *c);
    // Closes once the answers are sent (sweepIdle aborts it if they never are).
    void closeConn(lyra::net::TcpSocket *s, Conn *c);
    void drop(lyra::net::TcpSocket *s);
    void sweepIdle();
    void answer(lyra::net::TcpSocket *s, int status, const QByteArray &contentType, const QByteArray &body,
                bool keepAlive, const HttpHeaders &extra = {});
    void handleRequest(lyra::net::TcpSocket *s, Conn *c, const HttpRequest &r);
    void logRefusal(int status, const QByteArray &why);
    void noteClient(const ClientInfo &client);
    void applyGuardSettings();
    void save(const char *key, const QVariant &v);
    void logState(const char *what) const;

    lyra::net::TcpServer *tcp_ = nullptr;    // 127.0.0.1
    lyra::net::TcpServer *tcp6_ = nullptr;   // [::1], best effort
    QTimer *sweep_ = nullptr;
    ToolRegistry registry_;
    Protocol protocol_;
    QPointer<TxGuard> guard_;
    QHash<lyra::net::TcpSocket *, Conn *> conns_;

    bool enabled_ = false;
    quint16 port_ = kDefaultPort;
    bool allowControl_ = true;
    bool allowTransmit_ = false;
    QString token_;
    int txMaxSeconds_ = 30;
    int txMaxDrivePct_ = 25;
    QSet<QString> toolsOff_;   // tool switches turned off, by tool name

    QString lastError_;
    QString lastClient_;
    const ClientInfo *current_ = nullptr;   // during handleRequest
    QDateTime lastRequestUtc_;
    quint64 calls_ = 0;
    qint64 lastRefusalLogMs_ = -100000;
};

}  // namespace lyra::mcp

// Lyra — DX-cluster telnet spot feeder.
//
// The third spot source: a raw telnet connection to an operator-chosen
// DX-cluster node (VE7CC / DXSpider / AR-Cluster …).  Logs in, then parses
// "DX de <spotter>: <freq> <dxcall> <comment> <time>" lines into the same
// source-agnostic SpotStore bus, tagged source="telnet".  Standalone — no
// SDRLogger+, no SpotHole.  Default OFF (opt-in).
//
// lyra::net::TcpSocket; non-blocking.  While enabled it keeps trying, with a
// longer wait after each failure, and says what failed and when it tries next.

#pragma once

#include <QByteArray>
#include <QElapsedTimer>
#include <QObject>
#include <QString>

namespace lyra::net { class TcpSocket; }
class QTimer;

namespace lyra::ui {

class Prefs;
class SpotStore;

class DxClusterFeeder : public QObject {
    Q_OBJECT
public:
    // How long it waits, in ms.  A test passes shorter ones.
    struct Pace {
        int connectMs = 15000;     // an attempt with no answer is given up
        int firstRetryMs = 20000;  // doubled after each failure...
        int lastRetryMs = 300000;  // ...up to this
        int steadyMs = 180000;     // a session this long starts the wait at its shortest again
        int loginMs = 3000;        // the call is sent this long after connecting if no prompt came,
                                   // and again this long after a late prompt it did not answer
        int loginLimitMs = 60000;  // the node must have answered the login by now
        // A quiet night is normal, so a node that says nothing is sent an empty
        // line this often: a dead link then fails by itself.
        int probeMs = 600000;
        int quietMs = 3600000;     // nothing for this long, probes and all: given up
    };
    DxClusterFeeder(SpotStore *store, Prefs *prefs, QObject *parent = nullptr);
    DxClusterFeeder(SpotStore *store, Prefs *prefs, QObject *parent, Pace pace);

    // --- settings (persisted "spots/telnet/...") ---
    bool    enabled() const       { return enabled_; }
    QString host() const          { return host_; }
    int     port() const          { return port_; }
    // Empty → fall back to MYCALL at connect.  A separate field (may be a
    // friend's login / a club call / a node-registered call), NOT a MYCALL alias.
    QString loginCall() const     { return loginCall_; }
    QString loginCommands() const { return loginCmds_; }
    void setEnabled(bool on);
    void setHost(const QString &h);
    void setPort(int p);
    void setLoginCall(const QString &c);
    void setLoginCommands(const QString &cmds);

    // Now, with the wait back at its shortest.
    Q_INVOKABLE void reconnectNow();

    // The last statusChanged() message ("" before the first).
    QString status() const { return status_; }
    // The last attempt failed; status() says why, until one works.
    bool failing() const { return !problem_.isEmpty(); }
    // The wait before the attempt that follows the last failure.
    int retryMs() const { return retryMs_; }

signals:
    void statusChanged(const QString &msg);   // connection / spot-count status

private:
    void openConnection();
    void closeConnection();
    void onConnected();
    void onReadyRead();
    void onError();
    void onClosed();
    void onNoAnswer();
    // Gives this attempt up: shows <why> and when the next one is.
    void fail(const QString &why);
    void setStatus(const QString &msg);
    QString loginRefused() const;
    void sendLogin();
    void awaitReply();
    void onLatePrompt();
    void onReplied();   // to the login, whatever it said
    void sendCommands();
    void onLoginLimit();
    void welcome();
    // The login is over: from the last data on, onQuiet() after each probeMs.
    void watchForQuiet();
    void onQuiet();
    void noteReply(const QString &line);
    void parseLine(const QString &line);
    QString effectiveCall() const;

    SpotStore   *store_  = nullptr;
    Prefs       *prefs_  = nullptr;
    lyra::net::TcpSocket *sock_ = nullptr;
    QTimer      *retry_  = nullptr;   // auto-reconnect while enabled
    QTimer      *loginTo_ = nullptr;  // send the call: no prompt seen, or a late one unanswered
    QTimer      *connectTo_ = nullptr; // gives up an attempt that gets no answer
    QTimer      *cmdsTo_ = nullptr;   // the login commands, a moment after the call
    QTimer      *loginLimit_ = nullptr; // gives up a node that never answers the login
    QTimer      *probe_ = nullptr;    // runs once logged in
    const Pace   pace_;
    QString      status_;
    QString      problem_;            // why the last attempt failed; "" once one works
    int          retryMs_ = 0;
    QElapsedTimer sinceLogin_;
    QElapsedTimer sinceData_;
    QString      complaint_;          // what the node said against the login
    QByteArray   buf_;
    bool         loginSent_ = false;
    bool         prompted_  = false;  // the node's prompt was answered: another is a refusal
    bool         cmdsSent_  = false;
    bool         replied_   = false;  // a line since the login that is no complaint
    bool         welcomed_  = false;  // taken as logged in
    int          spotCount_ = 0;

    bool    enabled_  = false;
    QString host_;
    int     port_     = 7300;
    QString loginCall_;
    QString loginCmds_;
};

} // namespace lyra::ui

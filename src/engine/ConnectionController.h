// Lyra — ConnectionController: every connect, disconnect and rig-switch path.
//
// Swift-only Phase 1 step 1a.2 (docs/architecture/swift_only_mapping.md,
// section 3).  Moved out of MainWindow: Start/Stop, the connect attempt, its
// "radio never answered" watchdog, the App Nap hold while streaming, the rig
// registry update on each discovery reply and the rig-switch transmit guard.
// The toolbar button, the status label and the "Restart now" prompt stay in
// MainWindow and follow this object's signals.
//
// Protocol 2 is dropped, so a connect never opens the P2 bridge.  Until
// MainWindow stops building that bridge (1a.5c) it is passed in through
// setP2Bridge(): a live P2 session still counts as running, Start still
// closes it, and a P1 connect closes it first (the two wire paths must never
// feed the receiver at the same time, P2RxBridge.h).
//
// Owned by EngineHost.  No Qt Widgets.  Main thread only.

#pragma once

#include <QObject>
#include <QString>

class QTimer;

namespace lyra::ipc { class HL2Discovery; class HL2Stream; }
namespace lyra::wire { class P2RxBridge; }

namespace lyra::engine {

class ConnectionController : public QObject {
    Q_OBJECT
public:
    ConnectionController(lyra::ipc::HL2Stream *stream,
                         lyra::ipc::HL2Discovery *discovery,
                         QObject *parent = nullptr);

    // MainWindow's P2 bridge, until 1a.5c.  May be null.
    void setP2Bridge(lyra::wire::P2RxBridge *p2);

    // Start/Stop: closes a live session, else connects the active rig's
    // radio (its last address, else the saved P1 radio of the same family).
    void onStartStop();

    // Opens the P1 stream at preferIp and arms the watchdog.  Does nothing
    // while the stream runs, while an attempt is being started, or before
    // the radio layer exists (create_rnet).  An empty preferIp reports
    // "No saved radio".
    void beginConnect(const QString &preferIp);

    // True if either wire path has a radio running (P1 stream or, until
    // 1a.5c, the P2 bridge).  TCI and CAT start/stop use this.
    bool radioRunning() const;

    // Whether a rig switch is safe now.  Fails closed: refuses while
    // transmitting and when the stream doesn't report its transmit state.
    // On refusal, *refusal (if given) says why.
    bool canSwitchRig(QString *refusal) const;

    // Makes rigId the rig Lyra loads at its next launch, after the same
    // guard.  Returns false, with *refusal set, if refused.  The caller asks
    // the operator first and relaunches if they chose "Restart now".
    bool switchRig(const QString &rigId, QString *refusal);

signals:
    // Text for the connect attempt's status label; failed marks a failure
    // (red) rather than an attempt in progress (amber).
    void attemptStatus(const QString &text, bool failed);
    // The watchdog fired: no radio answered within 8 s.  Replaces the Qt
    // warning dialog; the reason names the active rig when it has a label.
    void noRadioFound(const QString &reason);
    // Either wire path started or stopped.
    void runningChanged(bool running);

private:
    void updateState();
    void armWatchdog();
    void disarmWatchdog();

    lyra::ipc::HL2Stream *stream_;
    lyra::ipc::HL2Discovery *discovery_;
    lyra::wire::P2RxBridge *p2_ = nullptr;
    QTimer *watchdog_ = nullptr;
    bool connectInFlight_ = false;
};

} // namespace lyra::engine

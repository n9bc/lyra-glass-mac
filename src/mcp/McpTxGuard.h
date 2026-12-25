// Lyra — MCP transmit guard: every key-down an MCP client asks for is decided
// here, and every one it grants is watched until it ends.
//
// Before a key-down (set_mox, set_tune, set_two_tone, send_cw), all of:
//   - the operator allows MCP transmit (Settings, off by default), and has not
//     stopped MCP transmit since (a stop or a console press blocks it until
//     the operator re-arms);
//   - the console's TX switch is on (TxController::live, off at every launch);
//   - the radio streams, and nothing else is keyed or armed to key (MOX,
//     TUNE, 2-Tone, the noise generator, CW, PTT from any source);
//   - VOX is off (it would key on voice under MCP's key-down);
//   - no TX inhibit, SWR trip or TX lockout;
//   - the mode suits the tool (send_cw: CWL/CWU; set_mox: not CW; 2-Tone: an
//     SSB or data mode), and the band plan has no warning for where and how
//     it would transmit;
//   - the drive it would key at is at most MCP's drive cap (CW: at the power
//     it keys at, see Radio::cwDrivePct; 2-Tone: the band check covers its
//     tones as well as the TX filter);
//   - a second has passed since the last MCP key-down ended;
//   - send_cw: text the keyer can send, short enough to finish in time.
// A key-down is granted for at most the operator's limit (30 s by default,
// 120 s at most), counted from key-down: asking again for the same kind sets
// a new end, never past that limit.
//
// While keyed it unkeys at once when the time is up, the drive rises above
// the cap, the band plan objects (a frequency or mode change), the operator
// turns MCP transmit off, or the server stops.  It unkeys and blocks MCP
// transmit until the operator re-arms when the radio stops streaming, the
// console TX switch goes off, a protection acts (inhibit, SWR, lockout),
// VOX comes on, something else keys or arms, the transmitter drops without
// MCP asking (a console press, PTT, the TX timeout), or the operator presses
// Stop on the console's MCP badge.  When another source (a PTT, TCI, serial)
// keys MOX over MCP's key-down, it ends and blocks without unkeying that
// source: only what MCP armed (TUNE, 2-Tone, CW) is released.
//
// Unkeying is never gated.  stop() releases whatever is keyed, whoever keyed
// it.  Nothing here changes VOX.
// Every request, key-down and key-up is logged as "[mcp-tx] ...".
// The radio is reached through TxPort, so a test can fake it.  Main thread.

#pragma once

#include <QJsonObject>
#include <QList>
#include <QObject>
#include <QString>

#include <functional>
#include <optional>

class QTimer;

namespace lyra::mcp {

enum class TxKind { None, Mox, Tune, TwoTone, Cw };

// "mox", "tune", "two_tone", "cw"; "" for None.
QString txKindName(TxKind k);
// "MOX", "TUNE", "2-Tone", "CW".
QString txKindLabel(TxKind k);

class TxPort {
public:
    virtual ~TxPort() = default;

    struct Radio {
        bool streaming = false;       // the stream runs and data flows
        bool consoleTxLive = false;   // the console's TX switch
        bool mox = false;             // the transmitter is keyed (any source)
        bool tune = false;            // TUNE armed
        bool twoTone = false;         // 2-Tone armed
        bool noise = false;           // the noise test generator armed
        bool vox = false;             // VOX on (it keys on voice)
        bool cwKeying = false;        // the CW keyer is sending (HL2 QSK: MOX stays off;
                                      // a P2 rig's keyer raises MOX itself, as Manual)
        bool manualSource = true;     // the key now is the console's (PttSource::Manual)
        bool txInhibit = false;
        bool swrTripped = false;
        bool txLockout = false;       // a lockout (convert, a transverter, a held key) holds TX off
        QString txLockoutWhy;         // what the console says of it, where MCP says the same
        QString tuneLockoutWhy;       // the same for TUNE, which may be refused by itself
        bool cwFilter = false;        // CW would go through the wrong filter (split across filters)
        bool cwXit = false;           // and that only because of XIT
        bool cwDriveZero = false;     // CW at 0% drive on an HL2: refused, it would still send
        QString mode;                 // the transmit mode: "USB", "CWU" ...
        double drivePct = 0;          // what MOX, 2-Tone and CW key at, % of full drive
        double tuneDrivePct = 0;      // what TUNE keys at, % of full drive
        // CW's drive as the MOX/TUNE drive of the same power, which the cap
        // is held to: on the HL2 (Protocol 1) the keyed CW carrier skips the
        // IQ gain voice and TUNE go through, so CW at a drive runs hotter.
        double cwDrivePct = 0;
        int cwWpm = 20;               // the keyer's speed
        int cwWeight = 50;            // the keyer's weight, 10 .. 90 (50: neutral)
        double txHz = 0;              // where it transmits
        QString bandProblem;          // the band plan's warning for txHz and the mode; empty: none
        QString twoToneBandProblem;   // the same over the 2-Tone tones too (700 and 1900 Hz)
    };
    virtual Radio radio() const = 0;

    // Keys through the console's path: MOX, TUNE and 2-Tone as the console's
    // buttons press them, CW as text to the keyer.  Only called once every
    // check above has passed.
    virtual void keyDown(TxKind kind, const QString &cwText) = 0;
    // Releases every key (MOX, TUNE, 2-Tone) and aborts any CW.  Leaves VOX
    // as the operator set it (MCP never keys with VOX on).
    virtual void unkeyAll() = 0;
    // Another source (a PTT, TCI, serial) keyed MOX over MCP's key-down of
    // this kind: releases only what MCP armed (TUNE, 2-Tone, CW), never that
    // source's MOX.
    virtual void releaseOwn(TxKind kind) = 0;
};

struct TxLimits {
    int maxSeconds = 30;        // 1 .. 120
    double maxDrivePct = 25;    // 0 .. 100
};

class TxGuard : public QObject {
    Q_OBJECT
public:
    static constexpr int kMaxSecondsCeiling = 120;
    static constexpr int kConfirmMs = 1500;     // a key-down not seen by then ends
    static constexpr int kCooldownMs = 1000;    // between MCP key-downs
    static constexpr int kPollMs = 100;
    static constexpr int kMaxCwChars = 200;

    using Clock = std::function<qint64()>;      // monotonic ms

    explicit TxGuard(TxPort *port, QObject *parent = nullptr);
    ~TxGuard() override;

    void setClock(Clock c) { clock_ = std::move(c); }

    // The operator's "Allow MCP clients to transmit".  Off unkeys an MCP
    // key-down at once; turning it on also re-arms.
    void setAllowed(bool on);
    bool allowed() const { return allowed_; }
    void setLimits(const TxLimits &l);
    TxLimits limits() const { return limits_; }

    // A key-down for an MCP client.  seconds: how long from now (the limit if
    // left out); CW sends cwText and ends when it is sent.  Answers at once:
    // {"state": "requested" | "on_air", ...} or {"error": code, "message"}.
    QJsonObject key(TxKind kind, std::optional<int> seconds, const QString &cwText,
                    const QString &client);
    // set_* with on false, and stop_transmit: releases whatever is keyed,
    // whoever keyed it.  Never refused.
    QJsonObject stop(const QString &why, const QString &client);

    // The operator's Stop on the console's MCP badge: releases and blocks MCP
    // transmit until rearm().
    void operatorStop();
    // The operator lets MCP transmit again.
    void rearm();
    // A console press (MOX, TUN, 2-Tone, VOX, PTT) that is not MCP's own:
    // while MCP is keyed it releases and blocks.
    void consolePress(const QString &what);
    // True while the guard's own key-down or unkey runs (so the engine wiring
    // can tell MCP's presses from the operator's).
    bool inOwnPress() const { return inOwnPress_; }

    // Checks the radio now (the engine wiring calls it on TX signals; it also
    // runs every 100 ms while keyed).
    void poll();

    // Why key(kind ...) would be refused now: {"error", "message"} or {}.
    QJsonObject refusal(TxKind kind, const QString &cwText = QString()) const;
    // For get_transmit: the guard's state, limits, the last end and recent events.
    QJsonObject status() const;

    bool keyed() const { return phase_ != Phase::Idle; }
    bool onAir() const { return phase_ == Phase::OnAir; }
    TxKind kind() const { return kind_; }
    double secondsLeft() const;
    bool blocked() const { return blocked_; }
    QString blockReason() const { return blockReason_; }
    QString client() const { return client_; }

    // The units of Morse in text (dit 1, dah 3, gaps 1/3/7); -1 when a
    // character cannot be sent.  Seconds at wpm: units * 1.2 / wpm.
    static int morseUnits(const QString &text, QChar *bad = nullptr);

signals:
    void changed();

private:
    enum class Phase { Idle, Pending, OnAir };

    qint64 now() const;
    TxPort::Radio radio() const;
    bool keyedAs(TxKind k, const TxPort::Radio &r) const;
    bool keyedOther(TxKind k, const TxPort::Radio &r) const;
    static bool modeSuits(TxKind k, const QString &mode);
    // Ends MCP's key-down: unkeys (when unkey), records why, blocks when block.
    void end(const QString &why, bool block, bool unkey = true);
    void record(const QString &text);
    void setBlocked(const QString &why);

    TxPort *port_ = nullptr;
    QTimer *timer_ = nullptr;
    Clock clock_;
    bool allowed_ = false;
    TxLimits limits_;

    Phase phase_ = Phase::Idle;
    TxKind kind_ = TxKind::None;
    qint64 keyStartMs_ = 0;
    qint64 deadlineMs_ = 0;
    qint64 lastEndMs_ = -1000000;
    int grantedSeconds_ = 0;
    QString client_;
    QString cwText_;
    bool inOwnPress_ = false;
    bool blocked_ = false;
    QString blockReason_;
    QString lastEnd_;
    int keyDowns_ = 0;

    struct Event {
        QString utc;
        QString text;
    };
    QList<Event> events_;   // newest last, at most 20
};

}  // namespace lyra::mcp

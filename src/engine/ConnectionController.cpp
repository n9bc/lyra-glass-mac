// Lyra — ConnectionController (see ConnectionController.h).

#include "engine/ConnectionController.h"

#include "hl2_discovery.h"
#include "hl2_stream.h"
#include "platform/app_activity.h"
#include "rig/RadioCapabilities.h"
#include "rig/RigRegistry.h"
#include "wire/P2RxBridge.h"
#include "wire/RadioNet.h"   // prn — refuse Start until create_rnet

#include <QDebug>
#include <QTimer>
#include <QVariant>

namespace lyra::engine {

ConnectionController::ConnectionController(lyra::ipc::HL2Stream *stream,
                                           lyra::ipc::HL2Discovery *discovery,
                                           QObject *parent)
    : QObject(parent), stream_(stream), discovery_(discovery)
{
    // Rig identity: every discovery reply finds-or-creates the per-MAC
    // RigRegistry entry (family from protocol + board name) and
    // refreshes lastIp — MAC is the stable identity, so DHCP moves
    // update, never fork, a rig.  Model/antenna/audio-route defaults
    // are seeded lazily on first P2 open (P2RxBridge::open), not here.
    if (discovery_) {
        connect(discovery_, &lyra::ipc::HL2Discovery::radioFound, this,
                [](const QString &ip, const QString &mac,
                   const QString &board, int, int, bool, int,
                   int protocol) {
                    lyra::rig::registry::ensureRig(
                        mac,
                        lyra::rig::registry::familyForDiscovery(protocol, board),
                        QString(), ip);
                });
    }

    // The App Nap hold and the watchdog follow the stream's state.
    if (stream_) {
        connect(stream_, &lyra::ipc::HL2Stream::runningChanged,
                this, &ConnectionController::updateState);
    }
    updateState();
}

void ConnectionController::setP2Bridge(lyra::wire::P2RxBridge *p2)
{
    if (p2_ == p2)
        return;
    if (p2_)
        disconnect(p2_, nullptr, this, nullptr);
    p2_ = p2;
    if (p2_) {
        connect(p2_, &lyra::wire::P2RxBridge::runningChanged,
                this, &ConnectionController::updateState);
    }
    updateState();
}

bool ConnectionController::radioRunning() const
{
    return (stream_ && stream_->isRunning()) || (p2_ && p2_->isRunning());
}

void ConnectionController::onStartStop()
{
    if (!stream_)
        return;
    // A P2 (Saturn) session counts as "running" for Start/Stop too —
    // otherwise the button (which only checked the P1 stream) showed
    // "Start" while connected, and pressing it fell through to
    // beginConnect(), which closed the P2 session only to reopen it
    // (or a P1 radio) instead of actually stopping.
    if (p2_ && p2_->isRunning()) {
        p2_->close();
        return;
    }
    if (stream_->isRunning()) {
        stream_->close();
        return;
    }
    // Stopped → connect.  Prefer the ACTIVE rig's lastIp (family-matched).
    // lastRadio is discovery's most recent reply — with Brick2 powered it
    // is often the Brick, which then got opened as P1 and locked the HL2.
    QString ip;
    const auto rp = lyra::rig::registry::rig(
        lyra::rig::registry::activeRigId());
    if (!rp.lastIp.isEmpty())
        ip = rp.lastIp;
    if (discovery_) {
        if (ip.isEmpty()) {
            const auto saved = discovery_->savedRadio();
            const QString sip =
                saved.value(QStringLiteral("ip")).toString();
            const int proto =
                saved.value(QStringLiteral("protocol"), 1).toInt();
            const int want =
                lyra::rig::capabilitiesFor(rp.family).protocol;
            if (!sip.isEmpty() && (want == 0 || proto == want))
                ip = sip;
        }
    }
    beginConnect(ip);
}

void ConnectionController::beginConnect(const QString &preferIp)
{
    if (!stream_ || stream_->isRunning() || connectInFlight_) return;
    // FFTW / WDSP init calls create_rnet() after ensureWisdom(). A TCI
    // START (or lastRadio) during that nested loop used to open() with
    // prn still null.
    if (!lyra::wire::prn) {
        qWarning("[wire] beginConnect: radio layer not ready yet");
        return;
    }
    // Protocol 2 is dropped, and a P2 radio must never be opened as a P1
    // stream (a Brick opened as P1 locked the HL2 it shared the LAN with),
    // so a P2 active rig does not connect.
    {
        const auto rp = lyra::rig::registry::rig(
            lyra::rig::registry::activeRigId());
        if (rp.isValid() && lyra::rig::capabilitiesFor(rp.family).protocol == 2) {
            qWarning("[wire] beginConnect: active rig %s is Protocol 2, which "
                     "is not supported — not connecting",
                     qPrintable(rp.label.isEmpty() ? rp.rigId : rp.label));
            emit attemptStatus(tr("This rig uses Protocol 2, which Lyra no "
                                  "longer supports"), true);
            return;
        }
    }
    connectInFlight_ = true;
    // Arm the "radio never answered" watchdog for this attempt. It's cancelled
    // by updateState() the moment either wire path reports running, or by a
    // manual Stop; on timeout it reports that the radio wasn't found.
    armWatchdog();
    // Start pressed while a Saturn (P2) session is live: the operator
    // is switching radios.  Close the P2 bridge FIRST — the two wire
    // paths share the router-0 → feedIq seam and must never feed it
    // concurrently (single-feeder-thread contract, P2RxBridge.h).
    if (p2_ && p2_->isRunning()) p2_->close();

    // The chosen radio is an IP, not a LAN sweep.  Scanning stays in
    // Settings → Hardware → Scan (and the console's connect sweep); Start
    // opens the saved HL2 address and does not keep discovering.
    if (preferIp.isEmpty()) {
        emit attemptStatus(tr("No saved radio — Scan in Settings"), true);
        disarmWatchdog();
        connectInFlight_ = false;
        return;
    }
    // Leaving Disconnected — show the connect attempt in amber (not the
    // resting red); once the stream is up the running state flips it green.
    emit attemptStatus(tr("Connecting to %1…").arg(preferIp), false);
    stream_->open(preferIp);
    connectInFlight_ = false;
}

bool ConnectionController::canSwitchRig(QString *refusal) const
{
    // Mid-TX guard — never yank the config or restart while keyed.
    //
    // Read the transmit state through the meta-object rather than casting
    // to a concrete stream class.  The rig registry now admits families
    // whose stream is not HL2Stream, and a cast-based guard FAILS OPEN on
    // every one of them: the cast returns null, the check is skipped, and
    // the switch (and its restart) is permitted mid-transmit.  A TX safety
    // interlock must fail CLOSED — if we cannot read a transmit state, we
    // refuse rather than assume the radio is receiving.
    //
    // txDisplayActive is (moxActive || cwKeyingActive), so this is exactly
    // the condition the cast-based guard tested.
    if (stream_) {
        const QVariant tx = stream_->property("txDisplayActive");
        if (!tx.isValid()) {
            if (refusal)
                *refusal = tr("Can't switch rigs — this radio doesn't report its "
                              "transmit state, so Lyra can't confirm it's safe to "
                              "restart.");
            return false;
        }
        if (tx.toBool()) {
            if (refusal)
                *refusal = tr("Can't switch rigs while transmitting — unkey first.");
            return false;
        }
    }
    return true;
}

bool ConnectionController::switchRig(const QString &rigId, QString *refusal)
{
    // Checked again here, not only before the prompt: the operator may have
    // keyed while it was open.
    if (!canSwitchRig(refusal))
        return false;
    lyra::rig::registry::setActiveRigId(rigId);
    return true;
}

void ConnectionController::armWatchdog()
{
    if (!watchdog_) {
        watchdog_ = new QTimer(this);
        watchdog_->setSingleShot(true);
        connect(watchdog_, &QTimer::timeout, this, [this]() {
            if (radioRunning()) return;  // connected before the timer fired
            // Name the active rig if we can — else a general "the radio".
            const auto rp = lyra::rig::registry::rig(
                lyra::rig::registry::activeRigId());
            const QString who = (rp.isValid() && !rp.label.isEmpty())
                ? rp.label : tr("the radio");
            const QString reason =
                tr("Lyra didn't get a response from %1.\n\n"
                   "Check that the radio is powered on, its network cable is "
                   "connected, and it's on the same network as this computer — "
                   "then press Start to try again.").arg(who);
            qWarning("[connect] no radio found: no response from %s within 8 s",
                     qPrintable(who));
            emit attemptStatus(tr("No radio found"), true);
            emit noRadioFound(reason);
        });
    }
    watchdog_->start(8000);  // ~8 s — a radio that is on answers in ~1-3 s
}

void ConnectionController::disarmWatchdog()
{
    if (watchdog_) watchdog_->stop();
}

void ConnectionController::updateState()
{
    const bool running = radioRunning();
    // A live connection (either wire path) cancels the watchdog.
    if (running) disarmWatchdog();
    // The only App Nap / idle-sleep hold: on while either path streams.
    lyra::platform::setStreamingActivity(running);
    // The local TX badge is never suppressed: the remote desk link that
    // suppressed it is dropped (mapping D5).
    if (stream_)
        stream_->setSuppressLocalTxBadge(false);
    emit runningChanged(running);
}

} // namespace lyra::engine

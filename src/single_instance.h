// Lyra — single-instance guard (header-only; included by src/main.cpp).
//
// Why this exists: Lyra had no single-instance guard, so a second launch
// would happily start a colliding copy — the two fight over the HL2 socket,
// the audio device, and (the operator-visible symptom) the TCI listen port
// 40001, which the first instance already owns → "port in use".  This guard
// makes a second launch RAISE the already-running window and exit, instead
// of starting a second radio.
//
// Forward-compatible with deliberate two-instance operation (two radios, two
// configs — a planned feature): the lock is keyed on an `instanceId`
// (default "default").  Two future config profiles would each carry a
// distinct id, so each gets exactly one instance, while the guard still
// blocks an *accidental* duplicate of the same profile.  A `--new-instance`
// command-line flag bypasses the guard entirely as an explicit escape hatch
// (deliberate second copy for testing) — the ONLY caveat being that today a
// bypassed second copy still shares the default TCI port / radio config, so
// it is a power-user hatch, not the finished two-radio path.
//
// Mechanism: a QSharedMemory segment is the cross-process lock; a Unix
// domain socket named after the same key, in the per-user temp folder, is
// the "raise me" channel (it was a QLocalServer, which is the same thing on
// macOS, until Qt Network left the build).  On Windows the shared-memory
// segment is refcounted by the OS and released even on a hard crash, so no
// stale lock survives a crashed primary.
#pragma once

#include <QDir>
#include <QElapsedTimer>
#include <QObject>
#include <QSharedMemory>
#include <QSocketNotifier>
#include <QString>
#include <QThread>

#include <fcntl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#include <cstring>
#include <functional>
#include <optional>

#ifdef _WIN32
#  ifndef WIN32_LEAN_AND_MEAN
#    define WIN32_LEAN_AND_MEAN
#  endif
#  include <windows.h>
#endif

namespace lyra::ui {

// Key namespace: distinct from any other app's, and NOT sharing the QSettings
// scope name, so it can never collide with an unrelated Qt app's guard.
inline QString singleInstanceKey(const QString &instanceId) {
    return QStringLiteral("LyraSDR-cpp-single-instance-") + instanceId;
}

// The raise channel's socket address: <temp folder>/<key>.  nullopt when the
// path would not fit in sun_path.
inline std::optional<sockaddr_un> singleInstanceSocketAddr(const QString &serverName) {
    const QByteArray path =
        QDir(QDir::tempPath()).filePath(serverName).toLocal8Bit();
    sockaddr_un a{};
    if (path.size() >= qsizetype(sizeof a.sun_path)) return std::nullopt;
    a.sun_len = sizeof a;
    a.sun_family = AF_UNIX;
    std::memcpy(a.sun_path, path.constData(), size_t(path.size()));
    return a;
}

// Returns true  → THIS process is the primary; caller CONTINUES startup.
// Returns false → another Lyra already holds this instanceId; this call has
//                 already pinged it to raise its window and the caller MUST
//                 exit immediately (`return 0` from main), touching nothing
//                 else (no settings, no radio, no ports).
//
// On the primary path the QSharedMemory lock is intentionally leaked — it
// holds the lock for the process lifetime and the OS frees it at exit.
// `serverNameOut` receives the raise-channel name the primary should listen
// on (see startSingleInstanceServer); it is cleared when the guard is
// bypassed (--new-instance) so the caller starts no server.
inline bool acquireSingleInstance(int argc, char **argv,
                                  const QString &instanceId,
                                  QString *serverNameOut) {
    // Escape hatch: an explicit second copy (deliberate, e.g. testing).
    // --await-primary: a DELIBERATE restart of the SAME config (e.g. the
    // rig-switch "Restart now" flow) relaunches itself while the outgoing
    // instance is still tearing down and therefore still holds the lock.
    // A plain launch would see AlreadyExists, ping the dying primary, and
    // exit — so the restart silently never happens.  With this flag the new
    // process instead WAITS for the outgoing one to exit (which OS-refcount-
    // releases the segment) and then takes over as primary — one radio, no
    // TCI-port collision (the old instance frees its ports during teardown,
    // before process exit, i.e. before the lock frees).
    bool awaitPrimary = false;
    for (int i = 1; i < argc; ++i) {
        const QString a = QString::fromLocal8Bit(argv[i]);
        if (a == QStringLiteral("--new-instance")) {
            if (serverNameOut) serverNameOut->clear();
            return true;
        }
        if (a == QStringLiteral("--await-primary"))
            awaitPrimary = true;
    }

    const QString key = singleInstanceKey(instanceId);
    if (serverNameOut) *serverNameOut = key;

    // create() succeeds for exactly the first process; a second process's
    // create() fails with AlreadyExists → it is the duplicate.  Any OTHER
    // create() failure (permissions, kernel object limit, …) must NOT lock
    // the operator out — fall through and run as primary in that case.
    //
    // Under --await-primary, an AlreadyExists means "the instance I am
    // replacing hasn't finished exiting yet": poll until the segment frees
    // (or a safety deadline elapses, well past the outgoing instance's ~10 s
    // teardown watchdog), then take over as primary.
    QElapsedTimer awaitTimer;
    awaitTimer.start();
    constexpr qint64 kAwaitDeadlineMs = 20000;
    for (;;) {
        auto *lock = new QSharedMemory(key);
        if (lock->create(1)) {
            return true;   // primary — leak `lock` to hold the guard for our life
        }
        if (lock->error() != QSharedMemory::AlreadyExists) {
            return true;   // not a real duplicate — start anyway (never lock out)
        }
        delete lock;
        if (awaitPrimary && awaitTimer.elapsed() < kAwaitDeadlineMs) {
            QThread::msleep(150);   // outgoing instance still holds the lock
            continue;
        }
        break;   // genuine duplicate (or the await deadline elapsed)
    }

    // Duplicate launch: ping the primary to bring its window forward, then
    // tell the caller to exit.  A Unix-socket connect answers at once (or is
    // refused at once), so no event loop is needed.
    //
    // If the lock exists but the raise pipe does not answer, this is NOT a
    // live primary — typical cases: a leftover lock from a Run-as-admin
    // copy the standard user cannot talk to, or a TX-zombie process with
    // no UI.  Exiting silently looks like "Lyra only launches as
    // Administrator".  Start anyway.
    const auto addr = singleInstanceSocketAddr(key);
    const int fd = addr ? ::socket(AF_UNIX, SOCK_STREAM, 0) : -1;
    const bool answered =
        fd >= 0 && ::connect(fd, reinterpret_cast<const sockaddr *>(&*addr), sizeof *addr) == 0;
    if (answered) {
        static const char kRaise[] = "raise";
        (void)::write(fd, kRaise, sizeof kRaise - 1);
    }
    if (fd >= 0) ::close(fd);
    if (answered) {
#ifdef _WIN32
        MessageBoxW(nullptr,
                    L"Lyra is already running. That window has been brought "
                    L"to the front.\n\nIf you do not see it, check the taskbar "
                    L"or Task Manager for lyra.exe (including a leftover "
                    L"copy started as Administrator).",
                    L"Lyra",
                    MB_OK | MB_ICONINFORMATION | MB_SETFOREGROUND);
#endif
        return false;
    }
    return true;
}

// Primary-side: listen for future launches' "raise" pings and run `onRaise`
// (bring the window to the front) for each.  Call once, after the main window
// exists.  A stale socket file from a crashed primary is cleared first.
// Returns the listening notifier (owned by `parent`), or nullptr when the
// guard was bypassed or the socket could not be made.
inline QSocketNotifier *startSingleInstanceServer(const QString &serverName,
                                                  QObject *parent,
                                                  std::function<void()> onRaise) {
    if (serverName.isEmpty()) return nullptr;   // guard was bypassed
    const auto addr = singleInstanceSocketAddr(serverName);
    if (!addr) return nullptr;
    ::unlink(addr->sun_path);                   // clear any crash-stale socket
    const int fd = ::socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return nullptr;
    if (::bind(fd, reinterpret_cast<const sockaddr *>(&*addr), sizeof *addr) != 0
        || ::listen(fd, 4) != 0) {
        ::close(fd);
        return nullptr;
    }
    ::fcntl(fd, F_SETFL, ::fcntl(fd, F_GETFL) | O_NONBLOCK);
    ::fcntl(fd, F_SETFD, FD_CLOEXEC);
    auto *notifier = new QSocketNotifier(fd, QSocketNotifier::Read, parent);
    // Raise on connect; the "raise" payload is not waited for.  The socket
    // file stays until the next primary unlinks it.
    QObject::connect(notifier, &QSocketNotifier::activated, notifier, [fd, onRaise]() {
        for (;;) {
            const int c = ::accept(fd, nullptr, nullptr);
            if (c < 0) break;
            ::close(c);
            if (onRaise) onRaise();
        }
    });
    return notifier;
}

}  // namespace lyra::ui

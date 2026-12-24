import Foundation

/// Keeps the log, its settings and its upload timers with one app at a time: Lyra Mac Edition and Lyra Glass
/// share them. The system drops the lock when the app quits or crashes, so it is never left behind.
enum LogLock {
    struct Taken: LocalizedError {
        var errorDescription: String? { "The logbook is open in another copy of Lyra. Quit that one, then open this one again." }
    }

    /// Held until the app ends, or until the returned descriptor is closed (tests).
    @discardableResult static func take(_ root: URL) throws -> Int32 {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fd = open(root.appending(path: "in-use.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            throw code == EWOULDBLOCK ? Taken() : POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return fd
    }
}

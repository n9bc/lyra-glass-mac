import Foundation

/// Files that hold the log (backups, safety copies, the live ADIF copy) are for the operator only:
/// such a folder may be on an external drive or under /Users/Shared, where the default umask would
/// let every account read them.
enum PrivateFile {
    static let fileMode: Int16 = 0o600
    static let folderMode: Int16 = 0o700

    /// Creates the folder, and any missing parents, for the operator only. A folder that already
    /// exists is left as it is: it may be one the operator chose and shares on purpose.
    static func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: folderMode])
    }

    /// A new folder beside `folder`'s contents that only the operator can enter, for a program
    /// that creates its own file with the default mode (SQLite's VACUUM INTO): nobody else can reach
    /// the file inside while it is written. The caller removes the folder.
    static func makeWorkFolder(in folder: URL) throws -> URL {
        let work = folder.appending(path: ".\(UUID().uuidString).partial", directoryHint: .isDirectory)
        guard mkdir(work.path, mode_t(folderMode)) == 0 else { throw posixError(work) }
        var info = stat()
        guard lstat(work.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else {
            rmdir(work.path)
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: work.path,
                NSLocalizedDescriptionKey: "a folder private to this account could not be made in \(folder.path)"])
        }
        return work
    }

    /// Makes a finished file private, then renames it over `url` in one step.
    static func moveIntoPlace(_ file: URL, _ url: URL) throws {
        guard chmod(file.path, mode_t(fileMode)) == 0 else { throw posixError(file) }
        guard rename(file.path, url.path) == 0 else { throw posixError(url) }
    }

    /// Writes beside the file for the operator only, then renames it into place, so the file under
    /// its name is never half-written and never readable by others, even for a moment.
    static func write(_ data: Data, to url: URL) throws {
        let partial = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).partial")
        let fd = try openPrivate(partial)
        do {
            defer { close(fd) }
            try data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let n = Foundation.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                    if n < 0 { if errno == EINTR { continue }; throw posixError(partial) }
                    offset += n
                }
            }
            guard fsync(fd) == 0 else { throw posixError(partial) }
        } catch {
            unlink(partial.path)
            throw error
        }
        guard rename(partial.path, url.path) == 0 else {
            let error = posixError(url)
            unlink(partial.path)
            throw error
        }
    }

    /// A new file, never one already there or a link, whose mode is checked on the open descriptor.
    private static func openPrivate(_ url: URL) throws -> Int32 {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(fileMode))
        guard fd >= 0 else { throw posixError(url) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & 0o077 == 0 else {
            close(fd)
            unlink(url.path)
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path,
                NSLocalizedDescriptionKey: "\(url.lastPathComponent) could not be made private to this account"])
        }
        return fd
    }

    private static func posixError(_ url: URL) -> Error {
        let code = POSIXErrorCode(rawValue: errno) ?? .EIO
        return CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path, NSUnderlyingErrorKey: POSIXError(code)])
    }
}

import Foundation

/// Where the logger keeps its files.
struct LoggerPaths: Sendable {
    var root: URL

    /// ~/Library/Application Support/Lyra/Logger
    static let standard = LoggerPaths(root: URL.applicationSupportDirectory.appending(path: "Lyra/Logger", directoryHint: .isDirectory))

    var log: URL { root.appending(path: "log.sqlite") }
    var settings: URL { root.appending(path: "settings.json") }
    var backups: URL { root.appending(path: "Backups", directoryHint: .isDirectory) }
    var adifMonitor: URL { root.appending(path: "adif-monitor.json") }
    /// NASA's map tiles, which can always be fetched again.
    var earth: URL { root.appending(path: "Earth", directoryHint: .isDirectory) }
    var reference: URL { root.appending(path: "Reference", directoryHint: .isDirectory) }
}

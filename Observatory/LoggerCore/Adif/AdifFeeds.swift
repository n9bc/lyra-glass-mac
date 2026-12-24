import Foundation

/// New contacts that another program's log brought in.
struct AdifFeedResult: Equatable, Sendable {
    /// The file's name, or "UDP".
    var source: String
    var imported: Int
    var duplicates: Int
}

/// Follows the log files other programs write (VarAC, MSHV, JTDX) and adds what is appended.
actor AdifFileMonitor {
    private let importer: AdifImporter
    /// Remembers how far each file was read, across launches.
    private let state: URL?
    private var offsets: [String: Int]
    private(set) var problem: String?

    init(importer: AdifImporter, state: URL?) {
        self.importer = importer
        self.state = state
        offsets = state.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
    }

    func offset(of file: String) -> Int { offsets[file] ?? 0 }

    /// Reads what was added to each file since the last look.
    func check(_ files: [String]) async -> [AdifFeedResult] {
        var results: [AdifFeedResult] = []
        problem = nil
        for file in files.compactMap(\.nonBlank) {
            do {
                guard let new = try Self.appended(to: file, since: offset(of: file)) else { continue }
                // Its own uploads have not happened: these are new contacts, not a copy of QRZ's log.
                let report = try await importer.run(new.data, options: .init(justMade: true))
                guard report.failed == report.unusable else {
                    // Not saved, so read it again next time.
                    problem = report.errors.last
                    continue
                }
                offsets[file] = new.end
                save()
                if report.imported + report.duplicates > 0 {
                    results.append(.init(source: URL(filePath: file).lastPathComponent, imported: report.imported, duplicates: report.duplicates))
                }
            } catch { problem = "\(URL(filePath: file).lastPathComponent): \(error.localizedDescription)" }
        }
        return results
    }

    /// The complete records after `offset`, and where they end; nil when there are none. A record
    /// still being written waits for its <EOR>. A file that shrank was replaced, so it is read from
    /// the start.
    static func appended(to file: String, since offset: Int) throws -> (data: Data, end: Int)? {
        guard FileManager.default.fileExists(atPath: file) else { return nil }
        let handle = try FileHandle(forReadingFrom: URL(filePath: file))
        defer { try? handle.close() }
        let length = Int(try handle.seekToEnd()), start = length < offset ? 0 : offset
        guard length > start else { return nil }
        try handle.seek(toOffset: UInt64(start))
        guard let data = try handle.read(upToCount: length - start) else { return nil }
        guard let end = lastRecordEnd(data) else { return nil }
        return (Data(data.prefix(end)), start + end)
    }

    private static func lastRecordEnd(_ data: Data) -> Int? {
        let marker = Array("<EOR>".utf8)
        return data.withUnsafeBytes { b -> Int? in
            guard b.count >= marker.count else { return nil }
            for i in stride(from: b.count - marker.count, through: 0, by: -1)
            where marker.indices.allSatisfy({ (0x61...0x7A).contains(b[i + $0]) ? b[i + $0] - 32 == marker[$0] : b[i + $0] == marker[$0] }) {
                return i + marker.count
            }
            return nil
        }
    }

    /// Losing this costs only a second reading, which adds nothing twice.
    private func save() {
        guard let state, let data = try? JSONEncoder().encode(offsets) else { return }
        try? data.write(to: state, options: .atomic)
    }
}

/// Keeps the file monitor and the UDP port running as the settings say.
@MainActor
final class AdifFeeds {
    private let settings: LoggerSettingsStore
    private let importer: AdifImporter
    private let monitor: AdifFileMonitor
    private let interval: Duration
    /// Told of each import, and of a problem or nil when it is over.
    var imported: ((AdifFeedResult) -> Void)?
    var problemChanged: ((String?) -> Void)?

    private var following: Task<Void, Never>?
    private var files: Task<Void, Never>?
    private var udp: Task<Void, Never>?
    private var running: LoggerSettings.Adif?

    init(settings: LoggerSettingsStore, importer: AdifImporter, state: URL?, interval: Duration = .seconds(5)) {
        (self.settings, self.importer, self.interval) = (settings, importer, interval)
        monitor = AdifFileMonitor(importer: importer, state: state)
    }

    func start() {
        guard following == nil else { return }
        let changes = settings.changes.stream()
        apply(settings.current.adif)
        following = Task { [weak self] in
            for await s in changes { self?.apply(s.adif) }
        }
    }

    func stop() {
        for t in [following, files, udp] { t?.cancel() }
        (following, files, udp, running) = (nil, nil, nil, nil)
    }

    private func apply(_ s: LoggerSettings.Adif) {
        guard s != running else { return }
        running = s
        files?.cancel()
        udp?.cancel()
        problemChanged?(nil)
        files = !s.monitorEnabled ? nil : Task { [weak self, monitor, interval] in
            while !Task.isCancelled {
                for r in await monitor.check([s.monitorFile1, s.monitorFile2]) { self?.imported?(r) }
                let problem = await monitor.problem
                guard !Task.isCancelled else { return }
                self?.problemChanged?(problem)
                try? await Task.sleep(for: interval)
            }
        }
        udp = !s.udpEnabled ? nil : Task { [weak self, importer] in
            while !Task.isCancelled {
                do {
                    let listener = try await UdpListener.start(port: s.udpPort, localOnly: !s.udpFromNetwork)
                    defer { listener.stop() }
                    for await packet in listener.datagrams {
                        let report = try await importer.run(packet.data, options: .init(justMade: true))
                        if report.imported + report.duplicates > 0 {
                            self?.imported?(.init(source: "UDP", imported: report.imported, duplicates: report.duplicates))
                        }
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.problemChanged?("UDP port \(s.udpPort): \(error.localizedDescription)")
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

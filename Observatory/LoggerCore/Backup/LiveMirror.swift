import Foundation

/// Keeps an ADIF copy of the whole log in a chosen folder, such as a USB drive, current to within a
/// cycle: the copy to take to another computer if this one dies. ADIF rather than the database because
/// any logger can read it.
///
/// New contacts are added to the end; an edit, a delete, a changed station call or a file that is not
/// what was last written gets the whole file written again. Either way the new file is written beside
/// the old one and moved over it, so the file under the real name is never half-written.
actor LiveMirror {
    static let fileName = "lyra-live.adi"

    struct Config: Equatable, Sendable {
        /// Blank turns the mirror off.
        var folder: String
        var stationCallsign: String?
    }

    enum Outcome: Equatable, Sendable {
        case off, unchanged, rewrote(Int), appended(Int), failed(String)
    }

    struct Status: Equatable, Sendable {
        var file: URL?
        var lastWrite: Date?
        var contacts = 0
        var problem: String?
    }

    nonisolated let statusChanges = Broadcaster<Status>()
    private(set) var status = Status()

    private let store: QsoStore
    private let config: @Sendable () async -> Config
    private let now: @Sendable () -> Date

    /// What the file holds, as written. Nil when unknown, which makes the next cycle rewrite it.
    private var mirrored: [String: Qso]?
    private var mirroredFile: URL?
    private var mirroredCall: String?
    private var mirroredSize = 0

    init(store: QsoStore, config: @escaping @Sendable () async -> Config, now: @escaping @Sendable () -> Date = { Date() }) {
        (self.store, self.config, self.now) = (store, config, now)
    }

    /// Mirrors every 30 seconds until cancelled.
    func run(every interval: Duration = .seconds(30)) async {
        while !Task.isCancelled {
            _ = await mirrorOnce()
            try? await Task.sleep(for: interval)
        }
    }

    @discardableResult func mirrorOnce() async -> Outcome {
        let c = await config()
        guard let folder = c.folder.nonBlank else {
            mirrored = nil
            update(Status())
            return .off
        }
        let file = URL(filePath: folder, directoryHint: .isDirectory).appending(path: Self.fileName)
        do {
            let all = try await store.all()
            try PrivateFile.makeFolder(file.deletingLastPathComponent())
            let outcome: Outcome
            if let added = additions(all, file: file, call: c.stationCallsign) {
                guard !added.isEmpty else { return .unchanged }
                // Oldest first, as the rest of the file.
                let records = AdifWriter.records(for: added.reversed(), stationCallsign: c.stationCallsign)
                try write(Data(contentsOf: file) + Data(records.utf8), to: file)
                for q in added { mirrored?[q.id] = q }
                outcome = .appended(added.count)
            } else {
                mirrored = nil
                try write(Data(AdifWriter.file(for: all.reversed(), stationCallsign: c.stationCallsign, at: now()).utf8), to: file)
                mirrored = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                (mirroredFile, mirroredCall) = (file, c.stationCallsign)
                outcome = .rewrote(all.count)
            }
            update(Status(file: file, lastWrite: now(), contacts: all.count))
            return outcome
        } catch {
            mirrored = nil
            var s = status
            (s.file, s.problem) = (file, "The live copy could not be written: \(error.localizedDescription)")
            update(s)
            return .failed(error.localizedDescription)
        }
    }

    /// The contacts the file lacks, when it is exactly what was last written and nothing but additions
    /// happened since; nil when it must be rewritten.
    private func additions(_ all: [Qso], file: URL, call: String?) -> [Qso]? {
        guard let mirrored, mirroredFile == file, mirroredCall == call,
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == mirroredSize else { return nil }
        var added: [Qso] = [], seen = 0
        for q in all {
            if let written = mirrored[q.id] {
                guard written == q else { return nil }
                seen += 1
            } else {
                added.append(q)
            }
        }
        return seen == mirrored.count ? added : nil
    }

    private func write(_ data: Data, to file: URL) throws {
        try PrivateFile.write(data, to: file)
        mirroredSize = data.count
    }

    private func update(_ s: Status) {
        guard s != status else { return }
        status = s
        statusChanges.send(s)
    }
}

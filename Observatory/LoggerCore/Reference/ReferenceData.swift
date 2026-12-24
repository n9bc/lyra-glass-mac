import Foundation

/// The country file, county list, FFMA grids and known-call list, loaded once and shared.
final class ReferenceData: Sendable {
    let counties: CountyDatabase
    let ffma: FfmaGrids

    private struct State {
        var cty: CtyDatabase
        /// When the operator's own country file was written; nil while the bundled one is in use.
        var ctyUpdated: Date?
        var updating = false
        var masterCalls: [String]?
        var ownMasterCalls = false
        var masterStatus: MasterCallsStatus?
        var updatingCalls = false
    }
    private let state: Locked<State>
    private let folder: URL
    private let userFolder: URL?

    /// Files in `userFolder` (`LoggerPaths.reference`) win over the bundled ones when they are
    /// usable. Without one, an update lasts until the program quits.
    static func load(from folder: URL, userFolder: URL? = nil) throws -> ReferenceData {
        try ReferenceData(folder: folder, userFolder: userFolder)
    }

    private init(folder: URL, userFolder: URL?) throws {
        self.folder = folder
        self.userFolder = userFolder
        counties = CountyDatabase(text: try Self.read(folder, "us_counties.csv"))
        ffma = FfmaGrids(text: try Self.read(folder, "ffma_grids.txt"))
        if let own = userFolder?.appending(path: "cty.dat"), let data = try? Data(contentsOf: own),
           let cty = Self.usable(data) {
            let written = try? FileManager.default.attributesOfItem(atPath: own.path)[.modificationDate] as? Date
            state = Locked(State(cty: cty, ctyUpdated: written ?? Date()))
        } else {
            state = Locked(State(cty: CtyDatabase(text: try Self.read(folder, "cty.dat"))))
        }
    }

    /// Where the files that ship with the program are.
    static var bundledFolder: URL {
        #if LYRA_BRIDGE
        (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appending(path: "Logger", directoryHint: .isDirectory)
        #else
        // The Swift package builds no app bundle, so tests read the source tree.
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Resources", directoryHint: .isDirectory)
        #endif
    }

    // MARK: Country file

    /// The country file in use. Take it once for a long run of lookups.
    var cty: CtyDatabase { state.withLock { $0.cty } }

    struct CtyStatus: Equatable, Sendable {
        var prefixCount: Int
        var version: String?
        /// Nil while the bundled file is in use.
        var updated: Date?
    }
    var ctyStatus: CtyStatus {
        state.withLock { CtyStatus(prefixCount: $0.cty.prefixCount, version: $0.cty.version, updated: $0.ctyUpdated) }
    }

    static let ctySource = URL(string: "https://www.country-files.com/cty/cty.dat")!

    enum UpdateError: Error, Equatable, LocalizedError {
        case alreadyRunning, http(Int), notACountryFile, noCallList, callsAlreadyRunning
        var errorDescription: String? {
            switch self {
            case .alreadyRunning: "A country file update is already running."
            case .http(let status): "country-files.com answered with error \(status)."
            case .notACountryFile: "What country-files.com sent is not a country file."
            case .noCallList: "supercheckpartial.com did not send a list of calls."
            case .callsAlreadyRunning: "The list of known calls is already being updated."
            }
        }
    }

    /// Fetches the latest country file, keeps it in the user folder and switches to it. On any
    /// error the file in use stays.
    func updateCty(using http: any HttpTransport, now: @Sendable () -> Date = { Date() }) async throws -> CtyStatus {
        try state.withLock {
            guard !$0.updating else { throw UpdateError.alreadyRunning }
            $0.updating = true
        }
        defer { state.withLock { $0.updating = false } }

        let answer = try await http.get(Self.ctySource)
        guard answer.isSuccess else { throw UpdateError.http(answer.status) }
        // The real file is about 100 KB: this turns away a hotel's sign-in page and a cut-off download.
        guard answer.body.count >= 50_000, let cty = Self.usable(answer.body), cty.entity(named: "United States") != nil
        else { throw UpdateError.notACountryFile }
        if let userFolder {
            try FileManager.default.createDirectory(at: userFolder, withIntermediateDirectories: true)
            try answer.body.write(to: userFolder.appending(path: "cty.dat"), options: .atomic)
        }
        state.withLock {
            $0.cty = cty
            $0.ctyUpdated = now()
        }
        return ctyStatus
    }

    /// Nil when the data is no country file; a real one has thousands of prefixes.
    private static func usable(_ data: Data) -> CtyDatabase? {
        let cty = CtyDatabase(text: String(decoding: data, as: UTF8.self))
        return cty.prefixCount > 100 ? cty : nil
    }

    // MARK: Known calls

    /// The Super Check Partial list, sorted. Read on first use: the full list has 50,000 calls.
    var masterCalls: [String] {
        state.withLock {
            if let calls = $0.masterCalls { return calls }
            let own = userFolder.flatMap { try? Self.read($0, "master.scp") }.map(Self.parseMasterCalls) ?? []
            let calls = own.isEmpty ? Self.parseMasterCalls((try? Self.read(folder, "master.scp")) ?? "") : own
            ($0.masterCalls, $0.ownMasterCalls) = (calls, !own.isEmpty)
            return calls
        }
    }

    /// What the operator's own list is and when the site was last asked, kept beside it.
    struct MasterCallsStatus: Codable, Equatable, Sendable {
        /// Names the version of the list, so that the same one is never sent twice.
        var etag: String?
        /// When the site made the list.
        var published: Date?
        /// The last time the site said what its newest list is.
        var checked: Date?
        /// The last time it was asked, answered or not.
        var tried: Date?
    }
    var masterCallsStatus: MasterCallsStatus {
        state.withLock {
            if let known = $0.masterStatus { return known }
            let read = userFolder.flatMap { try? Data(contentsOf: $0.appending(path: "master.json")) }
                .flatMap { try? Self.statusDecoder.decode(MasterCallsStatus.self, from: $0) } ?? MasterCallsStatus()
            $0.masterStatus = read
            return read
        }
    }

    private static var statusDecoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    private func keep(_ change: (inout MasterCallsStatus) -> Void) {
        var new = masterCallsStatus
        change(&new)
        state.withLock { $0.masterStatus = new }
        guard let userFolder else { return }
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        // Lost, it only means the site is asked again sooner.
        try? FileManager.default.createDirectory(at: userFolder, withIntermediateDirectories: true)
        try? e.encode(new).write(to: userFolder.appending(path: "master.json"), options: .atomic)
    }

    /// The site asks programs to look its files up here rather than know their addresses.
    static let masterCallIndex = URL(string: "https://www.supercheckpartial.com/api/v1/files")!
    static let masterCallFolder = URL(string: "https://www.supercheckpartial.com/downloads/")!
    private static let masterCallName = "MASTER.SCP"

    private struct IndexEntry: Decodable {
        var name: String
        var etag: String
        var modified: String
    }

    /// Looks for a newer list of known calls, and if there is one keeps it in the user folder and
    /// switches to it. Returns how many calls the list in use has. On any error that list stays.
    func updateMasterCalls(using http: any HttpTransport, now: @Sendable () -> Date = { Date() }) async throws -> Int {
        try state.withLock {
            guard !$0.updatingCalls else { throw UpdateError.callsAlreadyRunning }
            $0.updatingCalls = true
        }
        defer { state.withLock { $0.updatingCalls = false } }
        keep { $0.tried = now() }

        let index = try await http.get(Self.masterCallIndex)
        guard index.isSuccess, let files = try? JSONDecoder().decode([IndexEntry].self, from: index.body),
              let newest = files.first(where: { $0.name == Self.masterCallName }) else { throw UpdateError.noCallList }
        let have = hasOwnMasterCalls ? masterCallsStatus.etag : nil
        if have != newest.etag {
            let answer = try await http.get(Self.masterCallFolder.appending(path: newest.name),
                                            headers: have.map { ["If-None-Match": "\"\($0)\""] } ?? [:])
            if answer.status != 304 {
                let calls = answer.isSuccess ? Self.parseMasterCalls(answer.text) : []
                // A sign-in or error page holds few words that look like calls.
                guard calls.count >= 100 else { throw UpdateError.noCallList }
                if let userFolder {
                    try FileManager.default.createDirectory(at: userFolder, withIntermediateDirectories: true)
                    try answer.body.write(to: userFolder.appending(path: "master.scp"), options: .atomic)
                }
                state.withLock { ($0.masterCalls, $0.ownMasterCalls) = (calls, true) }
                keep {
                    $0.etag = answer.headers["etag"]?.split(separator: "\"").last.map(String.init) ?? newest.etag
                    $0.published = try? Date(newest.modified.prefix(19) + "Z", strategy: .iso8601)
                }
            }
        }
        keep { $0.checked = now() }
        return masterCalls.count
    }

    /// Whether the list in use was downloaded; the bundled one is a stand-in of a few well-known calls.
    var hasOwnMasterCalls: Bool {
        _ = masterCalls
        return state.withLock { $0.ownMasterCalls }
    }

    /// Calls separated by white space or commas, "#" starting a comment line: upper case, sorted,
    /// each once, and only what could be a call.
    static func parseMasterCalls(_ text: String) -> [String] {
        var calls: Set<String> = []
        for line in text.split(whereSeparator: \.isNewline) where line.first(where: { !$0.isWhitespace }) != "#" {
            for word in line.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
                guard (3...15).contains(word.count), word.contains(where: \.isASCIIDigit), word.contains(where: \.isASCIILetter),
                      word.allSatisfy({ $0.isASCIIDigit || $0.isASCIILetter || $0 == "/" }) else { continue }
                calls.insert(word.uppercased())
            }
        }
        return calls.sorted()
    }

    private static func read(_ folder: URL, _ name: String) throws -> String {
        String(decoding: try Data(contentsOf: folder.appending(path: name)), as: UTF8.self)
    }
}

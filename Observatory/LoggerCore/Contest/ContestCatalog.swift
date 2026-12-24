import Foundation

struct ContestError: Error, Equatable, LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// The contests to choose from: the built-in ones, which cannot be changed, and the operator's own,
/// one JSON file each.
struct ContestCatalog: Sendable {
    /// By id.
    private var own: [String: ContestDefinition] = [:]
    /// Nil keeps the operator's contests in memory only.
    private let folder: URL?
    /// Files that are not contests, by name.
    private(set) var unreadable: [String] = []

    init(folder: URL?) {
        self.folder = folder
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension.lowercased() == "json" {
            guard Self.isValidId(file.deletingPathExtension().lastPathComponent), let data = try? Data(contentsOf: file), var d = try? JSONDecoder().decode(ContestDefinition.self, from: data),
                  Self.problems(d).isEmpty else {
                unreadable.append(file.lastPathComponent)
                continue
            }
            // Deleting goes by the id, so the id is the file's name.
            d.id = file.deletingPathExtension().lastPathComponent
            d.builtin = false
            own[d.id] = d
        }
        unreadable.sort()
    }

    /// Built-in first, each part by name.
    var all: [ContestDefinition] {
        func byName(_ list: some Sequence<ContestDefinition>) -> [ContestDefinition] {
            list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return byName(ContestSeeds.all) + byName(own.values.filter { Self.seed($0.id) == nil })
    }

    subscript(id: String) -> ContestDefinition? { Self.seed(id) ?? own[id] }

    private static func seed(_ id: String) -> ContestDefinition? { ContestSeeds.all.first { $0.id == id } }

    /// Adds or replaces one of the operator's contests.
    @discardableResult mutating func save(_ definition: ContestDefinition) throws -> ContestDefinition {
        var d = definition
        d.builtin = false
        // The id becomes a file name, so it may hold nothing that leads out of the folder.
        d.id = Self.slug(d.id.nonBlank ?? d.name)
        let problems = Self.problems(d)
        guard problems.isEmpty else { throw ContestError(problems.joined(separator: " ")) }
        guard Self.seed(d.id) == nil else { throw ContestError("“\(d.name)” is too close to a built-in contest's name. Choose another.") }
        if let folder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(d).write(to: Self.file(d.id, in: folder), options: .atomic)
        }
        own[d.id] = d
        return d
    }

    mutating func delete(_ id: String) throws {
        guard Self.isValidId(id) else { throw ContestError("There is no contest “\(id)”.") }
        guard Self.seed(id) == nil else { throw ContestError("A built-in contest cannot be deleted.") }
        guard own[id] != nil else { throw ContestError("There is no contest “\(id)”.") }
        if let folder { try FileManager.default.removeItem(at: Self.file(id, in: folder)) }
        own[id] = nil
    }

    /// A copy to edit and save as the operator's own.
    func copy(of id: String, named name: String) throws -> ContestDefinition {
        guard var d = self[id] else { throw ContestError("There is no contest “\(id)”.") }
        (d.id, d.name, d.builtin) = (Self.slug(name), name, false)
        return d
    }

    /// What keeps a definition from being used.
    static func problems(_ d: ContestDefinition) -> [String] {
        var list: [String] = []
        if d.name.nonBlank == nil { list.append("The contest needs a name.") }
        if d.bands.isEmpty { list.append("It needs at least one band.") }
        if d.modes.isEmpty { list.append("It needs at least one mode.") }
        if d.rcvdExchange.isEmpty { list.append("It needs at least one received field.") }
        if d.rcvdExchange.contains(where: { $0.key.nonBlank == nil }) { list.append("Every received field needs a key.") }
        return list
    }

    /// Lower-case ASCII letters, digits and hyphens: an id is a file name, so it may hold nothing
    /// that leads out of the folder.
    static func isValidId(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == UInt8(ascii: "-") }
    }

    /// Only for an id that passed `isValidId`, as every saved, loaded or deleted one has.
    private static func file(_ id: String, in folder: URL) -> URL { folder.appending(path: id + ".json") }

    /// "CQ WW CW" → "cq-ww-cw", and "Été" → "ete".
    private static func slug(_ name: String) -> String {
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return words.joined(separator: "-").nonBlank ?? "contest-\(UUID().uuidString.prefix(8).lowercased())"
    }
}

/// What other stations are known to send, from a call history file: a first line naming the
/// columns, then one station a line, separated by commas.
struct CallHistory: Sendable {
    /// By call, then by exchange field key.
    private var stations: [String: [String: String]] = [:]

    var count: Int { stations.count }
    subscript(call: String) -> [String: String]? { stations[call.trimmed.uppercased()] }

    init() {}

    init(text: String) {
        var header: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("//") else { continue }
            var values = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard !header.isEmpty else {
                // N1MM starts its header with a marker that is not a column.
                header = values.filter { !$0.equalsIgnoringCase("!!Order!!") }.map(Self.fieldKey)
                continue
            }
            if values.count == header.count + 1 { values.removeFirst() }
            guard let i = header.firstIndex(of: "call"), i < values.count, let call = values[i].nonBlank else { continue }
            var station: [String: String] = [:]
            for (key, value) in zip(header, values) where key != "call" && !value.isEmpty { station[key] = value }
            stations[call.uppercased()] = station
        }
    }

    private static func fieldKey(_ column: String) -> String {
        switch column.lowercased() {
        case "call", "callsign": "call"
        case "state", "st", "spc": "state"
        case "sect", "section", "arrlsect": "section"
        case "cqz", "cqzone", "zone": "zone"
        case "ituz", "ituzone": "ituzone"
        case "grid", "gridsquare", "loc": "grid"
        case "pwr", "power": "power"
        case "ck", "check": "check"
        case let other: other
        }
    }
}

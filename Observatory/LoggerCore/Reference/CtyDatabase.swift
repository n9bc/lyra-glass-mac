import Foundation

/// The country a callsign belongs to, with any zone or position cty.dat gives for that call.
struct DxccEntity: Sendable, Equatable {
    var name: String
    /// "K", "DL", "3D2/c".
    var primaryPrefix: String
    /// ADIF's entity number; nil for an entity newer than our table.
    var dxcc: Int?
    var continent: String
    var cqZone: Int
    var ituZone: Int
    var latitude: Double
    /// East positive.
    var longitude: Double
    /// On the WAE list (used by CQ contests) but not a DXCC entity of its own.
    var waeOnly = false
}

/// AD1C's country file, parsed once. A newer file makes a new database, so a result worked out
/// from an old one can be recognised by comparing with `===`.
final class CtyDatabase: Sendable {
    /// Every entity in file order, with its own zones and position.
    let entities: [DxccEntity]
    /// The release date, "2026-02-20", when the file states one.
    let version: String?

    private let prefixes: [String: DxccEntity]
    private let exactCalls: [String: DxccEntity]
    private let byPrimary: [String: DxccEntity]
    private let byNumber: [Int: DxccEntity]
    private let byName: [String: DxccEntity]
    private let longestPrefix: Int

    var prefixCount: Int { prefixes.count }

    init(text: String) {
        var entities: [DxccEntity] = []
        var prefixes: [String: DxccEntity] = [:]
        var exactCalls: [String: DxccEntity] = [:]

        // Not a split on "\n": a CRLF pair is one Character in Swift.
        for line in text.split(whereSeparator: \.isNewline) {
            guard let first = line.first else { continue }
            if !first.isWhitespace {
                guard let entity = Self.header(line) else { continue }
                entities.append(entity)
                let key = entity.primaryPrefix.uppercased()
                if prefixes[key] == nil { prefixes[key] = entity }
                continue
            }
            guard let entity = entities.last else { continue }
            let primary = entity.primaryPrefix.uppercased()
            for item in line.split(whereSeparator: { $0 == "," || $0 == ";" }) {
                var item = item.trimmingCharacters(in: .whitespaces)[...]
                let exact = item.first == "="
                if exact { item.removeFirst() }
                let (key, value) = Self.alias(item, of: entity)
                guard !key.isEmpty else { continue }
                if exact {
                    if exactCalls[key] == nil { exactCalls[key] = value }
                } else if prefixes[key] == nil || (key == primary && prefixes[key] == entity) {
                    // The first owner of a prefix keeps it; its own line may refine the header.
                    prefixes[key] = value
                }
            }
        }

        self.entities = entities
        self.prefixes = prefixes
        self.exactCalls = exactCalls
        longestPrefix = prefixes.keys.lazy.map(\.count).max() ?? 0
        byPrimary = Dictionary(entities.map { ($0.primaryPrefix.uppercased(), $0) }) { a, _ in a }
        byName = Dictionary(entities.map { (Self.nameKey($0.name), $0) }) { a, _ in a }
        byNumber = Dictionary(entities.compactMap { e in e.dxcc.map { ($0, e) } }) { a, b in a.waeOnly ? b : a }
        version = Self.version(in: text)
    }

    // MARK: Lookup

    /// The entity a call operates from. "DL/W1AW" is in Germany; "W1AW/4", "W1AW/P" and "W1AW/MM"
    /// keep W1AW's own entity. Calls cty.dat lists one by one win over prefixes.
    func lookup(_ callsign: String) -> DxccEntity? {
        let call = callsign.trimmed.uppercased()
        if let known = exactCalls[call] ?? prefixes[call] { return known }
        guard call.contains("/") else { return matchingPrefix(call) }
        if let place = CallsignHelper.operatingPrefix(call) { return matchingPrefix(place) }
        let home = CallsignHelper.baseCall(call)
        return exactCalls[home] ?? matchingPrefix(home)
    }

    /// The entity for a call still being typed: nil while the text could yet become more than one
    /// ("K", "VP8"), and never a guess from an unknown prefix ("FX/W1AW").
    func entity(typing text: String) -> DxccEntity? {
        let call = text.trimmed.uppercased()
        guard !call.isEmpty else { return nil }
        if let known = exactCalls[call] { return known }
        if let place = CallsignHelper.operatingPrefix(call) { return prefixes[place] }
        if CallsignHelper.isCompound(call) { return entity(typing: CallsignHelper.baseCall(call)) }

        // cty.dat writes Conway Reef as "3D2/C"; its calls begin "3D2C".
        func asCalled(_ key: String) -> String {
            guard let slash = key.firstIndex(of: "/") else { return key }
            var key = key
            key.remove(at: slash)
            return key
        }
        let possible = Set(prefixes.lazy.filter { asCalled($0.key).hasPrefix(call) }.map(\.value.primaryPrefix))
        if possible.count > 1 { return nil }
        if let only = possible.first { return entity(primaryPrefix: only) }

        let islands = prefixes.filter { $0.key.contains("/") && call.hasPrefix(asCalled($0.key)) }
        if let longest = islands.keys.map(\.count).max() {
            let best = Set(islands.filter { $0.key.count == longest }.map(\.value.primaryPrefix))
            if best.count == 1 { return entity(primaryPrefix: best.first!) }
        }
        return matchingPrefix(call).flatMap { entity(primaryPrefix: $0.primaryPrefix) }
    }

    func entity(primaryPrefix: String) -> DxccEntity? { byPrimary[primaryPrefix.uppercased()] }

    /// Never a WAE-only area: 248 is Italy, not Sicily.
    func entity(dxcc: Int) -> DxccEntity? { byNumber[dxcc] }

    /// By cty.dat's name for it, or a common other spelling.
    func entity(named name: String) -> DxccEntity? { byName[Self.nameKey(name)] }

    /// One spelling for the few entities that cluster feeds and other programs name differently.
    /// Compare two names only after passing both through this.
    static func normalizeCountryName(_ name: String) -> String { aliases[name.uppercased()] ?? name }

    private static let aliases = [
        "UAE": "United Arab Emirates",
        "TRINIDAD & TOBAGO": "Trinidad and Tobago",
        "IVORY COAST": "Cote d'Ivoire",
    ]
    private static func nameKey(_ name: String) -> String { normalizeCountryName(name.trimmed).uppercased() }

    private func matchingPrefix(_ call: String) -> DxccEntity? {
        var candidate = call.prefix(longestPrefix)
        while !candidate.isEmpty {
            if let e = prefixes[String(candidate)] { return e }
            candidate.removeLast()
        }
        return nil
    }

    // MARK: Parsing

    /// "Monaco:  14:  27:  EU:   43.73:    -7.40:    -1.0:  3A:"
    private static func header(_ line: Substring) -> DxccEntity? {
        let f = line.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard f.count >= 8 else { return nil }
        let primary = f[7].drop { $0 == "*" }
        guard !primary.isEmpty else { return nil }
        return DxccEntity(
            name: f[0], primaryPrefix: String(primary), dxcc: DxccNumbers.number(primaryPrefix: String(primary)),
            continent: f[3], cqZone: Int(f[1]) ?? 0, ituZone: Int(f[2]) ?? 0,
            latitude: Double(f[4]) ?? 0,
            // The file counts west as positive.
            longitude: -(Double(f[5]) ?? 0),
            waeOnly: f[7].hasPrefix("*"))
    }

    /// Splits "3H0(23)[42]" into the prefix and the entity with that prefix's own values:
    /// (CQ zone), [ITU zone], <latitude/longitude>, {continent}; ~UTC offset~ is not used.
    private static func alias(_ item: Substring, of entity: DxccEntity) -> (key: String, value: DxccEntity) {
        let end = item.firstIndex { "([<{~".contains($0) } ?? item.endIndex
        let key = item[..<end].drop { $0 == "*" }.uppercased()
        var value = entity
        var rest = item[end...]
        while let open = rest.popFirst() {
            let closers: [Character: Character] = ["(": ")", "[": "]", "<": ">", "{": "}", "~": "~"]
            guard let closer = closers[open], let close = rest.firstIndex(of: closer) else { break }
            let body = rest[..<close]
            rest = rest[rest.index(after: close)...]
            switch open {
            case "(": value.cqZone = Int(body) ?? value.cqZone
            case "[": value.ituZone = Int(body) ?? value.ituZone
            case "{": value.continent = body.uppercased()
            case "<":
                let p = body.split(separator: "/").compactMap { Double($0) }
                if p.count == 2 { (value.latitude, value.longitude) = (p[0], -p[1]) }
            default: break
            }
        }
        return (key, value)
    }

    /// The release date is a made-up call, "=VER20260220", or a comment at the top.
    private static func version(in text: String) -> String? {
        guard let r = text.range(of: #"\bVER\s*\d{8}\b"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let d = String(text[r].suffix(8))
        return "\(d.prefix(4))-\(d.dropFirst(4).prefix(2))-\(d.suffix(2))"
    }
}

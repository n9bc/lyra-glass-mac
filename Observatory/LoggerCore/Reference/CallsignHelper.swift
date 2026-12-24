import Foundation

/// Reads compound callsigns. "F/HB9GUX" is HB9GUX operating from France; in "HB9GUX/P" and
/// "W1AW/4" the home call comes first and the rest only says how or where in the country.
/// Callbooks know only the home call, while the entity comes from the whole one.
enum CallsignHelper {
    /// Portable, mobile, maritime and aeronautical mobile, alternate, low power, lighthouse, beacon, repeater.
    private static let qualifiers: Set<String> = ["P", "M", "MM", "AM", "A", "QRP", "QRPP", "LH", "B", "R"]

    /// The home call to look up, trimmed and in upper case: the longest part that has a letter
    /// and a digit.
    static func baseCall(_ callsign: String?) -> String {
        let call = (callsign ?? "").trimmed.uppercased()
        let parts = split(call)
        guard call.contains("/"), !parts.isEmpty else { return call }
        let calls = parts.filter {
            $0.count >= 3 && !qualifiers.contains($0) && $0.contains(where: \.isLetter) && $0.contains(where: \.isASCIIDigit)
        }
        return (calls.isEmpty ? parts : calls).max { $0.count < $1.count }!
    }

    /// The call without what does not make it another station: K1ABC/P and K1ABC/QRP are K1ABC. W1AW/4, F/HB9GUX
    /// and W1AW are three.
    static func station(_ callsign: String?) -> String {
        var parts = split((callsign ?? "").trimmed.uppercased())
        while parts.count > 1, let last = parts.last, qualifiers.contains(last) { parts.removeLast() }
        return parts.joined(separator: "/")
    }

    /// Whether the text has the shape of a whole call. Half of a longer one often has it too.
    static func looksWhole(_ callsign: String) -> Bool {
        let home = baseCall(callsign)
        return home.count >= 3 && home.last?.isLetter == true && home.contains(where: \.isASCIIDigit)
    }

    /// Whether the call carries anything besides the home call.
    static func isCompound(_ callsign: String?) -> Bool {
        let call = (callsign ?? "").trimmed.uppercased()
        return call.contains("/") && call != baseCall(call)
    }

    /// The "F" of "F/HB9GUX"; nil when the home call comes first.
    static func operatingPrefix(_ callsign: String?) -> String? {
        let call = (callsign ?? "").trimmed.uppercased()
        let parts = split(call)
        guard parts.count >= 2, parts[0] != baseCall(call) else { return nil }
        return parts[0]
    }

    /// "HB9GUX operating from France", "W1AW (in call area 4)"; nil for a plain call. `country`
    /// names the entity of the whole call.
    static func describeCompound(_ callsign: String?, country: (String) -> String?) -> String? {
        guard isCompound(callsign) else { return nil }
        let call = (callsign ?? "").trimmed.uppercased()
        let home = baseCall(call)
        if let place = operatingPrefix(call) {
            return country(call).map { "\(home) operating from \($0)" } ?? "\(home) portable (\(place)/…)"
        }
        let suffix = split(call).last ?? ""
        let meaning = switch suffix {
        case "P": "portable"
        case "M": "mobile"
        case "MM": "maritime mobile"
        case "AM": "aeronautical mobile"
        case "QRP", "QRPP": "low power"
        case "LH": "lighthouse"
        case _ where suffix.count == 1 && suffix.allSatisfy(\.isASCIIDigit): "in call area \(suffix)"
        default: "/\(suffix)"
        }
        return "\(home) (\(meaning))"
    }

    private static func split(_ call: String) -> [String] { call.split(separator: "/").map(String.init) }
}

/// The prefix a call counts as for the CQ WPX award: everything up to its last digit.
enum WpxPrefix {
    private static let qualifiers: Set<String> = ["P", "M", "QRP", "MM", "AM", "A", "B"]

    static func extract(_ callsign: String) -> String? {
        let parts = callsign.trimmed.uppercased().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var source = parts[0]
        // VK9/N8SDR and N8SDR/VK9 are both VK9: the shorter side says where.
        if parts.count == 2, !qualifiers.contains(parts[1]), parts[1].count <= source.count { source = parts[1] }
        if let digit = source.lastIndex(where: \.isASCIIDigit) { return String(source[...digit]) }
        // By WPX convention a call with no digit counts as its first letter and a zero.
        return source.first.map { "\($0)0" }
    }
}

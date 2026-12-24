import Foundation

/// The station in a decoded FT8 or FT4 line:
/// "CQ [modifier] CALL [GRID]", or "TO FROM GRID|REPORT|73", where the second call transmits.
struct WsjtxDecodeText: Equatable, Sendable {
    /// Who transmitted.
    var callsign: String
    /// Who they were calling; nil for a CQ.
    var dxCall: String?
    /// Four characters.
    var grid: String?
    var isCq = false
    /// What stood between CQ and the call: "POTA", "DX", "070", "DX POTA".
    var cqModifier: String?

    /// Nil for free text and telemetry, which name no station.
    init?(_ message: String?) {
        // A call sent as a hash comes in angle brackets.
        let words = (message ?? "").uppercased().filter { $0 != "<" && $0 != ">" }
            .split(whereSeparator: \.isWhitespace).map(String.init)
        if words.first == "CQ" {
            guard let i = words.dropFirst().firstIndex(where: Self.isCallsign) else { return nil }
            callsign = words[i]
            isCq = true
            cqModifier = words[1..<i].joined(separator: " ").nonBlank
            grid = words.dropFirst(i + 1).first.flatMap(Self.grid)
        } else {
            guard words.count >= 2, Self.isCallsign(words[0]), Self.isCallsign(words[1]) else { return nil }
            callsign = words[1]
            dxCall = words[0]
            grid = words.dropFirst(2).first.flatMap(Self.grid)
        }
    }

    /// "CQ" or "CQ POTA"; nil when it is not a CQ.
    var badge: String? { isCq ? ["CQ", cqModifier].compactMap(\.self).joined(separator: " ") : nil }

    /// RR73 has the shape of a grid but means "roger, 73".
    private static func grid(_ word: String) -> String? { word.count == 4 && word != "RR73" ? Maidenhead.square(word) : nil }

    private static func isCallsign(_ word: String) -> Bool {
        (3...16).contains(word.count) && word != "RR73" && grid(word) == nil
            && word.allSatisfy { $0.isASCIIDigit || $0.isASCIILetter || $0 == "/" }
            && word.contains(where: \.isASCIIDigit) && word.contains(where: \.isASCIILetter)
    }
}

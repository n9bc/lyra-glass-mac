import Foundation

/// Sends contest messages on the air. The logger has none of its own; Lyra Glass gives it `CwContestKeyer`.
@MainActor
protocol ContestKeyer: AnyObject {
    /// Why the radio can send nothing now; nil when it can. Asked again at each press.
    var refusal: String? { get }
    /// One of these messages is going out. Until it has ended, `send` does nothing.
    var isSending: Bool { get }
    /// Why the last message did not go out after all; nil from the next one, or a Stop.
    var problem: String? { get }
    /// Sends all of it, or nothing. `refusedBy` is the sender's own reason not to, asked again for as long
    /// as the message goes out.
    func send(text: String, refusedBy: @escaping @MainActor () -> String?)
    /// Ends what is being sent; false when there was nothing.
    @discardableResult func stop() -> Bool
}

extension ContestKeyer {
    var problem: String? { nil }
}

/// What the CW keyer can send: the table in src/tx/CwMorse.cpp, which skips any other character.
enum CwText {
    static let sendable = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .,?/=+-():;'\"@!&")
    static func unsendable(in text: String) -> Character? { text.uppercased().first { !sendable.contains($0) } }
}

/// One of the function-key messages.
struct ContestMessage: Equatable, Sendable, Identifiable {
    /// 1 for F1.
    var key: Int
    var label: String
    /// `{MYCALL}`, `{CALL}`, `{EXCH}` and `{NR}` are filled in when it is sent.
    var text: String
    var id: Int { key }

    /// For holding a frequency and calling CQ.
    static let running = running(cqWord: nil)
    /// The same in a contest that calls CQ by its own name.
    static func running(cqWord: String?) -> [ContestMessage] {
        [
            ContestMessage(key: 1, label: "CQ", text: "CQ \(cqWord?.nonBlank ?? "TEST") {MYCALL}"),
            ContestMessage(key: 2, label: "Exch", text: "{CALL} {EXCH}"),
            ContestMessage(key: 3, label: "TU", text: "TU {MYCALL}"),
        ] + common
    }
    /// For answering stations up and down the band.
    static let searching = [
        ContestMessage(key: 1, label: "My call", text: "{MYCALL}"),
        ContestMessage(key: 2, label: "Exch", text: "TU {EXCH}"),
        ContestMessage(key: 3, label: "TU", text: "TU"),
    ] + common
    private static let common = [
        ContestMessage(key: 4, label: "Their call", text: "{CALL}"),
        ContestMessage(key: 5, label: "Nr?", text: "NR?"),
        ContestMessage(key: 6, label: "Again", text: "AGN"),
    ]

    func filled(_ values: [String: String]) -> String {
        values.reduce(text) { $0.replacing("{\($1.key)}", with: $1.value) }.split(separator: " ").joined(separator: " ")
    }
}

import Foundation

/// Super Check Partial: the known calls that hold the letters typed so far, those already in the
/// log first.
struct CallSuggester: Sendable {
    struct Suggestion: Equatable, Sendable, Identifiable {
        var call: String
        var worked: Bool
        var id: String { call }
    }

    private let worked: Set<String>
    /// Worked calls, then the known-call list, each in order.
    private let calls: [String]

    init(worked: [String], known: [String]) {
        let mine = Set(worked.map { $0.uppercased() })
        self.worked = mine
        calls = mine.sorted() + known.filter { !mine.contains($0) }
    }

    /// Worked calls that start with `text`, worked ones that contain it, then the same of the rest.
    func matches(_ text: String, limit: Int = 8) -> [Suggestion] {
        let typed = text.trimmed.uppercased()
        guard typed.count >= 2 else { return [] }
        var ranked = [[Suggestion]](repeating: [], count: 4)
        for call in calls where call != typed && call.contains(typed) {
            let isWorked = worked.contains(call)
            let rank = (isWorked ? 0 : 2) + (call.hasPrefix(typed) ? 0 : 1)
            if ranked[rank].count < limit { ranked[rank].append(Suggestion(call: call, worked: isWorked)) }
            if ranked.allSatisfy({ $0.count >= limit }) { break }
        }
        return Array(ranked.joined().prefix(limit))
    }
}

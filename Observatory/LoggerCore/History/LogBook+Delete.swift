import Foundation

extension LogBook {
    /// Deletes contacts and returns them as they were, for `restore`. Ones already gone are left out.
    func delete(_ ids: [String]) async throws -> [Qso] { try await store.take(ids) }

    /// Puts deleted contacts back exactly as they were. Nothing is uploaded again.
    func restore(_ qsos: [Qso]) async throws { try await store.putBack(qsos) }
}

private extension QsoStore {
    // One call each, so no upload result can land between the reading and the deleting.

    func take(_ ids: [String]) throws -> [Qso] {
        let found = try get(ids: Array(Set(ids)))
        try delete(ids: found.map(\.id))
        return found
    }

    func putBack(_ qsos: [Qso]) throws {
        let added = try createBulk(qsos).map(\.id)
        // Storing stamps a contact as new, and the duplicate warning would then call it "just now".
        let was = Dictionary(qsos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        try mutate(ids: added) { q in
            guard let old = was[q.id] else { return false }
            q = old
            return true
        }
    }
}

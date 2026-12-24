import Foundation
import Testing
@testable import Observatory

struct LogLockTests {
    @Test func onlyOneHolderAtATime() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try LogLock.take(root)
        #expect(throws: LogLock.Taken.self) { try LogLock.take(root) }
        close(first)
        close(try LogLock.take(root))
    }
}

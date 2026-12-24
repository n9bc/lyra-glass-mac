import Foundation
import Observation

/// The settings as the Logger Settings window edits them: each change is saved at once.
@Observable @MainActor
final class LoggerSettingsModel {
    /// What is set now. Edit through `change`.
    private(set) var value: LoggerSettings
    private(set) var problem: String?
    /// The secrets that are stored. Their text is never read back into the window.
    private(set) var stored: Set<LoggerSecret> = []

    private let store: LoggerSettingsStore
    private let secrets: any SecretStore
    /// Told after a secret changed, so a service can drop its session.
    @ObservationIgnored var secretChanged: ((LoggerSecret) -> Void)?
    @ObservationIgnored private var follow: Task<Void, Never>?

    init(store: LoggerSettingsStore, secrets: any SecretStore) {
        self.store = store
        self.secrets = secrets
        value = store.current
        problem = store.loadProblem
        let changes = store.changes.stream()
        follow = Task { [weak self] in
            for await new in changes { self?.value = new }
        }
    }

    deinit { follow?.cancel() }

    func change(_ edit: (inout LoggerSettings) -> Void) {
        do {
            try store.update(edit)
            value = store.current
            problem = nil
        } catch { problem = "Settings not saved: \(error.localizedDescription)" }
    }

    /// Call when the window opens. It asks the Keychain, which may prompt, so not at launch.
    func checkSecrets() { stored = Set(LoggerSecret.allCases.filter { secrets.read($0) != nil }) }

    /// A blank value removes it.
    func save(_ secret: LoggerSecret, _ text: String) {
        do {
            try secrets.write(secret, text)
            if text.nonBlank == nil { stored.remove(secret) } else { stored.insert(secret) }
            problem = nil
            secretChanged?(secret)
        } catch { problem = "Not saved to the Keychain. \(error.localizedDescription)" }
    }
}

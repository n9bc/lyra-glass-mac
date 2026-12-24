import Foundation
import Security

/// The passwords and keys the logger uses. The raw value is the Keychain account name.
enum LoggerSecret: String, CaseIterable, Sendable {
    case qrzPassword = "qrz.password"
    case qrzApiKey = "qrz.apiKey"
    case hamqthPassword = "hamqth.password"
    case lotwPassword = "lotw.password"
    case eqslPassword = "eqsl.password"
    case clubLogToken = "clublog.token"
    case hrdLogUploadCode = "hrdlog.uploadCode"
    case potaPassword = "pota.password"
    /// Anthropic's key. Each AI provider has its own, so switching provider never sends one
    /// provider's key to another.
    case aiApiKey = "ai.apiKey"
    case aiOpenAiKey = "ai.openai.apiKey"
    case aiGeminiKey = "ai.gemini.apiKey"
    case aiGroqKey = "ai.groq.apiKey"
    case aiOpenRouterKey = "ai.openrouter.apiKey"
    case aiCustomKey = "ai.custom.apiKey"
}

protocol SecretStore: Sendable {
    /// Nil when nothing is stored. Throws when something is, but it could not be read.
    func fetch(_ secret: LoggerSecret) throws -> String?
    /// A blank value removes the entry.
    func write(_ secret: LoggerSecret, _ value: String) throws
}

extension SecretStore {
    /// Nil when nothing is stored, or when it could not be read.
    func read(_ secret: LoggerSecret) -> String? { (try? fetch(secret)) ?? nil }
}

struct KeychainError: Error, LocalizedError {
    var status: OSStatus
    var errorDescription: String? {
        // An entry belongs to the app that saved it. macOS asks before it lets another one read it.
        if [errSecAuthFailed, errSecUserCanceled, errSecInteractionNotAllowed].contains(status) {
            return "macOS did not let this app read the saved password"
        }
        return "Keychain: " + ((SecCopyErrorMessageString(status, nil) as String?) ?? "error \(status)")
    }
}

/// Generic passwords in the user's login Keychain, readable only while the Mac is unlocked and
/// never synced to another device.
struct KeychainSecretStore: SecretStore {
    var service = "org.n8sdr.lyra.logger"

    private func query(_ secret: LoggerSecret) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: secret.rawValue]
    }

    func fetch(_ secret: LoggerSecret) throws -> String? {
        var q = query(secret)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else {
            if status == errSecItemNotFound { return nil }
            throw KeychainError(status: status)
        }
        return String(data: data, encoding: .utf8).flatMap(\.unlessBlank)
    }

    func write(_ secret: LoggerSecret, _ value: String) throws {
        guard let value = value.unlessBlank else {
            let rc = SecItemDelete(query(secret) as CFDictionary)
            guard rc == errSecSuccess || rc == errSecItemNotFound else { throw KeychainError(status: rc) }
            return
        }
        let attributes: [CFString: Any] = [
            kSecValueData: Data(value.utf8),
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        var rc = SecItemUpdate(query(secret) as CFDictionary, attributes as CFDictionary)
        if rc == errSecItemNotFound {
            rc = SecItemAdd(query(secret).merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard rc == errSecSuccess else { throw KeychainError(status: rc) }
    }
}

/// Secrets held in memory only, for tests and previews.
final class MemorySecretStore: SecretStore {
    private let values: Locked<[LoggerSecret: String]>
    init(_ values: [LoggerSecret: String] = [:]) { self.values = Locked(values) }
    func fetch(_ secret: LoggerSecret) -> String? { values.withLock { $0[secret]?.unlessBlank } }
    func write(_ secret: LoggerSecret, _ value: String) throws { values.withLock { $0[secret] = value.unlessBlank } }
}

extension String {
    /// The text unchanged, or nil when it is only white space. For passwords, whose spaces count.
    var unlessBlank: String? { trimmed.isEmpty ? nil : self }
}

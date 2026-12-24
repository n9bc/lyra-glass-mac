import Foundation

/// The AI services the helper can use. Anthropic has its own wire format; every other one speaks
/// OpenAI's chat-completions format.
enum AiProvider: String, CaseIterable, Sendable {
    case anthropic, openai, gemini, groq, openrouter, ollama, custom

    /// A name the settings do not know is treated as an OpenAI-compatible server, which is what
    /// "custom" is.
    init(setting: String) { self = AiProvider(rawValue: setting.trimmed.lowercased()) ?? .custom }

    var title: String {
        switch self {
        case .anthropic: "Anthropic (Claude)"
        case .openai: "OpenAI"
        case .gemini: "Google Gemini"
        case .groq: "Groq"
        case .openrouter: "OpenRouter"
        case .ollama: "Ollama (on this Mac)"
        case .custom: "Other (OpenAI-compatible)"
        }
    }

    /// Cloud services need a key; a local server usually does not.
    var needsKey: Bool { ![.ollama, .custom].contains(self) }

    var secret: LoggerSecret {
        switch self {
        case .anthropic: .aiApiKey
        case .openai: .aiOpenAiKey
        case .gemini: .aiGeminiKey
        case .groq: .aiGroqKey
        case .openrouter: .aiOpenRouterKey
        case .ollama, .custom: .aiCustomKey
        }
    }

    /// Where requests go when the settings give no address.
    var defaultBaseUrl: String {
        switch self {
        case .anthropic: "https://api.anthropic.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .groq: "https://api.groq.com/openai/v1"
        case .openrouter: "https://openrouter.ai/api/v1"
        case .ollama: "http://localhost:11434/v1"
        case .openai, .custom: "https://api.openai.com/v1"
        }
    }
}

/// One provider, model and key, ready to call.
struct AiConfig: Sendable {
    var provider: AiProvider
    var model: String
    var key: String?
    /// Only for OpenAI-compatible providers; Anthropic always uses its own address.
    var baseUrl = ""

    init(provider: AiProvider, model: String, key: String?, baseUrl: String = "") {
        self.provider = provider
        self.model = model.trimmed
        self.key = key?.nonBlank?.trimmed
        self.baseUrl = baseUrl
    }

    init(_ s: LoggerSettings.Ai, secrets: any SecretStore) {
        let p = AiProvider(setting: s.provider)
        self.init(provider: p, model: s.model, key: secrets.read(p.secret), baseUrl: s.baseUrl)
    }

    var base: String {
        guard provider != .anthropic, let b = baseUrl.nonBlank else { return provider.defaultBaseUrl }
        var t = b.trimmed
        while t.hasSuffix("/") { t.removeLast() }
        return t
    }

    /// Whether what is sent stays on this Mac. Ollama passes a model tagged "cloud" on to its own servers.
    var staysOnThisMac: Bool { provider == .ollama && AiClient.isLocal(URL(string: base)?.host()) && !isOllamaCloud }
    var isOllamaCloud: Bool { provider == .ollama && model.lowercased().hasSuffix("cloud") }

    /// Who gets what is sent.
    var destination: String {
        guard provider == .ollama else { return provider.title }
        return isOllamaCloud ? "Ollama's cloud" : staysOnThisMac ? "Ollama on this Mac" : "Ollama on another computer"
    }

    /// Why a call cannot be made yet, in words for the operator; nil when it can.
    var missing: String? {
        if provider.needsKey && key == nil { return "AI API key not configured. Add it in \(SettingsCatalog.log("ai", was: "AI"))." }
        if model.isEmpty { return "No AI model chosen. Choose one in \(SettingsCatalog.log("ai", was: "AI"))." }
        return nil
    }
}

struct AiError: Error, Equatable, LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct AiMessage: Equatable, Sendable {
    enum Role: String, Sendable { case system, user, assistant }
    var role: Role
    var content: String
}

struct AiModelInfo: Equatable, Sendable, Identifiable {
    var id: String
    var name: String?
    /// OpenRouter's free models, listed first.
    var free = false
}

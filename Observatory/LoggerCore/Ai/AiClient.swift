import Foundation

/// Talks to one AI provider. Two wire formats cover them all: Anthropic's Messages API, and the
/// OpenAI chat-completions format that OpenAI, Gemini, Groq, OpenRouter, Ollama and most local
/// servers speak. Model names are never built in: providers retire them, so the operator picks one
/// from the provider's live list.
struct AiClient: Sendable {
    static let anthropicVersion = "2023-06-01"
    static let anthropicMaxTokens = 1024
    /// Reasoning models spend part of the budget thinking first; at 1024 they can end up writing nothing.
    static let openAiMaxTokens = 4096
    /// Seconds to wait for a reply. A model on this Mac may first have to load.
    static let patience: TimeInterval = 60, localPatience: TimeInterval = 180
    /// A reply or model list bigger than this is not something a chat model sends.
    static let largestAnswer = 2_000_000

    let http: any HttpTransport
    let config: AiConfig

    private var chatPatience: TimeInterval { config.provider == .ollama ? Self.localPatience : Self.patience }

    /// The model's answer as plain text.
    func complete(_ messages: [AiMessage]) async throws -> String {
        if let missing = config.missing { throw AiError(missing) }
        do {
            let r = try await reply(to: messages)
            return try config.provider == .anthropic ? Self.anthropicReply(r.body) : Self.openAiReply(r.body)
        } catch let e as URLError where e.code == .timedOut && config.provider == .ollama {
            throw AiError("\(config.model) took too long to answer (over \(Int(chatPatience)) seconds). "
                + "Choose a smaller model in \(SettingsCatalog.log("ai", was: "AI")).")
        } catch { throw AiError(describe(error)) }
    }

    private func reply(to messages: [AiMessage]) async throws -> HttpResponse {
        let first = try await exchange(try chatRequest(messages))
        guard config.provider == .ollama, first.status == 400, Self.isAboutThinking(first.text) else { return try Self.checked(first) }
        return try Self.checked(try await exchange(try chatRequest(messages, sayingNotToThink: false)))
    }

    static func isAboutThinking(_ refusal: String) -> Bool {
        let t = refusal.lowercased()
        return t.contains("thinking") || t.contains("reasoning")
    }

    /// Asks the model for a one-word reply, to prove the key and model work. Nil when they do.
    func test() async -> String? {
        do {
            _ = try await complete([AiMessage(role: .user, content: "Reply with 'OK' if you can read this.")])
            return nil
        } catch { return error.localizedDescription }
    }

    /// The provider's chat models, or why they could not be listed.
    func models() async -> Result<[AiModelInfo], AiError> {
        if config.provider.needsKey && config.key == nil { return .failure(AiError("Enter your API key first.")) }
        do {
            let anthropic = config.provider == .anthropic
            var r = URLRequest(url: try url(anthropic ? "/models?limit=1000" : "/models"))
            r.timeoutInterval = Self.patience
            try authorize(&r)
            let list = try Self.modelList(try Self.checked(try await exchange(r)).body, anthropic: anthropic, openRouter: config.provider == .openrouter)
            guard !list.isEmpty else {
                return .failure(AiError(config.provider == .ollama
                    ? "Ollama is running but has no models yet. In Terminal run: ollama pull llama3.2"
                    : "The provider returned no chat models for this key."))
            }
            return .success(list)
        } catch { return .failure(AiError(describe(error))) }
    }

    // MARK: Requests

    func chatRequest(_ messages: [AiMessage], sayingNotToThink: Bool = true) throws -> URLRequest {
        var body: [String: Any] = ["model": config.model]
        let path: String
        func wire(_ m: [AiMessage]) -> [[String: String]] { m.map { ["role": $0.role.rawValue, "content": $0.content] } }
        if config.provider == .anthropic {
            // Anthropic takes the system prompt as a top-level field and rejects a "system" message.
            let system = messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
            body["max_tokens"] = Self.anthropicMaxTokens
            body["messages"] = wire(messages.filter { $0.role != .system })
            if !system.isEmpty { body["system"] = system }
            path = "/messages"
        } else {
            body["messages"] = wire(messages)
            // OpenAI's own reasoning models refuse max_tokens; every other server wants it.
            body[isOpenAiHost ? "max_completion_tokens" : "max_tokens"] = Self.openAiMaxTokens
            // Left to itself, a small thinking model on this Mac thinks for minutes, uses its whole budget and writes nothing.
            if config.provider == .ollama && sayingNotToThink { body["reasoning_effort"] = "none" }
            path = "/chat/completions"
        }
        var r = URLRequest(url: try url(path))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        // The request's own limit wins over the session's shorter one.
        r.timeoutInterval = chatPatience
        try authorize(&r)
        return r
    }

    private var isOpenAiHost: Bool { URL(string: config.base)?.host()?.lowercased() == "api.openai.com" }

    private func url(_ path: String) throws -> URL {
        guard let u = URL(string: config.base + path), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
              u.host() != nil else { throw AiError("The API base URL \"\(config.base)\" is not a web address.") }
        return u
    }

    private func authorize(_ r: inout URLRequest) throws {
        guard let key = config.key else { return }
        // A key sent without encryption can be read on the way; only this Mac is safe without it.
        if r.url?.scheme?.lowercased() == "http", !Self.isLocal(r.url?.host()) {
            throw AiError("The key would be sent unencrypted. Use an https:// address for a server on another computer.")
        }
        if config.provider == .anthropic {
            r.setValue(key, forHTTPHeaderField: "x-api-key")
            r.setValue(Self.anthropicVersion, forHTTPHeaderField: "anthropic-version")
        } else {
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            if config.provider == .openrouter { r.setValue("Lyra", forHTTPHeaderField: "X-Title") }
        }
    }

    static func isLocal(_ host: String?) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host?.lowercased() ?? "")
    }

    private func exchange(_ r: URLRequest) async throws -> HttpResponse {
        let answer = try await http.send(r)
        guard answer.body.count <= Self.largestAnswer else { throw AiError("The provider sent back far more than a reply.") }
        return answer
    }

    private static func checked(_ answer: HttpResponse) throws -> HttpResponse {
        guard answer.isSuccess else { throw failure(status: answer.status, body: answer.text) }
        return answer
    }

    // MARK: Answers

    /// The provider's own error message, which says what is actually wrong (a retired model, a bad
    /// parameter), behind a lead that says what to do.
    static func failure(status: Int, body: String) -> AiError {
        var detail = errorMessage(body)
        if detail == nil, let b = body.nonBlank { detail = b.count > 300 ? String(b.prefix(300)) + "…" : b }
        let lead = switch status {
        case 401, 403: "The provider rejected the API key"
        case 404: "The provider doesn't recognise that model or address. Refresh the model list in \(SettingsCatalog.log("ai", was: "AI"))"
        case 429: "Rate limit or quota reached. Free tiers allow only so many requests a minute or day"
        case 500...: "The provider is having trouble right now. Try again shortly"
        default: "The provider refused the request"
        }
        return AiError("\(lead) (\(status))" + (detail.map { ": \($0.trimmed)" } ?? ""))
    }

    /// Reads `{"error":{"message":…}}`, `{"error":"…"}`, `{"message":…}` and Google's form wrapped
    /// in an array. Never throws: a quirk here must not hide the real failure.
    static func errorMessage(_ body: String) -> String? {
        guard var root = try? JSONSerialization.jsonObject(with: Data(body.utf8)) else { return nil }
        if let list = root as? [Any], let first = list.first { root = first }
        guard let o = root as? [String: Any] else { return nil }
        if let e = o["error"] as? [String: Any], let m = e["message"] as? String { return m }
        if let e = o["error"] as? String { return e }
        return o["message"] as? String
    }

    static func anthropicReply(_ body: Data) throws -> String {
        let root = try json(body)
        let text = (root["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
        if !text.isEmpty { return text }
        throw AiError(root["stop_reason"] as? String == "max_tokens"
            ? "The model ran out of room before answering. Pick a different model." : "The model returned an empty reply.")
    }

    static func openAiReply(_ body: Data) throws -> String {
        let root = try json(body)
        if let choice = (root["choices"] as? [[String: Any]])?.first {
            if let text = ((choice["message"] as? [String: Any])?["content"] as? String).map(stripThinking), !text.isEmpty {
                return text
            }
            if choice["finish_reason"] as? String == "length" {
                throw AiError("The model used its whole reply budget thinking and wrote nothing. Pick a smaller or non-reasoning model.")
            }
        }
        throw AiError(errorMessage(String(decoding: body, as: UTF8.self)) ?? "The model returned an empty reply.")
    }

    /// Local reasoning models write their thinking inline between think tags; only the answer is wanted.
    static func stripThinking(_ text: String) -> String {
        var t = text
        while let open = t.range(of: "<think>"), let close = t.range(of: "</think>", range: open.upperBound..<t.endIndex) {
            t.removeSubrange(open.lowerBound..<close.upperBound)
        }
        return t.trimmed
    }

    private static func json(_ body: Data) throws -> [String: Any] {
        guard let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw AiError("The provider sent back something that isn't a valid reply. Check the API base URL.")
        }
        return o
    }

    /// Embeddings, speech, images and the like are mixed into model lists, and choosing one fails.
    private static let notChat = ["embed", "whisper", "tts", "transcri", "speech", "audio", "realtime", "dall-e", "image", "imagen",
                                  "veo", "sora", "moderation", "guard", "aqa", "davinci", "babbage", "computer-use",
                                  "search-preview", "deep-research"]

    static func modelList(_ body: Data, anthropic: Bool, openRouter: Bool) throws -> [AiModelInfo] {
        let data = try json(body)["data"] as? [[String: Any]] ?? []
        if anthropic {
            // Anthropic lists newest first; that order is kept.
            return data.compactMap { m in (m["id"] as? String)?.nonBlank.map { AiModelInfo(id: $0, name: m["display_name"] as? String) } }
        }
        var seen = Set<String>(), out: [AiModelInfo] = []
        for m in data {
            guard var id = (m["id"] as? String)?.nonBlank else { continue }
            // Gemini lists "models/gemini-…"; a chat call takes the bare name.
            if id.hasPrefix("models/") { id.removeFirst("models/".count) }
            let lower = id.lowercased()
            if notChat.contains(where: lower.contains) { continue }
            // Groq marks retired models inactive.
            if m["active"] as? Bool == false { continue }
            // OpenRouter: skip models that cannot write text.
            if let outputs = (m["architecture"] as? [String: Any])?["output_modalities"] as? [String], !outputs.contains("text") { continue }
            guard seen.insert(id).inserted else { continue }
            let free = openRouter && (id.hasSuffix(":free") || isZeroPriced(m["pricing"]))
            out.append(AiModelInfo(id: id, name: m["name"] as? String, free: free))
        }
        return out.sorted { a, b in
            a.free != b.free ? a.free : a.id.localizedCaseInsensitiveCompare(b.id) == .orderedAscending
        }
    }

    private static func isZeroPriced(_ pricing: Any?) -> Bool {
        guard let p = pricing as? [String: Any] else { return false }
        func zero(_ k: String) -> Bool { (p[k] as? String).flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) } == 0 }
        return zero("prompt") && zero("completion")
    }

    // MARK: Failures

    /// Any failure as one sentence the operator can act on, with the key taken out in case a
    /// provider quoted it back.
    func describe(_ error: any Error) -> String {
        let text: String
        switch error {
        case let e as AiError: text = e.message
        case let e as URLError where e.code == .timedOut: text = "The provider took too long to answer (over \(Int(Self.patience)) seconds)."
        case is URLError where config.provider == .ollama:
            text = "Can't reach Ollama on this Mac. Install it from ollama.com and make sure it is running."
        case let e as URLError: text = "Can't reach the provider. Check the internet connection and the API base URL (\(e.localizedDescription))."
        default: text = error.localizedDescription
        }
        return text.redacting(config.key)
    }
}

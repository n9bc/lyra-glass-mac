import Foundation

/// The biography a station wrote, as plain text, from its public qrz.com page, which embeds it as
/// Base64. For operators without a QRZ login; with one, `QrzClient.biography` reads it.
actor QrzBiography {
    static let pageBase = "https://www.qrz.com/db/"
    static let keep: TimeInterval = 24 * 3600
    static let maxCharacters = 2000
    /// A profile page is a few hundred kilobytes; anything far bigger is not one.
    static let maxPageBytes = 3_000_000
    private static let maxRemembered = 300

    private let http: any HttpTransport
    private let now: @Sendable () -> Date
    private var remembered: [String: (text: String, at: Date)] = [:]

    init(http: any HttpTransport, now: @escaping @Sendable () -> Date = { Date() }) {
        self.http = http
        self.now = now
    }

    /// Nil when there is none, or the page could not be read. Failures are not remembered.
    func text(for callsign: String) async -> String? {
        let call = callsign.trimmed.uppercased()
        // Only a callsign's letters go into the address.
        guard !call.isEmpty, call.count <= 20, call.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "/") }),
              let url = URL(string: Self.pageBase + call) else { return nil }
        if let r = remembered[call], now().timeIntervalSince(r.at) < Self.keep { return r.text }
        guard let page = try? await http.get(url, headers: ["Accept": "text/html"]), page.isSuccess,
              page.body.count <= Self.maxPageBytes, let text = Self.biography(fromPage: page.text) else { return nil }
        if remembered.count >= Self.maxRemembered { remembered = remembered.filter { now().timeIntervalSince($0.value.at) < Self.keep } }
        if remembered.count >= Self.maxRemembered { remembered.removeAll() }
        remembered[call] = (text, now())
        return text
    }

    /// Finds `Base64.decode("…"))` in the page and turns the HTML inside into plain text.
    static func biography(fromPage html: String) -> String? {
        var from = html.startIndex
        while let start = html.range(of: "Base64.decode(\"", range: from..<html.endIndex) {
            from = start.upperBound
            let rest = html[start.upperBound...]
            let encoded = rest.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || "+/=".contains($0)) }
            let tail = rest[encoded.endIndex...]
            guard !encoded.isEmpty, tail.hasPrefix("\")"), tail.dropFirst(2).drop(while: \.isWhitespace).first == ")",
                  let data = Data(base64Encoded: String(encoded)) else { continue }
            return plainText(fromHtml: String(decoding: data, as: UTF8.self))
        }
        return nil
    }

    static func plainText(fromHtml html: String) -> String? {
        var t = withoutTags(html)
        t = decodeEntities(t)
        t = t.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: " ?\\n ?", with: "\n", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\n\\s*\\n+", with: "\n", options: .regularExpression).trimmed
        if t.count > maxCharacters { t = String(t.prefix(maxCharacters)) + "..." }
        return t.nonBlank
    }

    /// Drops the tags in one pass, with a new line for those that start one. A tag that never ends hides the rest.
    /// Not a pattern: on a page of "<" it would search to the end again from each one.
    private static func withoutTags(_ html: String) -> String {
        var out = String.UnicodeScalarView(), rest = html.unicodeScalars[...]
        while let open = rest.firstIndex(of: "<") {
            out.append(contentsOf: rest[..<open])
            let inside = rest[rest.index(after: open)...]
            guard let close = inside.firstIndex(of: ">") else { return String(out) }
            let name = String(inside[..<close].prefix(3)).lowercased()
            if name.isEmpty {
                out.append(contentsOf: "<>".unicodeScalars)
            } else if ["br", "p", "div", "li"].contains(where: name.hasPrefix) {
                out.append("\n")
            }
            rest = inside[inside.index(after: close)...]
        }
        out.append(contentsOf: rest)
        return String(out)
    }

    private static let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
                                                  "#39": "'", "deg": "°", "copy": "©", "reg": "®", "mdash": "—", "ndash": "–"]

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = "", i = s.startIndex
        while i < s.endIndex {
            guard s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") else {
                out.append(s[i])
                i = s.index(after: i)
                continue
            }
            let name = String(s[s.index(after: i)..<semi])
            if let v = named[name.lowercased()] {
                out += v
            } else if name.hasPrefix("#"), let n = name.hasPrefix("#x") || name.hasPrefix("#X") ? UInt32(name.dropFirst(2), radix: 16) : UInt32(name.dropFirst()),
                      let scalar = Unicode.Scalar(n) {
                out.unicodeScalars.append(scalar)
            } else {
                out += s[i...semi]
            }
            i = s.index(after: semi)
        }
        return out
    }
}

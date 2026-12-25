import Foundation
import Testing
@testable import Observatory

/// The version check, which no menu uses now: reading GitHub's answer and saying what it means. Nothing here uses the network.
@MainActor
struct UpdateCheckTests {
    private typealias V = UpdateCheck.Version
    private func json(_ s: String) -> Data { Data(s.utf8) }
    private let page = "https://github.com/N8SDR1/Lyra-SDR-cpp/releases/tag/v0.26.0"

    @Test func readsTheTagsTheProjectUses() {
        #expect(V("v0.25.46")?.parts == [0, 25, 46, 0])
        #expect(V("0.25.46.1")?.description == "0.25.46.1")
        #expect(V("Lyra-0.26.0-beta2")?.description == "0.26.0")
        for odd in ["", "nightly", "v1.2", "v1..3", "1.2.99999999999999999999"] { #expect(V(odd) == nil, "\(odd)") }
    }

    @Test func comparesByNumberNotByLetter() throws {
        #expect(try #require(V("v0.25.9")) < #require(V("v0.25.46")))
        #expect(try #require(V("0.25.46")) < #require(V("0.25.46.1")))
        #expect(V("0.25.46") == V("v0.25.46.0"))
    }

    @Test func picksTheHighestReleaseThatIsOut() throws {
        let body = json(#"[{"tag_name":"v0.25.9","html_url":"x"},{"tag_name":"v0.26.0","html_url":"\#(page)","prerelease":true},"#
            + #"{"tag_name":"v9.0.0","draft":true},{"tag_name":"nightly"},{"tag_name":null}]"#)
        let r = try UpdateCheck.release(status: 200, body: body)
        #expect(r.version.description == "0.26.0")
        #expect(r.page.absoluteString == page)
    }

    @Test func opensOnlyTheProjectsOwnReleasePages() {
        for bad in [nil, "", "http://github.com/N8SDR1/Lyra-SDR-cpp/releases/tag/v1", "https://github.com.evil.example/N8SDR1/Lyra-SDR-cpp/releases/tag/v1",
                    "https://github.com/someone/else/releases/tag/v1", "https://user@github.com/N8SDR1/Lyra-SDR-cpp/releases/tag/v1",
                    "https://github.com/N8SDR1/Lyra-SDR-cpp/releases/../../../x", "file:///Applications",
                    "https://github.com/N8SDR1/Lyra-SDR-cpp/releases/%2e%2e/%2E%2E/%2e%2e/x", "https://github.com/N8SDR1/Lyra-SDR-cpp/releases/.%2e/settings",
                    "https://github.com/N8SDR1/Lyra-SDR-cpp/releases/%252e%252e/x", "https://github.com/N8SDR1/Lyra-SDR-cpp/releases/..%2f..%2fx",
                    "https://github.com/N8SDR1/Lyra-SDR-cpp/releases/%5c..%5cx", "https://github.com/N8SDR1/Lyra-SDR-cpp/releases/./../../x"] {
            #expect(UpdateCheck.page(bad) == UpdateCheck.releasesPage, "\(bad ?? "nil")")
        }
    }

    private func problem(_ status: Int, _ headers: [String: String] = [:], _ body: String = "[]") -> UpdateCheck.Problem? {
        do { _ = try UpdateCheck.release(status: status, headers: headers, body: json(body)); return nil } catch { return error }
    }

    @Test func tellsEachKindOfFailureApart() {
        #expect(problem(403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1000"]) == .rateLimited(until: Date(timeIntervalSince1970: 1000)))
        #expect(problem(429) == .rateLimited(until: nil))
        #expect(problem(403) == .refused(403))
        #expect(problem(404) == .refused(404))
        #expect(problem(200, [:], "<html>") == .unreadable)
        #expect(problem(200, [:], #"{"message":"no"}"#) == .unreadable)
        #expect(problem(200) == .noVersion)
        #expect(problem(200, [:], #"[{"tag_name":"nightly"}]"#) == .noVersion)
    }

    @Test func asksOnceAndSaysNothingAboutTheOperator() async {
        var asked: [URLRequest] = []
        let result = await UpdateCheck.latest { request in
            asked.append(request)
            throw URLError(.notConnectedToInternet)
        }
        #expect(result == .failure(.offline))
        #expect(asked.count == 1)
        #expect(asked.first?.httpMethod == "GET")
        #expect(asked.first?.httpBody == nil)
        #expect(asked.first?.url?.host() == "api.github.com")
        #expect(asked.first?.allHTTPHeaderFields == ["Accept": "application/vnd.github+json", "User-Agent": "update-check"])
    }

    @Test func readsAnAnswerFromTheNetworkSeam() async throws {
        let http = try #require(HTTPURLResponse(url: UpdateCheck.api, statusCode: 200, httpVersion: nil, headerFields: nil))
        let result = await UpdateCheck.latest { _ in (Data(#"[{"tag_name":"v0.26.0"}]"#.utf8), http) }
        #expect(try result.get().version.description == "0.26.0")
        #expect(try result.get().page == UpdateCheck.releasesPage)
    }

    @Test func saysWhatTheAnswerMeans() throws {
        func answer(_ tag: String, _ mine: String) throws -> UpdateCheck.Answer {
            UpdateCheck.answer(.success(.init(version: try #require(V(tag)), page: UpdateCheck.releasesPage)), builtOn: mine)
        }
        let newer = try answer("v0.26.0", "0.25.46")
        #expect(newer.title == "Lyra 0.26.0 is out")
        #expect(newer.text.contains("newest release of the original Lyra is 0.26.0"))
        #expect(newer.text.contains("built on Lyra 0.25.46"))
        #expect(newer.text.contains("only when you rebuild it"))
        #expect(try answer("v0.25.46", "0.25.46").title == "Lyra 0.25.46 is the newest")
        #expect(try answer("v0.25.40", "0.25.46").title == "Lyra Glass is ahead of the newest Lyra")
        #expect(try answer("v0.25.40", "?").title == "The newest Lyra is 0.25.40")
        for p in [UpdateCheck.Problem.offline, .rateLimited(until: nil), .refused(500), .unreadable, .noVersion] {
            let a = UpdateCheck.answer(.failure(p), builtOn: "0.25.46")
            #expect(a.title == "Could not check for updates")
            #expect(a.text.contains("built on Lyra 0.25.46"))
            #expect(a.page == UpdateCheck.releasesPage)
        }
        #expect(UpdateCheck.answer(.failure(.rateLimited(until: .now)), builtOn: "0.25.46", time: { _ in "3 PM" }).text.contains("after 3 PM"))
    }
}

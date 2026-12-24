import XCTest
@testable import Observatory

/// Engine alerts become notifications (mapping D8): own call spotted, weather, clock drift, and
/// the weather chime as a sound alone.
final class AlertDeliveryTests: XCTestCase {
    func testTextAlertsNotify() {
        let spotted = ConsoleAlert(kind: "ownCall", title: "You've been spotted!",
                                   body: "N9BC spotted on 14.025 MHz CW", sound: false)
        XCTAssertEqual(AlertDelivery.of(spotted),
                       .notify(title: "You've been spotted!", body: "N9BC spotted on 14.025 MHz CW", sound: false))
        let drift = ConsoleAlert(kind: "timeSync", title: "PC clock drift", body: "Network time (pool):\n+0.1 s",
                                 sound: false)
        XCTAssertEqual(AlertDelivery.of(drift),
                       .notify(title: "PC clock drift", body: "Network time (pool):\n+0.1 s", sound: false))
    }

    func testTheChimeIsASoundAlone() {
        XCTAssertEqual(AlertDelivery.of(ConsoleAlert(kind: "chime", title: "", body: "", sound: true)), .chime)
    }

    func testSilentEmptyAlertIsDropped() {
        XCTAssertNil(AlertDelivery.of(ConsoleAlert(kind: "chime", title: "", body: "", sound: false)))
    }

    func testBodyWithoutTitleIsNamedForTheApp() {
        XCTAssertEqual(AlertDelivery.of(ConsoleAlert(kind: "weather", title: "", body: "Wind", sound: true)),
                       .notify(title: "Lyra Mac Edition", body: "Wind", sound: true))
    }
}

@MainActor
private final class RecordingPoster: NotificationPosting {
    var calls: [String] = []
    func post(title: String, body: String, sound: Bool) { calls.append("post \(title) | \(body) | \(sound)") }
    func chime() { calls.append("chime") }
}

@MainActor
final class AlertNotifierTests: XCTestCase {
    func testWeatherNoticeThenChime() {
        let poster = RecordingPoster()
        let notifier = AlertNotifier(poster: poster)
        notifier.handle(ConsoleAlert(kind: "weather", title: "⚡ Lightning detected nearby",
                                     body: "Closest strike ~12 km", sound: false))
        notifier.handle(ConsoleAlert(kind: "chime", title: "", body: "", sound: true))
        notifier.handle(ConsoleAlert(kind: "chime", title: "", body: "", sound: false))
        XCTAssertEqual(poster.calls, ["post ⚡ Lightning detected nearby | Closest strike ~12 km | false", "chime"])
    }
}

/// The permission is read for every alert: allowed posts, never-asked asks, turned-off posts
/// nothing (it only plays the sound).
final class NotificationPermissionStepTests: XCTestCase {
    func testEachStatus() {
        XCTAssertEqual(NotificationPermissionStep.of(.authorized), .post)
        XCTAssertEqual(NotificationPermissionStep.of(.provisional), .post)
        XCTAssertEqual(NotificationPermissionStep.of(.notDetermined), .ask)
        XCTAssertEqual(NotificationPermissionStep.of(.denied), .blocked)
    }
}

final class AboutModelTests: XCTestCase {
    func testShowsBundleVersionAndCodename() {
        let m = AboutModel(info: ["CFBundleShortVersionString": "0.25.46"], codename: "Jugum")
        XCTAssertEqual(m.name, "Lyra Mac Edition")
        XCTAssertEqual(m.version, "0.25.46")
        XCTAssertEqual(m.versionLine, "Version 0.25.46 \u{201C}Jugum\u{201D}")
    }

    func testMissingVersionAndCodename() {
        XCTAssertEqual(AboutModel(info: ["CFBundleDisplayName": "Lyra Glass"], codename: "").name, "Lyra Glass")
        let m = AboutModel(info: nil, codename: "")
        XCTAssertEqual(m.name, "Lyra Mac Edition")
        XCTAssertEqual(m.versionLine, "Version ?")
    }

    func testCreditsRickLangford() {
        let m = AboutModel(info: ["CFBundleDisplayName": "Lyra Glass"], codename: "")
        XCTAssertEqual(m.creditLine, "Built on Lyra by Rick Langford (N8SDR)")
        XCTAssertEqual(m.thanksLine, "Lyra Glass exists because of Rick's hard work. Rick created Lyra, the SDR "
            + "transceiver it is built on, and SDRLoggerPlus, the logbook it carries, with their contributors.")
        XCTAssertEqual(m.copyrightLine, "Copyright \u{00A9} 2026 Rick Langford (N8SDR) and Lyra contributors. "
            + "GPL v3 or later, with no warranty.")
        XCTAssertTrue(AboutModel(info: nil, codename: "").thanksLine.hasPrefix("Lyra Mac Edition exists because"))
    }
}

@MainActor
final class LogRevealerTests: XCTestCase {
    func testRevealsTheEnginesLogFile() {
        var revealed: [URL] = []
        let r = LogRevealer(path: { "/tmp/lyra-test/lyra.log" }, reveal: { revealed = $0 })
        XCTAssertTrue(r.isAvailable)
        r.revealLog()
        XCTAssertEqual(revealed, [URL(fileURLWithPath: "/tmp/lyra-test/lyra.log")])
    }

    func testNoLogFileRevealsNothing() {
        var calls = 0
        for path: String? in [nil, ""] {
            let r = LogRevealer(path: { path }, reveal: { _ in calls += 1 })
            XCTAssertFalse(r.isAvailable)
            r.revealLog()
        }
        XCTAssertEqual(calls, 0)
    }
}

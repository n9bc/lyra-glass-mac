import XCTest
@testable import Observatory

final class BandTimelineMoveTests: XCTestCase {
    private func move(_ seconds: Double, active: Bool = false, fromFile: Bool = false) -> BandTimelineMove {
        .to(seconds, length: 180, near: 6, active: active, fromFile: fromFile)
    }

    func testAClickAtNowWhileLiveDoesNothing() {
        XCTAssertEqual(move(180), .stay)
        XCTAssertEqual(move(174), .stay)
        XCTAssertEqual(move(173), .rewind(7))
        XCTAssertEqual(move(0), .rewind(180))
    }

    func testMovingToNowInARewindGoesLive() {
        XCTAssertEqual(move(180, active: true), .goLive)
        XCTAssertEqual(move(174, active: true), .goLive)
        XCTAssertEqual(move(173, active: true), .seek(173))
        XCTAssertEqual(move(0, active: true), .seek(0))
    }

    /// A recording's end is not now; its last seconds can be heard.
    func testARecordingPlaysToItsEnd() {
        XCTAssertEqual(move(178, active: true, fromFile: true), .seek(178))
    }

    /// With only a few seconds kept, the far end still rewinds.
    func testAShortHistoryCanStillBeRewound() {
        XCTAssertEqual(BandTimelineMove.to(0, length: 4, near: 0.2, active: false, fromFile: false), .rewind(4))
    }
}

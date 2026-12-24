import XCTest
@testable import Observatory

final class TerrainSTFTTests: XCTestCase {
    private func sine(_ hz: Double, count: Int = 4096, rate: Double = 48_000) -> [Float] {
        (0..<count).map { Float(0.5 * sin(2 * Double.pi * hz * Double($0) / rate)) }
    }

    func testToneLandsInRightPoint() {
        var stft = TerrainSTFT()
        let x = sine(1000)
        let row = x.withUnsafeBufferPointer { stft.row(from: $0) }
        let peak = row.indices.max { row[$0] < row[$1] }!
        XCTAssertTrue(abs(peak - 67) <= 1, "peak at \(peak)")
    }

    /// Over 500-1500 Hz, 1 kHz is the middle point (100 of 201).
    func testMinHzMovesTheAxis() {
        var stft = TerrainSTFT(minHz: 500, maxHz: 1_500)
        let x = sine(1000)
        let row = x.withUnsafeBufferPointer { stft.row(from: $0) }
        let peak = row.indices.max { row[$0] < row[$1] }!
        XCTAssertTrue(abs(peak - 100) <= 1, "peak at \(peak)")
    }

    /// On a wide filter's axis (0-11 kHz: 55 Hz, nearly five bins, per point) a tone between two
    /// points falls in the window's nulls at both; each point takes the peak bin of its span, so
    /// the tone still reads at its level (a 0.5-amplitude sine on a bin: -6 dBFS).
    func testAToneBetweenWidePointsKeepsItsLevel() {
        var stft = TerrainSTFT(minHz: 0, maxHz: 11_000)
        // 1125 Hz is FFT bin 96, between points 20 (1100 Hz) and 21 (1155 Hz).
        let x = sine(1_125)
        let row = x.withUnsafeBufferPointer { stft.row(from: $0) }
        let peak = row.indices.max { row[$0] < row[$1] }!
        XCTAssertEqual(row[peak], -6.02, accuracy: 0.3)
        XCTAssertTrue((20...21).contains(peak), "peak at \(peak)")
    }

    func testSilenceIsFloor() {
        var stft = TerrainSTFT()
        let x = [Float](repeating: 0, count: 4096)
        let row = x.withUnsafeBufferPointer { stft.row(from: $0) }
        XCTAssertTrue(row.allSatisfy { $0 <= -100 })
    }

    func testRowLengthIs201() {
        var stft = TerrainSTFT()
        let x = sine(500)
        let row = x.withUnsafeBufferPointer { stft.row(from: $0) }
        XCTAssertEqual(row.count, 201)
    }

    func testHistoryKeeps30NewestFirst() {
        var h = TerrainHistory()
        for i in 0..<35 { h.push([Float(i)]) }
        XCTAssertEqual(h.grid.count, 30)
        XCTAssertEqual(h.grid.first, [34])
        XCTAssertEqual(h.grid.last, [5])
        h.reset()
        XCTAssertTrue(h.grid.isEmpty)
    }

    func testRingReadsLatest() {
        let ring = AudioRing()
        let a = (0..<10_000).map { Float($0) }
        let b = (10_000..<12_000).map { Float($0) }
        a.withUnsafeBufferPointer { ring.append($0) }
        b.withUnsafeBufferPointer { ring.append($0) }
        var out = [Float](repeating: -1, count: 4096)
        let n = out.withUnsafeMutableBufferPointer { ring.read(latest: 4096, into: $0) }
        XCTAssertEqual(n, 4096)
        XCTAssertEqual(out, (7_904..<12_000).map { Float($0) })
        ring.reset()
        let m = out.withUnsafeMutableBufferPointer { ring.read(latest: 4096, into: $0) }
        XCTAssertEqual(m, 0)
    }

    func testRingConcurrentAppendReadIsSafe() {
        let ring = AudioRing()
        let done = expectation(description: "reader")
        let start = Date()
        DispatchQueue.global().async {
            var buf = [Float](repeating: 0, count: 4096)
            while Date().timeIntervalSince(start) < 0.5 {
                let n = buf.withUnsafeMutableBufferPointer { ring.read(latest: 4096, into: $0) }
                XCTAssertTrue((0...4096).contains(n))
            }
            done.fulfill()
        }
        let chunk = [Float](repeating: 0.25, count: 480)
        while Date().timeIntervalSince(start) < 0.5 {
            chunk.withUnsafeBufferPointer { ring.append($0) }
        }
        wait(for: [done], timeout: 5)
    }
}

extension TerrainSTFTTests {
    /// The in-place vDSP steps carry no state between rows: the same input gives the same row
    /// every time, and a different input in between does not leak into the next row.
    func testRepeatedRowsAreIdenticalAndStateless() {
        var stft = TerrainSTFT()
        let a = sine(1000), b = sine(2000)
        let first = a.withUnsafeBufferPointer { stft.row(from: $0) }
        for _ in 0..<50 {
            _ = b.withUnsafeBufferPointer { stft.row(from: $0) }
            let again = a.withUnsafeBufferPointer { stft.row(from: $0) }
            XCTAssertEqual(again, first)
        }
        let peak = first.indices.max { first[$0] < first[$1] }!
        XCTAssertTrue(abs(peak - 67) <= 1)
        // 750 Hz sits exactly on FFT bin 64 (and point 50): a 0.5-amplitude sine reads -6 dBFS.
        let onBin = sine(750)
        let row = onBin.withUnsafeBufferPointer { stft.row(from: $0) }
        XCTAssertEqual(row[50], -6.02, accuracy: 0.3)
    }
}

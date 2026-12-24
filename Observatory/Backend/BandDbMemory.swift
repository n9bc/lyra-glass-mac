import Foundation

/// The Main spectrum's manual dB range, remembered per band. The engine keeps one receive range
/// for every band, so a range that fits a noisy low band leaves 10 m's floor off the bottom (and
/// the other way round). This watches the engine state: a range change on a band is recorded for
/// that band, and arriving on a band with a recorded range asks for it back.
///
/// Auto-fit and transmit are left alone: auto ignores the manual range, and on the air the engine
/// shows its TX range. Outside the amateur bands (no band name) nothing is recorded or restored.
/// Console-side only (`UserDefaults`); the engine's own prefs are untouched.
struct BandDbMemory: Sendable {
    struct Range: Codable, Equatable, Sendable {
        var floor: Double
        var ceiling: Double
    }

    nonisolated static let defaultsKey = "console.display.spectrumDbRangeByBand"
    /// How long a restore may take to show in the engine state before changes count again.
    nonisolated static let restoreTimeout: TimeInterval = 1
    /// Ranges closer than this are the same (the engine stores doubles; prefs round-trip them).
    nonisolated static let tolerance = 0.01

    private(set) var ranges: [String: Range]
    private var lastBand: String?
    /// A restore asked for and not yet seen in the engine state: until it shows (or times out),
    /// the range still on screen is the old band's and must not be recorded for the new one.
    private var pending: (range: Range, since: Date)?

    nonisolated init(ranges: [String: Range] = [:]) {
        self.ranges = ranges
    }

    /// Feeds one engine state. Returns the range to send when the band changed to one with a
    /// recorded range that is not already showing.
    nonisolated mutating func observe(band: String, range: Range, auto: Bool, transmitting: Bool,
                                      now: Date) -> Range? {
        guard !transmitting else { return nil }
        guard !band.isEmpty else { lastBand = band; pending = nil; return nil }

        if band != lastBand {
            lastBand = band
            pending = nil
            guard !auto else { return nil }
            if let saved = ranges[band] {
                let want = Self.clamped(saved)
                guard !Self.same(want, range) else { return nil }
                pending = (want, now)
                return want
            }
            ranges[band] = range
            return nil
        }

        if let p = pending {
            if Self.same(p.range, range) || now.timeIntervalSince(p.since) > Self.restoreTimeout {
                pending = nil
            } else {
                return nil
            }
        }
        guard !auto else { return nil }
        if let old = ranges[band], Self.same(old, range) { return nil }
        ranges[band] = range
        return nil
    }

    nonisolated static func same(_ a: Range, _ b: Range) -> Bool {
        abs(a.floor - b.floor) < tolerance && abs(a.ceiling - b.ceiling) < tolerance
    }

    nonisolated static func clamped(_ r: Range) -> Range {
        let c = SpectrumGestureModel.clampedDbRange(floor: r.floor, ceiling: r.ceiling)
        return Range(floor: c.floor, ceiling: c.ceiling)
    }

    // MARK: - Persistence

    nonisolated static func load(from defaults: UserDefaults) -> [String: Range] {
        guard let data = defaults.data(forKey: defaultsKey),
              let r = try? JSONDecoder().decode([String: Range].self, from: data) else { return [:] }
        return r
    }

    nonisolated static func save(_ ranges: [String: Range], to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(ranges) else { return }
        defaults.set(data, forKey: defaultsKey)
    }
}

import Foundation

/// Compass arithmetic, in degrees.
enum Heading {
    /// Into 0..<360. Controllers may report -75 for 285.
    static func normalized(_ degrees: Double) -> Double {
        let r = degrees.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }

    /// The turn between two headings the short way round, 0...180.
    static func difference(_ a: Double, _ b: Double) -> Double {
        let d = normalized(a - b)
        return min(d, 360 - d)
    }

    /// The same heading as an angle near `angle`, so a needle goes from 350 on to 370, not back to 10.
    static func unwrapped(_ heading: Double, near angle: Double) -> Double {
        angle + (heading - angle).remainder(dividingBy: 360)
    }

    /// "NE" and the like, of sixteen.
    static func compassPoint(_ heading: Double) -> String {
        let names = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
        return names[Int((normalized(heading) / 22.5).rounded()) % 16]
    }

    /// The whole degree a point on a compass of this radius aims at. Nil in the very middle, where a small slip
    /// is a big turn, and well outside the rim, which is how to call it off.
    static func aimed(at point: CGPoint, radius: CGFloat) -> Double? {
        let x = point.x - radius, y = radius - point.y, out = hypot(x, y) / max(radius, 1)
        guard out > 0.12, out < 1.2 else { return nil }
        return normalized((atan2(x, y) * 180 / .pi).rounded())
    }
}

/// Which way round the world to point.
enum BeamPath: Sendable, CaseIterable {
    case short, long

    /// The heading for this path, given the short path's.
    func heading(short bearing: Double) -> Double {
        Heading.normalized(self == .short ? bearing : bearing + 180)
    }
}

/// What is said to a rotator controller. The raw values are the settings' names.
enum RotatorProtocol: String, Sendable {
    /// Hamlib's rotctld.
    case rotctld
    /// microHAM ARCO: GS-232A over TCP.
    case arco = "arco_tcp"

    /// The heading as the controller gives it, or nil when it gave none.
    func heading(from channel: some LineChannel, _ timing: DeviceTiming = .init()) async throws -> Double? {
        await channel.drain()
        switch self {
        case .rotctld:
            // A bare LF: some controllers take a CR as a line end of its own and answer twice.
            try await channel.send("p\n")
            guard let line = await channel.nextLine(within: timing.rotatorReply) else { return nil }
            // The elevation, which azimuth-only controllers leave out.
            _ = await channel.nextLine(within: timing.trailing)
            guard let degrees = Double(line.trimmed), degrees.isFinite else { return nil }
            return degrees
        case .arco:
            try await channel.send("C2\r")
            guard let line = await channel.nextLine(within: timing.rotatorReply) else { return nil }
            // "+0270+0000": azimuth, then elevation.
            return line.firstMatch(of: #/[+\-]?[0-9]{3,4}/#).flatMap { Double($0.output) }
        }
    }

    /// `heading` is 0..<360.
    func turn(to heading: Double, over channel: some LineChannel, _ timing: DeviceTiming = .init()) async throws {
        switch self {
        case .rotctld: try await command("P \(String(format: "%.1f", heading)) 0\n", over: channel, timing)
        case .arco: try await channel.send("M\(String(format: "%03d", Int(heading)))\r")
        }
    }

    func stop(over channel: some LineChannel, _ timing: DeviceTiming = .init()) async throws {
        switch self {
        case .rotctld: try await command("S\n", over: channel, timing)
        case .arco: try await channel.send("S\r")
        }
    }

    /// Sends a rotctld command and reads its "RPRT 0"; a negative number there is an error.
    private func command(_ text: String, over channel: some LineChannel, _ timing: DeviceTiming) async throws {
        await channel.drain()
        try await channel.send(text)
        if let answer = await channel.nextLine(within: timing.rotatorReply), answer.hasPrefix("RPRT -") {
            throw DeviceError.refused(answer)
        }
    }
}

private extension DeviceTiming {
    var rotatorReply: Duration { reply ?? .seconds(2) }
}

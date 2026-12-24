// Lyra Glass colour schemes: one accent for whatever is switched on, a barely tinted dark glass,
// and spectrum colours (low signals to high) that lead up to that accent. Cards never get colours of their own.
import SwiftUI

enum LyraScheme: String, CaseIterable {
    case ice = "Ice", cobalt = "Cobalt", aurora = "Aurora", nebula = "Nebula", volt = "Volt", amber = "Amber", carbon = "Carbon", yaesu = "Yaesu", packers = "Green and Gold"

    private struct Look { let accent: UInt32, glassTop: UInt32, glassBottom: UInt32, stops: [(Double, UInt32)] }
    private var look: Look {
        switch self {
        case .ice: Look(accent: 0x7ADCEB, glassTop: 0x3B3B3B, glassBottom: 0x171717,
                        stops: [(0, 0x05080F), (0.25, 0x0E2A4A), (0.55, 0x2C86B8), (0.8, 0x7ADCEB), (1, 0xF2FDFF)])
        case .cobalt: Look(accent: 0x4F8CFF, glassTop: 0x333A48, glassBottom: 0x12151D,
                           stops: [(0, 0x04060F), (0.25, 0x132868), (0.55, 0x3672F2), (0.8, 0x84B2FF), (1, 0xF2F7FF)])
        case .aurora: Look(accent: 0x4FD9A0, glassTop: 0x303C36, glassBottom: 0x111714,
                           stops: [(0, 0x040A08), (0.25, 0x0A3527), (0.55, 0x169A63), (0.8, 0x4FD9A0), (1, 0xF0FFF2)])
        case .nebula: Look(accent: 0xB9A2FF, glassTop: 0x393545, glassBottom: 0x15131C,
                           stops: [(0, 0x07060F), (0.25, 0x2A1F5E), (0.55, 0x8264E4), (0.8, 0xC3AFFF), (1, 0xF8F5FF)])
        case .volt: Look(accent: 0xC6F432, glassTop: 0x3A3D30, glassBottom: 0x15170F,
                         stops: [(0, 0x080A03), (0.25, 0x263206), (0.55, 0x6E9410), (0.8, 0xC6F432), (1, 0xFAFFE0)])
        case .amber: Look(accent: 0xF6B450, glassTop: 0x3E3934, glassBottom: 0x191613,
                          stops: [(0, 0x0B0705), (0.25, 0x40200C), (0.55, 0xB8621A), (0.8, 0xF6B450), (1, 0xFFF6E0)])
        // From photos of the FTDX10: near-black panel, white digits, blue for what is selected, and a scope
        // that runs from blue up to red.
        case .yaesu: Look(accent: 0x7478FF, glassTop: 0x2A2B30, glassBottom: 0x0B0B0E,
                          stops: [(0, 0x030308), (0.25, 0x17176E), (0.5, 0x4A48F0), (0.8, 0xE8263C), (1, 0xFFDCD2)])
        // Green Bay's colors for a dark room: the green only in the glass, and gold for what is switched on.
        case .packers: Look(accent: 0xE0A93A, glassTop: 0x22332C, glassBottom: 0x0B1512,
                            stops: [(0, 0x040A08), (0.25, 0x12302A), (0.55, 0x2F6B57), (0.8, 0xD9A032), (1, 0xFFF3D6)])
        case .carbon: Look(accent: 0xE6E8EB, glassTop: 0x363636, glassBottom: 0x121212,
                           stops: [(0, 0x070707), (0.25, 0x2B2C2E), (0.55, 0x808388), (0.8, 0xC9CCD1), (1, 0xFFFFFF)])
        }
    }
    private var stops: [(Double, UInt32)] { look.stops }
    private static func rgb(_ v: UInt32) -> Color {
        Color(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
    var accent: Color { Self.rgb(look.accent) }
    /// Fills a level: the scheme's own accent, deepening towards the bottom.
    var levelFill: LinearGradient { LinearGradient(colors: [accent.opacity(0.9), Self.rgb(stops[2].1).opacity(0.75)], startPoint: .top, endPoint: .bottom) }
    var glassTop: Color { Self.rgb(look.glassTop) }
    var glassBottom: Color { Self.rgb(look.glassBottom) }
    /// Behind every card: halfway between the two, which is how the short Band Conditions card always looked.
    var card: Color {
        func middle(_ shift: UInt32) -> Double { Double((look.glassTop >> shift & 255) + (look.glassBottom >> shift & 255)) / 510 }
        return Color(.sRGB, red: middle(16), green: middle(8), blue: middle(0))
    }

    /// Behind every box you type in. Cobalt's was measured on screen from the system's own box in the CW Console;
    /// the rest are the same step up from their glass's bottom, about 5% white.
    var textBox: Color {
        let shade: UInt32 = switch self {
        case .ice: 0x232323
        case .cobalt: 0x1E222A
        case .aurora: 0x1E2321
        case .nebula: 0x222028
        case .volt: 0x22231C
        case .amber: 0x252320
        case .carbon: 0x1F1F1F
        case .yaesu: 0x18181B
        case .packers: 0x18211F
        }
        return Self.rgb(shade)
    }

    var loggerLook: LoggerLook.Scheme { .init(accent: accent, glassTop: glassTop, glassBottom: glassBottom, textBox: textBox) }

    /// 256 RGB entries, the form Lyra's live waterfall already takes (`WaterfallColors.lut`).
    static let tables: [LyraScheme: [UInt8]] = Dictionary(uniqueKeysWithValues: allCases.map { p in
        let s = p.stops
        return (p, (0..<256).flatMap { i -> [UInt8] in
            let t = Double(i) / 255, hi = max(1, s.firstIndex { $0.0 >= t } ?? s.count - 1)
            let (a, b) = (s[hi - 1], s[hi]), k = (t - a.0) / (b.0 - a.0)
            return [16, 8, 0].map { shift in
                let x = Double((a.1 >> UInt32(shift)) & 255), y = Double((b.1 >> UInt32(shift)) & 255)
                return UInt8(x + (y - x) * k)
            }
        })
    })
    var table: [UInt8] { Self.tables[self]! }

    /// The Audio Terrain's own ramp: the scheme's hue, but richer than the waterfall's. The low end is
    /// colored rather than black, so the ground shows against the dark glass, and the peaks glow.
    var terrainStops: [GradientStop] {
        let colors: [UInt32] = switch self {
        case .ice: [0x0A3B7A, 0x1583C9, 0x35D6F5, 0xA8F4FF, 0xFFFFFF]
        case .cobalt: [0x10239C, 0x1F55FF, 0x3FA0FF, 0x9AD8FF, 0xFFFFFF]
        case .aurora: [0x3B2A8C, 0x0E9C84, 0x33F0A0, 0xB4FFB0, 0xFFFFFF]
        case .nebula: [0x35188F, 0x7A3BFF, 0xC05CFF, 0xFF9AF0, 0xFFFFFF]
        case .volt: [0x1F5A12, 0x5FB010, 0xC6F432, 0xF6FF8A, 0xFFFFFF]
        case .amber: [0x7A1F0A, 0xD9480F, 0xFF9A1F, 0xFFD66B, 0xFFF8E0]
        case .carbon: [0x2E3238, 0x6B727C, 0xB4BCC6, 0xE8ECF0, 0xFFFFFF]
        case .packers: [0x123F33, 0x1F7A5C, 0xE0A93A, 0xFFD36B, 0xFFF8E6]
        case .yaesu: [0x1A1AA8, 0x4A48FF, 0xB040E0, 0xFF2F45, 0xFFD0C0]
        }
        return Self.ramp(colors)
    }

    /// Blue for the lowest levels, white in the middle and red for the peaks. The terrain's own scale follows the
    /// audio, so quiet and loud sound both run through all of it.
    static let redWhiteBlue = ramp([0x0A1E9E, 0x1F4FFF, 0xFFFFFF, 0xFF2B2B, 0xD00018], at: [0, 0.28, 0.5, 0.72, 1])

    private static func ramp(_ colors: [UInt32], at places: [Float] = [0, 0.28, 0.55, 0.8, 1]) -> [GradientStop] {
        zip(places, colors).map { p, c in
            GradientStop(position: p, rgba: SIMD4(Float(c >> 16 & 255) / 255, Float(c >> 8 & 255) / 255, Float(c & 255) / 255, 1))
        }
    }

    /// The five stops of Lyra's Metal trace. They start partway up the ramp, whose dark end would hide the noise.
    var traceStops: [GradientStop] {
        (0..<5).map { i in
            let p = Double(i) / 4, at = Int((0.45 + 0.5 * p) * 255) * 3, c = table
            return GradientStop(position: Float(p), rgba: SIMD4(Float(c[at]) / 255, Float(c[at + 1]) / 255, Float(c[at + 2]) / 255, 1))
        }
    }
}

import SwiftUI

/// A gradient stop shared by SwiftUI gradients and the Metal spectrum shader.
struct GradientStop: Equatable {
    let position: Float
    let rgba: SIMD4<Float>
}

/// Neon design-system tokens for Observatory.
enum LyraDS {
    /// Lyra Glass's one-accent scheme (`LoggerLook`) replaces the neon set while it is on: what is lit takes
    /// the accent, trouble is red, and the rest are greys.
    enum Palette {
        static func schemed(_ own: Color, _ glass: @autoclosure () -> Color? = nil) -> Color {
            guard let scheme = LoggerLook.shared.scheme else { return own }
            return glass() ?? scheme.accent
        }

        static var electricBlue: Color { schemed(Color(hex: "#2E6BFF")) }
        static var cyan: Color { schemed(Color(hex: "#00E5FF")) }
        static var purple: Color { schemed(Color(hex: "#8B5CF6"), Color(white: 0.7)) }
        static var magenta: Color { schemed(Color(hex: "#FF2BD6"), Color(white: 0.7)) }
        static var pink: Color { schemed(Color(hex: "#FF5C8A"), LoggerStyle.red) }
        static var yellow: Color { schemed(Color(hex: "#FFD23F"), Color(white: 0.85)) }
        static var green: Color { schemed(Color(hex: "#2BFF88")) }

        static var void: Color { schemed(Color(hex: "#05060B"), Color(hex: "#0B0B0C")) }
        static var surface: Color { schemed(Color(hex: "#0B0D17"), .white.opacity(0.07)) }
        static var surfaceElevated: Color { schemed(Color(hex: "#131628"), .white.opacity(0.1)) }
        /// Behind a console panel. In Lyra Glass it is only an outline, so that the card's own shade shows.
        static var panelFill: Color { schemed(Color(hex: "#0B0D17"), .clear) }

        static var textPrimary: Color { schemed(Color(hex: "#EAF2FF"), .white) }
        static var textMuted: Color { schemed(Color(hex: "#8A93B2"), .white.opacity(0.65)) }
        static var textDim: Color { schemed(Color(hex: "#4F5675"), .white.opacity(0.45)) }

        static let border = Color.white.opacity(0.08)

        // Console tokens (native console mockup).
        static let vfoTop = Color(hex: "#0F1427")
        static let vfoBottom = Color(hex: "#080A14")
        static let vfoBorder = Color(hex: "#78A0FF").opacity(0.16)
        static let vfoBorderHighlight = Color(hex: "#00E5FF").opacity(0.32)
        static let vfoGlowHighlight = Color(hex: "#00E5FF").opacity(0.06)
        static let vfoInnerHighlight = Color.white.opacity(0.05)
        static var chipFill: Color { surfaceElevated }
        /// Behind a box you type in; in Lyra Glass, the logbook's.
        static var textBox: Color { schemed(Color(hex: "#131628"), LoggerStyle.textBox) }
        static var segmentOff: Color { schemed(Color(hex: "#1A1E33"), .white.opacity(0.13)) }
        static var freqGlow: Color { schemed(Color(hex: "#E4FCFF"), .white) }
        static var freqSub: Color { schemed(Color(hex: "#A3ACC8"), .white.opacity(0.65)) }
        static let txFill = Color(hex: "#E8335F")
        static let txText = Color.white
        static let moxHint = Color(hex: "#FF9DB8")
        static var moxIdleFill: Color { pink.opacity(0.06) }
        static var meterTrack: Color { schemed(Color(hex: "#171A2E"), .white.opacity(0.13)) }

        static let panelBorder = Color.white.opacity(0.07)
        static let chipBorder = Color.white.opacity(0.09)
        static var chipText: Color { schemed(Color(hex: "#B7C0DE"), .white.opacity(0.85)) }
        static var chipSubText: Color { schemed(Color(hex: "#C4B0FF"), .white.opacity(0.7)) }
        static var chipDimText: Color { schemed(Color(hex: "#5E6688"), .white.opacity(0.45)) }
        static var chipDimFill: Color { schemed(Color(hex: "#0F1220"), .white.opacity(0.05)) }
        static var vchipFill: Color { schemed(Color(hex: "#0B0E1B"), .white.opacity(0.08)) }
        static let vchipBorder = Color.white.opacity(0.13)
        static var zeroBeatTrack: Color { schemed(Color(hex: "#171A2E"), .white.opacity(0.13)) }
        static let sBoxBorder = Color.white.opacity(0.2)
        static let sBoxBorderOff = Color.white.opacity(0.12)
        static var barFill: Color { schemed(Color(hex: "#080A12"), Color(hex: "#0B0B0C")) }
        static let barBorder = Color.white.opacity(0.06)
        /// Sample waterfall ground (mockup #071036).
        static let waterfallGround = Color(hex: "#071036")

        private static func stop(_ position: Float, _ hex: UInt32) -> GradientStop {
            GradientStop(
                position: position,
                rgba: SIMD4<Float>(
                    Float((hex >> 16) & 0xFF) / 255,
                    Float((hex >> 8) & 0xFF) / 255,
                    Float(hex & 0xFF) / 255,
                    1))
        }

        /// Single source of truth for the spectrum colour ramp (SwiftUI and Metal).
        static let spectrumStops: [GradientStop] = [
            stop(0.0, 0x2E6BFF),
            stop(0.3, 0x00E5FF),
            stop(0.55, 0x8B5CF6),
            stop(0.8, 0xFF2BD6),
            stop(1.0, 0xFFD23F),
        ]

        /// Linear interpolation across `stops` (assumed sorted by position); `t` is clamped to 0...1.
        static func sample(_ stops: [GradientStop], at t: Float) -> SIMD4<Float> {
            guard let first = stops.first, let last = stops.last else { return .zero }
            let t = min(max(t, 0), 1)
            if t <= first.position { return first.rgba }
            if t >= last.position { return last.rgba }
            for i in 1..<stops.count where t <= stops[i].position {
                let a = stops[i - 1]
                let b = stops[i]
                let span = b.position - a.position
                if span <= 0 { return b.rgba }
                let f = (t - a.position) / span
                return a.rgba + (b.rgba - a.rgba) * f
            }
            return last.rgba
        }

        static var spectrumGradient: Gradient {
            Gradient(stops: spectrumStops.map {
                Gradient.Stop(
                    color: Color(.sRGB,
                                 red: Double($0.rgba.x), green: Double($0.rgba.y),
                                 blue: Double($0.rgba.z), opacity: Double($0.rgba.w)),
                    location: CGFloat($0.position))
            })
        }
    }

    enum Space {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
    }

    enum Radius {
        static let sm: CGFloat = 6
        static let md: CGFloat = 10
        static let lg: CGFloat = 16
    }

    enum Motion {
        static let standard: Animation = .spring(response: 0.3, dampingFraction: 0.8)
    }

    enum Font {
        static func frequency(size: CGFloat) -> SwiftUI.Font {
            .system(size: size, weight: .medium, design: .monospaced).monospacedDigit()
        }

        static func label(size: CGFloat) -> SwiftUI.Font {
            .system(size: size, weight: .semibold, design: .default)
        }
    }
}

extension View {
    /// Two stacked neon shadows (radius/2 at 0.9, radius at 0.5); no-op when `active` is false.
    @ViewBuilder
    func neonGlow(_ color: Color, radius: CGFloat = 8, active: Bool = true) -> some View {
        if active, LoggerLook.shared.scheme == nil {
            self
                .shadow(color: color.opacity(0.9), radius: radius / 2)
                .shadow(color: color.opacity(0.5), radius: radius)
        } else {
            self
        }
    }
}

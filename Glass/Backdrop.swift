// Lyra Glass: the pictures a layout can put behind the cards. Drawn once in the color scheme's own colors, dark
// enough to read over, and still, so they cost nothing while the radio runs.
import SwiftUI

enum Backdrop: String, CaseIterable {
    case aurora, orbit, stadium

    /// How much of the card color stays over a picture, so that it shows through the glass.
    static let cardShare = 0.62
}

/// The same stars every time.
private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return (state ^ (state >> 29)) &* 0xBF58476D1CE4E5B9
    }
}

struct BackdropView: View {
    let picture: Backdrop
    let scheme: LyraScheme

    var body: some View {
        Canvas { c, size in
            if picture != .stadium { stars(c, size) }
            switch picture {
            case .aurora: aurora(c, size)
            case .orbit: orbit(c, size)
            case .stadium: stadium(c, size)
            }
        }
        .background(LinearGradient(colors: [Color(red: 0.01, green: 0.02, blue: 0.05), Color(red: 0.03, green: 0.05, blue: 0.10)],
                                   startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func stars(_ c: GraphicsContext, _ size: CGSize) {
        var dice = Dice(state: 7)
        for _ in 0 ..< Int(size.width * size.height / 3800) {
            let r = pow(Double.random(in: 0 ... 1, using: &dice), 6) * 1.5 + 0.4
            let p = CGPoint(x: .random(in: 0 ... size.width, using: &dice), y: .random(in: 0 ... size.height, using: &dice))
            c.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                   with: .color(.white.opacity(.random(in: 0.25 ... 0.9, using: &dice))))
        }
    }

    /// Three curtains of light, each a row of upright rays along a wave.
    private func aurora(_ c: GraphicsContext, _ size: CGSize) {
        var glow = c
        glow.blendMode = .plusLighter
        glow.addFilter(.blur(radius: 9))
        let violet = Color(red: 0.55, green: 0.35, blue: 0.95)
        for (n, curtain) in [(y: 0.40, tall: 0.42, light: 0.55), (y: 0.66, tall: 0.50, light: 0.48), (y: 0.96, tall: 0.44, light: 0.42)].enumerated() {
            let phase = Double(n) * 2.1
            for x in stride(from: -10.0, to: size.width + 10, by: 7) {
                let t = x / size.width * 2 * .pi
                let foot = size.height * (curtain.y + 0.07 * sin(t * 1.1 + phase) + 0.03 * sin(t * 2.7 + phase * 2))
                let ray = 0.62 + 0.24 * sin(t * 9 + phase) + 0.14 * sin(t * 23 + phase * 3)
                let top = foot - size.height * curtain.tall * ray
                let light = curtain.light * ray
                let shade = Gradient(stops: [.init(color: violet.opacity(0), location: 0), .init(color: violet.opacity(light * 0.55), location: 0.35),
                                             .init(color: scheme.accent.opacity(light), location: 0.86), .init(color: scheme.accent.opacity(0), location: 1)])
                glow.fill(Path(CGRect(x: x, y: top, width: 8, height: foot - top)),
                          with: .linearGradient(shade, startPoint: CGPoint(x: x, y: top), endPoint: CGPoint(x: x, y: foot)))
            }
        }
    }

    /// A football field under the lights on a snowy night, seen from the stands.
    /// Slightly out of focus, so that its lines never compete with the text on the cards.
    private func stadium(_ sharp: GraphicsContext, _ size: CGSize) {
        var c = sharp
        c.addFilter(.blur(radius: 2.5))
        let w = size.width, h = size.height, far = h * 0.56
        let grass = Color(red: 0.04, green: 0.155, blue: 0.11), gold = scheme.accent
        var dice = Dice(state: 12)
        // The far stands, a bowl full of people.
        var bowl = Path()
        bowl.move(to: CGPoint(x: 0, y: h * 0.26))
        bowl.addQuadCurve(to: CGPoint(x: w, y: h * 0.26), control: CGPoint(x: w * 0.5, y: h * 0.40))
        bowl.addLine(to: CGPoint(x: w, y: far)); bowl.addLine(to: CGPoint(x: 0, y: far)); bowl.closeSubpath()
        c.fill(bowl, with: .linearGradient(Gradient(colors: [Color(red: 0.03, green: 0.08, blue: 0.07), Color(red: 0.05, green: 0.12, blue: 0.095)]),
                                           startPoint: CGPoint(x: 0, y: h * 0.26), endPoint: CGPoint(x: 0, y: far)))
        var crowd = c
        crowd.clip(to: bowl)
        for _ in 0 ..< Int(w * h / 420) {
            let p = CGPoint(x: .random(in: 0 ... w, using: &dice), y: .random(in: h * 0.26 ... far, using: &dice)), pick = Double.random(in: 0 ... 1, using: &dice)
            crowd.fill(Path(ellipseIn: CGRect(x: p.x, y: p.y, width: 2.6, height: 2.6)),
                       with: .color((pick < 0.42 ? gold : pick < 0.75 ? Color(red: 0.2, green: 0.5, blue: 0.38) : .white).opacity(0.32)))
        }
        // The field: mown stripes, and yard lines that meet far beyond it.
        func line(_ i: Double, _ y: Double) -> CGPoint { CGPoint(x: w * (0.5 + i * (0.052 + 0.085 * (y - far) / (h - far))), y: y) }
        for i in -12 ..< 12 {
            var stripe = Path()
            stripe.addLines([line(Double(i), far), line(Double(i + 1), far), line(Double(i + 1), h), line(Double(i), h)])
            c.fill(stripe, with: .color(grass.opacity(i.isMultiple(of: 2) ? 1 : 0.78)))
        }
        for i in -12 ... 12 {
            var yard = Path()
            yard.addLines([line(Double(i), far), line(Double(i), h)])
            c.stroke(yard, with: .color(.white.opacity(0.17)), lineWidth: 3)
        }
        c.fill(Path(CGRect(x: 0, y: far - 5, width: w, height: 5)), with: .color(gold.opacity(0.38)))
        // Two hash marks to every yard line, and the light the towers throw on the grass.
        for y in [far + (h - far) * 0.24, far + (h - far) * 0.62] {
            for i in stride(from: -12.0, through: 12, by: 0.2) {
                c.fill(Path(CGRect(x: line(i, y).x - 1, y: y, width: 2, height: 9)), with: .color(.white.opacity(0.12)))
            }
        }
        var glow = c
        glow.blendMode = .plusLighter
        let warm = Color(red: 1, green: 0.93, blue: 0.76)
        func shine(_ p: CGPoint, _ r: Double, _ light: Double) {
            glow.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                      with: .radialGradient(Gradient(colors: [warm.opacity(light), warm.opacity(light * 0.25), .clear]), center: p, startRadius: 0, endRadius: r))
        }
        shine(CGPoint(x: w * 0.5, y: h * 0.80), w * 0.36, 0.08)
        for x in [0.10, 0.36, 0.64, 0.90] {
            let top = CGPoint(x: w * x, y: h * (0.115 + 0.05 * (1 - abs(x - 0.5) * 2)))
            c.fill(Path(CGRect(x: top.x - 2, y: top.y, width: 4, height: h * 0.21)), with: .color(Color(red: 0.10, green: 0.15, blue: 0.14)))
            shine(top, w * 0.13, 0.34)
            for row in 0 ..< 3 { for col in 0 ..< 7 {
                let p = CGPoint(x: top.x + Double(col - 3) * 11, y: top.y + Double(row - 1) * 10)
                c.fill(Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)), with: .color(warm.opacity(0.6)))
            } }
        }
        for _ in 0 ..< Int(w * h / 9000) {
            let r = Double.random(in: 0.8 ... 2.4, using: &dice)
            let p = CGPoint(x: .random(in: 0 ... w, using: &dice), y: .random(in: 0 ... h, using: &dice))
            c.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(.random(in: 0.12 ... 0.36, using: &dice))))
        }
    }

    /// The Earth's edge from orbit, just before sunrise.
    private func orbit(_ c: GraphicsContext, _ size: CGSize) {
        let r = size.width * 1.15, middle = CGPoint(x: size.width * 0.5, y: size.height * 0.60 + r)
        let globe = Path(ellipseIn: CGRect(x: middle.x - r, y: middle.y - r, width: r * 2, height: r * 2))
        let edge = CGPoint(x: size.width * 0.5, y: size.height * 0.60)
        var glow = c
        glow.blendMode = .plusLighter
        // The air above the edge, thinning out into space.
        let air = r * 1.16
        glow.fill(Path(ellipseIn: CGRect(x: middle.x - air, y: middle.y - air, width: air * 2, height: air * 2)),
                  with: .radialGradient(Gradient(colors: [scheme.accent.opacity(0.5), scheme.accent.opacity(0.13), .clear]),
                                        center: middle, startRadius: r, endRadius: air))
        c.fill(globe, with: .radialGradient(Gradient(stops: [.init(color: Color(red: 0.01, green: 0.03, blue: 0.08), location: 0),
                                                             .init(color: Color(red: 0.02, green: 0.07, blue: 0.16), location: 0.5),
                                                             .init(color: scheme.accent.opacity(0.55), location: 1)]),
                                            center: middle, startRadius: r * 0.80, endRadius: r))
        c.stroke(globe, with: .color(.white.opacity(0.55)), lineWidth: 1.5)
        glow.fill(Path(ellipseIn: CGRect(x: edge.x - size.width * 0.32, y: edge.y - size.height * 0.30, width: size.width * 0.64, height: size.height * 0.60)),
                  with: .radialGradient(Gradient(colors: [Color(red: 1, green: 0.86, blue: 0.66).opacity(0.5), scheme.accent.opacity(0.12), .clear]),
                                        center: edge, startRadius: 0, endRadius: size.height * 0.30))
    }
}

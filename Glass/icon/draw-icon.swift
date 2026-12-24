import AppKit
import SwiftUI
// Draws the Lyra Glass icon at every size: idea 1, the white harp on orange. LyraGlass-black.icns is idea 3, kept but unused.
// 1024 canvas, 824 plate, as macOS icons are.
// swiftc -parse-as-library draw-icon.swift -o /tmp/draw-icon && mkdir G.iconset && /tmp/draw-icon 1 G.iconset && iconutil -c icns G.iconset -o LyraGlass.icns
let R: CGFloat = 185
func c(_ h: UInt32, _ a: Double = 1) -> Color { Color(.sRGB, red: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255, opacity: a) }
/// A lyre: two curved arms, a yoke and a base; the strings are drawn apart.
struct Arms: Shape { func path(in r: CGRect) -> Path {
    var p = Path(); let w = r.width, h = r.height
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * w, y: r.minY + y * h) }
    p.move(to: pt(0.10, 0.04)); p.addCurve(to: pt(0.13, 0.55), control1: pt(0.36, 0.16), control2: pt(0.03, 0.32)); p.addCurve(to: pt(0.5, 0.93), control1: pt(0.22, 0.76), control2: pt(0.30, 0.93))
    p.addCurve(to: pt(0.87, 0.55), control1: pt(0.70, 0.93), control2: pt(0.78, 0.76)); p.addCurve(to: pt(0.90, 0.04), control1: pt(0.97, 0.32), control2: pt(0.64, 0.16))
    return p } }
struct Yoke: Shape { func path(in r: CGRect) -> Path { var p = Path(); p.move(to: CGPoint(x: r.minX + 0.13 * r.width, y: r.minY + 0.2 * r.height)); p.addLine(to: CGPoint(x: r.minX + 0.87 * r.width, y: r.minY + 0.2 * r.height)); return p } }
/// A signal: noise either side of a tall peak.
struct Trace: Shape { var closed = false; func path(in r: CGRect) -> Path {
    var p = Path(); let n = 240
    for i in 0...n { let x = Double(i) / Double(n)
        func g(_ m: Double, _ s: Double, _ a: Double) -> Double { a * exp(-pow((x - m) / s, 2)) }
        let y = 0.07 + 0.03 * sin(x * 61) * cos(x * 23) + g(0.5, 0.05, 0.88) + g(0.27, 0.035, 0.36) + g(0.74, 0.04, 0.48)
        let q = CGPoint(x: r.minX + x * r.width, y: r.maxY - y * r.height); i == 0 ? p.move(to: q) : p.addLine(to: q) }
    if closed { p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath() }
    return p } }
struct Plate<V: View>: View { let fill: LinearGradient; @ViewBuilder var content: V
    var body: some View { ZStack {
        RoundedRectangle(cornerRadius: R, style: .continuous).fill(fill).shadow(color: .black.opacity(0.35), radius: 14, y: 12)
        content.frame(width: 824, height: 824).clipShape(RoundedRectangle(cornerRadius: R, style: .continuous))
        // Glass: a bright rim, brightest at the top left, and a soft sheen over the top half.
        RoundedRectangle(cornerRadius: R, style: .continuous).fill(LinearGradient(colors: [.white.opacity(0.30), .white.opacity(0.04), .clear], startPoint: .top, endPoint: .center)).padding(10)
        RoundedRectangle(cornerRadius: R, style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.15), .white.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 9)
    }.frame(width: 824, height: 824).frame(width: 1024, height: 1024) } }
let glass = LinearGradient(colors: [.white, .white.opacity(0.72)], startPoint: .top, endPoint: .bottom)
struct Lyre: View { var strings: Color; var w: CGFloat = 54; var arm: AnyShapeStyle = AnyShapeStyle(glass)
    var body: some View { ZStack {
        HStack(spacing: 50) { ForEach(0..<4, id: \.self) { i in Capsule().fill(strings).frame(width: 22, height: i == 0 || i == 3 ? 330 : 400) } }.offset(y: 8)
        Arms().stroke(arm, style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
        Yoke().stroke(arm, style: StrokeStyle(lineWidth: w * 0.8, lineCap: .round))
    }.frame(width: 470, height: 560).shadow(color: .black.opacity(0.35), radius: 12, y: 10) } }
struct Icon: View { let k: Int
    var body: some View { switch k {
    case 1: // Lyre whose strings are the signal, on orange to magenta.
        Plate(fill: LinearGradient(colors: [c(0xFFB02E), c(0xFF5A1F), c(0xD9136B)], startPoint: .topLeading, endPoint: .bottomTrailing)) { Lyre(strings: .white.opacity(0.9)) }
    case 2: // A signal peak on black glass.
        Plate(fill: LinearGradient(colors: [c(0x2A2F3A), c(0x0B0D12)], startPoint: .top, endPoint: .bottom)) { ZStack {
            Trace(closed: true).fill(LinearGradient(colors: [c(0xFFC53D), c(0xFF6A00, 0.75), c(0xFF6A00, 0.05)], startPoint: .top, endPoint: .bottom))
            Trace().stroke(c(0xFFE7A3), style: StrokeStyle(lineWidth: 26, lineCap: .round, lineJoin: .round)).shadow(color: c(0xFF9500), radius: 26) }.frame(width: 824, height: 520).offset(y: 40) }
    case 3: // The lyre, with the signal rising through it, on black glass.
        Plate(fill: LinearGradient(colors: [c(0x343A48), c(0x0C0E14)], startPoint: .top, endPoint: .bottom)) { ZStack {
            Trace(closed: true).fill(LinearGradient(colors: [c(0xFFC53D, 0.95), c(0xFF6A00, 0.6), c(0xFF6A00, 0.05)], startPoint: .top, endPoint: .bottom)).frame(width: 824, height: 520).offset(y: 80)
            Lyre(strings: .clear, w: 58) } }
    default: // Aurora green glass with a lyre.
        Plate(fill: LinearGradient(colors: [c(0xB8FF5C), c(0x18C77A), c(0x04707A)], startPoint: .topLeading, endPoint: .bottomTrailing)) { Lyre(strings: .white.opacity(0.9)) }
    } } }
@MainActor func png(_ v: some View, _ size: CGFloat, _ from: CGFloat, _ to: String) {
    let r = ImageRenderer(content: v); r.scale = size / from
    try! NSBitmapImageRep(cgImage: r.cgImage!).representation(using: .png, properties: [:])!.write(to: URL(filePath: to))
}
@main @MainActor struct M { static func main() {
    if CommandLine.arguments.count > 2, let k = Int(CommandLine.arguments[1]) {
        for s in [16, 32, 128, 256, 512] { for x in [1, 2] { png(Icon(k: k), CGFloat(s * x), 1024, CommandLine.arguments[2] + "/icon_\(s)x\(s)\(x == 2 ? "@2x" : "").png") } }
        png(Icon(k: k), 1024, 1024, CommandLine.arguments[2] + "/../lyra-glass-icon-1024.png"); return }
    print("usage: draw-icon IDEA(1-4) FOLDER.iconset")
} }

import AppKit
import SwiftUI

/// The one-time FFT setup notice, shown while WDSP builds its FFTW plans on first launch.
///
/// The engine (WdspNative::runWisdomCall) runs the build on a worker thread and keeps the main
/// run loop turning, so this sheet animates while it waits. It replaces the Qt dialog of the
/// same name; the Qt one is still the fallback when the console window is not there.
enum FirstRunSetupContent {
    /// The "while you wait" cards, each a title and a line. They rotate every `cardSeconds`.
    static let cards: [(title: String, body: String)] = [
        ("Welcome to Lyra Mac Edition", "A modern, Metal-accelerated SDR transceiver for the Hermes Lite 2 / 2+."),
        ("Tip · Tuning", "Click the panadapter to jump there, drag the passband edges to set your filter, and right-click to drop a notch."),
        ("Did you know?", "Lyra decodes CW on-screen. Open the CW Dec panel and it prints what it hears."),
        ("Tip · CW", "Build click-to-send CW macros in the CW console. {CALL}, {RST} and {NAME} fill themselves in."),
        ("Tip · DX spots", "Turn on Spots to see cluster and RBN spots right on the panadapter. Click one to tune it."),
        ("Did you know?", "Lyra has a full TX rack: parametric EQ, a multiband combinator, tube-plate reverb and a voice keyer."),
        ("Tip · Profiles", "Save your whole TX chain as a profile and switch it in one click. It can even launch your logger with it."),
        ("Did you know?", "With CTUN you drag the tuning marker onto a signal while the radio's centre stays put."),
        ("Tip · Noise", "Stack NR, the noise blanker, ANF and the auto-notch to dig weak signals out of the noise."),
        ("Did you know?", "The Tuner panel remembers your manual ATU settings per band and per antenna."),
        ("Did you know?", "Run JTDX, MSHV or WSJT-X Improved over TCI: Lyra sends them RX audio and takes their TX audio, no virtual cable needed."),
        ("Tip · Calibrate", "Zero-beat your radio against WWV with the built-in frequency-calibration tool."),
        ("Did you know?", "Capture a few seconds of your band noise, then subtract it. Lyra's captured-noise profile pulls signals out of a noisy floor."),
        ("Tip · Logging", "Pair Lyra with SDRLogger+ over the Combo link. Spots land on your panadapter and a CW macro can log the QSO for you."),
        ("Almost ready…", "This one-time step tunes the DSP math for your Mac, so every launch after this is quick."),
    ]
    static let cardSeconds = 6.5

    /// The card showing `elapsed` seconds after the sheet opened.
    static func cardIndex(elapsed: Double) -> Int {
        guard elapsed > 0 else { return 0 }
        return Int(elapsed / cardSeconds) % cards.count
    }

    /// The "do not close" line cycles red → purple → blue → white, one stop every 1/0.7 s,
    /// as the Qt notice did (0.035 of a stop per 50 ms tick).
    static let pulseStops: [SIMD3<Double>] = [
        SIMD3(0xFF, 0x3B, 0x30) / 255,  // red
        SIMD3(0xB2, 0x4B, 0xF3) / 255,  // purple
        SIMD3(0x2F, 0x81, 0xF7) / 255,  // blue
        SIMD3(0xFF, 0xFF, 0xFF) / 255,  // white
    ]
    static let pulseStopsPerSecond = 0.7

    /// RGB (0…1) of the pulsing line at `elapsed` seconds: a straight blend between neighbouring
    /// stops, wrapping from white back to red.
    static func pulseColor(elapsed: Double) -> SIMD3<Double> {
        let n = Double(pulseStops.count)
        var phase = (max(elapsed, 0) * pulseStopsPerSecond).truncatingRemainder(dividingBy: n)
        if phase < 0 { phase += n }
        let seg = Int(phase) % pulseStops.count
        let f = phase - Double(Int(phase))
        let a = pulseStops[seg]
        let b = pulseStops[(seg + 1) % pulseStops.count]
        return a + (b - a) * f
    }

    /// Star glow 0…1: three quick flashes (up and down at 1.8 per second), then a steady 0.4.
    static let flashRate = 1.8
    static func twinkle(elapsed: Double) -> Double {
        let flashSeconds = 2 / flashRate
        guard elapsed >= 0 else { return 0 }
        guard elapsed < 3 * flashSeconds else { return 0.4 }
        let t = elapsed.truncatingRemainder(dividingBy: flashSeconds) * flashRate  // 0…2
        return t <= 1 ? t : 2 - t
    }

    /// WDSP's live "Planning … FFT size N" line, whitespace collapsed; nil when there is none.
    static func statusLine(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let words = raw.split(whereSeparator: { $0.isWhitespace })
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    static let discordURL = URL(string: "https://discord.gg/BwjsQvjcSc")!
    static let githubURL = URL(string: "https://github.com/N8SDR1/Lyra-SDR-cpp")!
    static let quickStartWebURL =
        URL(string: "https://github.com/N8SDR1/Lyra-SDR-cpp/blob/main/docs/help/GETTING_STARTED.md")!

    /// The bundled Getting Started PDF next to the executable when it is there (offline and
    /// version-matched), else the guide on GitHub. Same rule as the Qt notice.
    static func quickStartURL(executableDir: URL?, exists: (String) -> Bool) -> URL {
        if let dir = executableDir {
            let pdf = dir.appendingPathComponent("docs/Lyra-Getting-Started.pdf")
            if exists(pdf.path) { return pdf }
        }
        return quickStartWebURL
    }
}

struct FirstRunSetupView: View {
    /// Reads WDSP's planning line; polled while the sheet is up.
    let status: () -> String?
    let open: (URL) -> Void
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            let t = context.date.timeIntervalSince(start)
            content(elapsed: t)
        }
        .padding(.horizontal, 30)
        .padding(.top, 18)
        .padding(.bottom, 20)
        .frame(width: 640)
        .background(LyraDS.Palette.surface)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func content(elapsed t: Double) -> some View {
        let card = FirstRunSetupContent.cards[FirstRunSetupContent.cardIndex(elapsed: t)]
        let pulse = FirstRunSetupContent.pulseColor(elapsed: t)
        VStack(spacing: 12) {
            SplashArt(twinkle: FirstRunSetupContent.twinkle(elapsed: t))
                .frame(height: 168)

            VStack(spacing: 6) {
                Text(card.title).font(.system(size: 15, weight: .bold))
                Text(card.body).font(.system(size: 14))
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(LyraDS.Palette.textPrimary)
            .frame(maxWidth: .infinity, minHeight: 96)
            .id(card.title + card.body)
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.4), value: card.body)

            ScrollingBar(elapsed: t)
                .frame(height: 8)

            Text(FirstRunSetupContent.statusLine(status()) ?? " ")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color(hex: "#7fd7ff"))
                .lineLimit(1)

            (Text("Optimizing FFT plans, one-time setup. ").bold()
                + Text("Lyra is ") + Text("not ready yet").bold()
                + Text("; it opens automatically when this finishes."))
                .font(.system(size: 11))
                .foregroundStyle(LyraDS.Palette.textMuted)
                .multilineTextAlignment(.center)

            Text("⚠  IMPORTANT: please do not close anything.")
                .font(.system(size: 15, weight: .heavy))
                .foregroundStyle(Color(red: pulse.x, green: pulse.y, blue: pulse.z))

            HStack(spacing: 6) {
                Text("Help & more:").foregroundStyle(LyraDS.Palette.textMuted)
                link("New to Lyra?", bold: true) {
                    FirstRunSetupContent.quickStartURL(
                        executableDir: Bundle.main.executableURL?.deletingLastPathComponent(),
                        exists: { FileManager.default.fileExists(atPath: $0) })
                }
                Text("·").foregroundStyle(LyraDS.Palette.textDim)
                link("Discord") { FirstRunSetupContent.discordURL }
                Text("·").foregroundStyle(LyraDS.Palette.textDim)
                link("GitHub") { FirstRunSetupContent.githubURL }
            }
            .font(.system(size: 11))
        }
    }

    private func link(_ title: String, bold: Bool = false, url: @escaping () -> URL) -> some View {
        Button { open(url()) } label: {
            Text(title).fontWeight(bold ? .bold : .regular).underline()
        }
        .buttonStyle(.plain)
        .foregroundStyle(LyraDS.Palette.cyan)
        .onHover { inside in if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
    }
}

/// The blue indeterminate bar: a segment sweeping left to right, driven by the sheet's clock so
/// it moves exactly as long as the timeline does.
private struct ScrollingBar: View {
    let elapsed: Double
    private static let sweepsPerSecond = 0.6
    private static let segmentFraction = 0.3

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let seg = w * Self.segmentFraction
            let p = (max(elapsed, 0) * Self.sweepsPerSecond).truncatingRemainder(dividingBy: 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.gray.opacity(0.24))
                Capsule().fill(Color(hex: "#2f81f7"))
                    .frame(width: seg)
                    .offset(x: p * (w + seg) - seg)
            }
            .clipShape(Capsule())
        }
        .accessibilityLabel("Working")
    }
}

/// The Lyra logo with stars glowing in the margins either side.
private struct SplashArt: View {
    let twinkle: Double
    private static let stars: [CGPoint] = [
        CGPoint(x: 0.10, y: 0.24), CGPoint(x: 0.05, y: 0.58), CGPoint(x: 0.15, y: 0.82),
        CGPoint(x: 0.21, y: 0.40), CGPoint(x: 0.90, y: 0.22), CGPoint(x: 0.95, y: 0.56),
        CGPoint(x: 0.85, y: 0.80), CGPoint(x: 0.79, y: 0.38),
    ]

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: geo.size.height, height: geo.size.height)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                Canvas { ctx, size in
                    let star = Color(red: 226 / 255, green: 236 / 255, blue: 1)
                    let glow = Color(red: 200 / 255, green: 225 / 255, blue: 1)
                    for f in Self.stars {
                        let c = CGPoint(x: f.x * size.width, y: f.y * size.height)
                        let r = 1.6
                        let gr = r * (2.0 + 2.5 * twinkle)
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: c.x - gr, y: c.y - gr, width: 2 * gr, height: 2 * gr)),
                            with: .radialGradient(
                                Gradient(colors: [glow.opacity(0.22 + 0.45 * twinkle), glow.opacity(0)]),
                                center: c, startRadius: 0, endRadius: gr))
                        ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                                 with: .color(star))
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Puts the notice up as an AppKit sheet on the console window (SwiftUI's own `.sheet` does not
/// appear in the hybrid app, where Qt owns the run loop), or as a centred window when there is
/// no console window yet.
@MainActor
@objc public final class FirstRunSetupSheet: NSObject {
    private(set) static var sheet: NSWindow?
    private static weak var parent: NSWindow?

    /// Shows the notice. `status` returns WDSP's live planning line, or nil.
    @objc public static func present(on parent: NSWindow?, status: @escaping () -> String?) {
        guard sheet == nil else { return }
        let view = FirstRunSetupView(status: status, open: { NSWorkspace.shared.open($0) })
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = parent == nil ? [.titled] : [.docModalWindow]
        window.title = "Lyra Mac Edition — one-time setup"
        // Lyra Glass's `surface` is see-through, so in the light look a white window would show behind white text.
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.setContentSize(hosting.view.fittingSize)
        sheet = window
        if let parent, parent.isVisible {
            self.parent = parent
            parent.beginSheet(window)
        } else {
            window.center()
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate()
    }

    /// Takes the notice down; safe to call when it is not up.
    @objc public static func dismiss() {
        guard let window = sheet else { return }
        if let parent, parent.attachedSheet === window {
            parent.endSheet(window)
        } else {
            window.orderOut(nil)
        }
        sheet = nil
        parent = nil
    }
}

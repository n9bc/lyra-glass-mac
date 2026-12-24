import SwiftUI

/// How the rotor fills its card: the dial beside its controls, above them, or alone in a small card.
struct RotorLayout: Equatable {
    enum Shape { case side, stacked, dialOnly }
    var shape: Shape
    var dial: CGFloat

    static let gap: CGFloat = 14
    private static let column: CGFloat = 176, rows: CGFloat = 96, smallest: CGFloat = 145

    init(_ size: CGSize) {
        let side = min(size.height, size.width - Self.column - Self.gap)
        let stacked = min(size.width, size.height - Self.rows - Self.gap)
        if max(side, stacked) < Self.smallest {
            (shape, dial) = (.dialOnly, max(0, min(size.width, size.height)))
        } else {
            (shape, dial) = side >= stacked ? (.side, side) : (.stacked, stacked)
        }
    }
}

/// The antenna rotor inside an app's card: a globe over the station with a compass around it, which grows with
/// the card. Click or drag on it to turn the antenna; let go outside it to change your mind.
struct RotorView: View {
    let model: DevicesModel
    /// The station in the log entry, and its short-path heading and distance when known.
    var focusedCall: String?
    var focusedBearing: Double?
    var focusedKm: Double?
    /// Where the antenna is.
    var home: Maidenhead.Point?
    @State private var typed = ""

    private var status: RotatorStatus { model.readings.rotator }
    private var connected: Bool { status.link == .connected }
    private var typedHeading: Double? {
        Double(typed.trimmed.replacingOccurrences(of: ",", with: ".")).flatMap { (0...360).contains($0) ? $0 : nil }
    }

    var body: some View {
        GeometryReader { g in
            let layout = RotorLayout(g.size)
            Group {
                switch layout.shape {
                case .side:
                    HStack(alignment: .top, spacing: RotorLayout.gap) { dial(layout.dial); controls }
                case .stacked:
                    VStack(spacing: RotorLayout.gap) { dial(layout.dial); controls }
                case .dialOnly:
                    dial(layout.dial).overlay(alignment: .bottomTrailing) { if status.isMoving { stop(showsTitle: false) } }
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .font(LoggerStyle.text(13))
        .foregroundStyle(LoggerStyle.ink)
        .tint(LoggerStyle.blue)
    }

    private func dial(_ side: CGFloat) -> some View {
        RotorDial(heading: connected ? status.heading : nil, target: status.target,
                  bearing: focusedBearing, km: focusedKm, home: home, enabled: connected) { model.turn(to: $0) }
            .frame(width: side, height: side)
            .help(connected ? "Click or drag to turn the antenna" : linkText)
    }

    /// As many rows as fit, the most important first.
    private var controls: some View {
        ViewThatFits(in: .vertical) {
            rows(station: true, presets: true, entry: true)
            rows(station: true, presets: true, entry: false)
            rows(station: true, presets: false, entry: false)
            rows(station: false, presets: false, entry: false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func rows(station: Bool, presets: Bool, entry: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(state).font(LoggerStyle.text(15, .heavy)).lineLimit(1).minimumScaleFactor(0.7)
                    if connected { Text(detail).font(LoggerStyle.text(11.5, .semibold)).foregroundStyle(LoggerStyle.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if connected { stop(showsTitle: true) }
            }
            if !connected { LoggerNote(linkText, kind: .warning) } else if let problem = model.problem { LoggerNote(problem, kind: .problem) }
            Group {
                if station, let focusedBearing {
                    label("To \(focusedCall ?? "the station")")
                    HStack(spacing: 6) {
                        path("Short", BeamPath.short.heading(short: focusedBearing), main: true)
                        path("Long", BeamPath.long.heading(short: focusedBearing), main: false)
                    }
                }
                if presets, !model.settings.rotator.presets.isEmpty {
                    FlowLayout {
                        ForEach(model.settings.rotator.presets.indices, id: \.self) { i in
                            let p = model.settings.rotator.presets[i], azimuth = Double(p.azimuth)
                            LoggerChip(p.name, isOn: connected && status.heading.map { Heading.difference($0, azimuth) < 5 } ?? false) {
                                model.turn(to: azimuth)
                            }
                            .help("Turn to \(p.azimuth)°")
                        }
                    }
                }
                if entry {
                    HStack(spacing: 6) {
                        LoggerField("Heading", text: $typed, prompt: "0–360").onSubmit(turnToTyped).frame(maxWidth: 110)
                        Button("Turn", action: turnToTyped).buttonStyle(.loggerPlain).disabled(typedHeading == nil)
                    }
                }
            }
            .disabled(!connected)
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(LoggerStyle.text(11, .bold)).foregroundStyle(LoggerStyle.secondary).lineLimit(1).padding(.bottom, -4)
    }

    private func path(_ name: String, _ heading: Double, main: Bool) -> some View {
        Button("\(name) \(RotorDial.degrees(heading))") { model.turn(to: heading.rounded()) }  // The whole degree it shows: ARCO drops the fraction.
            .buttonStyle(LoggerButtonStyle(kind: main ? .bold(LoggerStyle.blue) : .plain))
            .help("Turn to the \(name.lowercased()) path")
    }

    private func stop(showsTitle: Bool) -> some View {
        Button { model.stopRotator() } label: {
            if showsTitle { Label("Stop", systemImage: "stop.fill") } else { Image(systemName: "stop.fill") }
        }
        .buttonStyle(.loggerBold(LoggerStyle.red))
        .help("Stop the antenna where it is")
        .accessibilityLabel("Stop the antenna")
    }

    private var state: String {
        switch status.link {
        case .connected: status.target.map { "Turning to \(RotorDial.degrees($0))" } ?? (status.isMoving ? "Turning" : "Ready")
        case .connecting, .searching: "Connecting"
        case .retrying: "Not connected"
        case .off: "Off"
        }
    }

    private var detail: String {
        guard let heading = status.heading else { return "Waiting for the heading" }
        if let target = status.target { return "\(Int(Heading.difference(heading, target).rounded()))° to go" }
        return "Pointing \(Heading.compassPoint(heading))"
    }

    private var linkText: String {
        let r = model.settings.rotator
        return switch status.link {
        case .retrying: "No rotor controller at \(r.host.trimmed), port \(String(r.port)). Check its address in \(SettingsCatalog.isOne ? SettingsCatalog.log("devices") : "Logger Settings, Devices")."
        case .off: "The rotor is switched off in \(SettingsCatalog.isOne ? SettingsCatalog.log("devices") : "Logger Settings")."
        case .connecting, .searching: "Looking for the rotor controller."
        case .connected: ""
        }
    }

    private func turnToTyped() {
        if let heading = typedHeading { model.turn(to: heading) }
    }
}

/// North up, with the station in the middle of the globe. The needle is the antenna, the mark on the rim is
/// where it is going, and the pointers on the rim are the short and long path to the other station.
struct RotorDial: View {
    let heading: Double?
    let target: Double?
    let bearing: Double?
    let km: Double?
    let home: Maidenhead.Point?
    let enabled: Bool
    let turn: (Double) -> Void
    /// The needle's angle, which runs past 360 so that it never swings the long way round over north.
    @State private var angle: Double
    /// Where the pointer is aiming while it is held down.
    @State private var aim: Double?
    @Environment(\.accessibilityReduceMotion) private var still

    /// The globe's edge, in parts of the dial's radius.
    private static let globe = 0.71

    init(heading: Double?, target: Double?, bearing: Double?, km: Double?, home: Maidenhead.Point?, enabled: Bool, turn: @escaping (Double) -> Void) {
        self.heading = heading
        self.target = target
        self.bearing = bearing
        self.km = km
        self.home = home
        self.enabled = enabled
        self.turn = turn
        _angle = State(initialValue: heading ?? 0)
    }

    static func degrees(_ d: Double) -> String { String(format: "%03d°", Int(Heading.normalized(d).rounded()) % 360) }

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height), r = side / 2
            ZStack {
                housing(side)
                earth(side)
                Canvas { context, _ in marks(&context, r) }
                if heading != nil { needle(side).rotationEffect(.degrees(angle)) }
                pivot(side)
                reading(side)
            }
            .frame(width: side, height: side)
            .contentShape(.circle)
            .gesture(aiming(r), including: enabled ? .all : .subviews)
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }
        .onChange(of: heading) { old, new in
            guard let new else { return }
            let next = Heading.unwrapped(new, near: angle)
            if old == nil || still { angle = next } else { withAnimation(.smooth(duration: 0.6)) { angle = next } }
        }
        .accessibilityElement()
        .accessibilityLabel("Antenna heading")
        .accessibilityValue(heading.map { "\(Int($0.rounded()) % 360) degrees, \(Heading.compassPoint($0))" } ?? "Unknown")
    }

    private func aiming(_ r: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { aim = Heading.aimed(at: $0.location, radius: r) }
            .onEnded {
                aim = nil
                if let heading = Heading.aimed(at: $0.location, radius: r) { turn(heading) }
            }
    }

    // MARK: Parts, from the back to the front

    /// A raised metal rim around a sunken dark face.
    private func housing(_ side: CGFloat) -> some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(white: 0.46), Color(white: 0.15), Color(white: 0.07)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: .black.opacity(0.55), radius: side * 0.03, y: side * 0.018)
            Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.65), .white.opacity(0.05), .white.opacity(0.22)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: max(1, side * 0.005))
            Circle().inset(by: side * 0.022)
                .fill(RadialGradient(colors: [Color(white: 0.02), Color(white: 0.05), Color(white: 0.12)], center: .center, startRadius: side * 0.3, endRadius: side * 0.5)
                    .shadow(.inner(color: .black.opacity(0.9), radius: side * 0.02, y: side * 0.015)))
        }
        // Leaves the shadow room inside the card.
        .padding(side * 0.012)
    }

    /// The globe stands proud of the face, with a glow of air around it.
    private func earth(_ side: CGFloat) -> some View {
        EarthView(center: home ?? .init(latitude: 0, longitude: 0))
            .frame(width: side * Self.globe, height: side * Self.globe)
            .shadow(color: Color(hex: "#6FB1FF").opacity(0.55), radius: side * 0.018)
            .overlay(alignment: .top) {
                Ellipse().fill(LinearGradient(colors: [.white.opacity(0.15), .white.opacity(0)], startPoint: .top, endPoint: .bottom))
                    .frame(width: side * Self.globe * 0.72, height: side * Self.globe * 0.36).blur(radius: side * 0.012).offset(y: side * 0.015)
            }
            .allowsHitTesting(false)
    }

    private func marks(_ context: inout GraphicsContext, _ r: CGFloat) {
        let accent = LoggerStyle.blue
        func point(_ degrees: Double, _ part: Double) -> CGPoint {
            let a = degrees * .pi / 180
            return CGPoint(x: r + r * part * sin(a), y: r - r * part * cos(a))
        }
        func shape(_ points: CGPoint...) -> Path { Path { $0.addLines(points); $0.closeSubpath() } }
        for degrees in stride(from: 0.0, to: 360, by: r > 85 ? 5 : 10) {
            let major = degrees.truncatingRemainder(dividingBy: 30) == 0, ten = degrees.truncatingRemainder(dividingBy: 10) == 0
            var tick = Path()
            tick.move(to: point(degrees, major ? 0.90 : ten ? 0.908 : 0.916))
            tick.addLine(to: point(degrees, 0.935))
            context.stroke(tick, with: .color(.white.opacity(major ? 0.95 : ten ? 0.55 : 0.3)),
                           style: StrokeStyle(lineWidth: r * (major ? 0.018 : 0.009), lineCap: .round))
        }
        for degrees in stride(from: 0.0, to: 360, by: 30) {
            let cardinal = degrees.truncatingRemainder(dividingBy: 90) == 0
            guard cardinal || r > 90 else { continue }
            let text = cardinal ? Heading.compassPoint(degrees) : String(Int(degrees))
            context.draw(Text(text).font(LoggerStyle.text(r * (cardinal ? 0.12 : 0.068), cardinal ? .heavy : .bold))
                .foregroundStyle(degrees == 0 ? accent : .white.opacity(cardinal ? 1 : 0.7)), at: point(degrees, 0.80))
        }
        if let bearing {
            // The path over the ground: up to the station, or to the horizon when it is beyond it.
            let reach = km.flatMap(EarthGlobe.reach), end = point(bearing, (reach ?? 1) * Self.globe)
            context.stroke(Path { $0.move(to: point(bearing, 0.03)); $0.addLine(to: end) }, with: .color(.white.opacity(0.85)),
                           style: StrokeStyle(lineWidth: max(1, r * 0.010), lineCap: .round, dash: [r * 0.03, r * 0.025]))
            if reach != nil {
                let dot = CGRect(x: end.x - r * 0.026, y: end.y - r * 0.026, width: r * 0.052, height: r * 0.052)
                context.fill(Path(ellipseIn: dot.insetBy(dx: -r * 0.012, dy: -r * 0.012)), with: .color(.black.opacity(0.7)))
                context.fill(Path(ellipseIn: dot), with: .color(.white))
            }
            let long = bearing + 180
            context.fill(shape(point(bearing, 0.87), point(bearing - 4, 0.975), point(bearing + 4, 0.975)), with: .color(.white))
            context.stroke(shape(point(long, 0.88), point(long - 3.5, 0.97), point(long + 3.5, 0.97)), with: .color(.white.opacity(0.8)), lineWidth: max(1, r * 0.012))
        }
        if let going = aim ?? target {
            context.stroke(Path { $0.move(to: point(going, 0.06)); $0.addLine(to: point(going, 0.88)) }, with: .color(accent),
                           style: StrokeStyle(lineWidth: max(1.5, r * 0.018), lineCap: .round, dash: [r * 0.02, r * 0.05]))
            var lit = context
            lit.addFilter(.shadow(color: accent.opacity(0.9), radius: r * 0.05))
            lit.stroke(Path { $0.addArc(center: CGPoint(x: r, y: r), radius: r * 0.952, startAngle: .degrees(going - 97), endAngle: .degrees(going - 83), clockwise: false) },
                       with: .color(accent), style: StrokeStyle(lineWidth: r * 0.045, lineCap: .round))
        }
    }

    /// The beam over the ground, and a needle of two facets, one lit and one in shade, so that it stands up from the globe.
    private func needle(_ side: CGFloat) -> some View {
        let accent = LoggerStyle.blue
        return ZStack {
            Lobe(reach: Self.globe).fill(RadialGradient(colors: [accent.opacity(0.75), accent.opacity(0.18)], center: .center, startRadius: 0, endRadius: side * Self.globe / 2))
            ZStack {
                ForEach([-1.0, 1.0], id: \.self) { hand in
                    let facet = Facet(tip: -0.87, base: 0, half: 0.055 * hand)
                    facet.fill(accent).overlay(facet.fill(hand < 0 ? .white.opacity(0.45) : .black.opacity(0.25)))
                }
            }
            .shadow(color: .black.opacity(0.85), radius: side * 0.010, y: side * 0.010)
        }
        .allowsHitTesting(false)
    }

    /// The station, in the middle.
    private func pivot(_ side: CGFloat) -> some View {
        Circle().fill(RadialGradient(colors: [.white, Color(white: 0.55)], center: UnitPoint(x: 0.4, y: 0.3), startRadius: 0, endRadius: side * 0.035))
            .frame(width: side * 0.048, height: side * 0.048)
            .shadow(color: .black.opacity(0.8), radius: side * 0.008, y: side * 0.006)
            .allowsHitTesting(false)
    }

    /// The heading in figures, on the half of the globe the needle is not on.
    private func reading(_ side: CGFloat) -> some View {
        let shown = aim ?? heading, below = cos((shown ?? 0) * .pi / 180) >= 0
        return HStack(alignment: .firstTextBaseline, spacing: side * 0.018) {
            Text(shown.map(Self.degrees) ?? "—").font(LoggerStyle.text(side * 0.095, .heavy)).monospacedDigit().foregroundStyle(aim == nil ? .white : LoggerStyle.blue)
            if let shown { Text(Heading.compassPoint(shown)).font(LoggerStyle.text(max(8, side * 0.046), .bold)).foregroundStyle(.white.opacity(0.8)) }
        }
        .lineLimit(1).fixedSize()
        .padding(.horizontal, side * 0.032).padding(.vertical, side * 0.004)
        .background(Capsule().fill(.black.opacity(0.62)))
        .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: max(0.75, side * 0.003)))
        .shadow(color: .black.opacity(0.5), radius: side * 0.012, y: side * 0.008)
        .offset(y: side * (below ? 0.2 : -0.2))
        .allowsHitTesting(false)
    }

    /// Half of a pointer along the vertical axis, in parts of the radius from the centre.
    private struct Facet: Shape {
        var tip: Double, base: Double, half: Double
        func path(in rect: CGRect) -> Path {
            let r = rect.width / 2, c = CGPoint(x: rect.midX, y: rect.midY)
            return Path {
                $0.addLines([CGPoint(x: c.x, y: c.y + r * tip), CGPoint(x: c.x + r * half, y: c.y + r * base), CGPoint(x: c.x, y: c.y + r * base)])
                $0.closeSubpath()
            }
        }
    }

    private struct Lobe: Shape {
        var reach: Double
        func path(in rect: CGRect) -> Path {
            Path {
                let c = CGPoint(x: rect.midX, y: rect.midY)
                $0.move(to: c)
                $0.addArc(center: c, radius: rect.width / 2 * reach, startAngle: .degrees(-108), endAngle: .degrees(-72), clockwise: false)
                $0.closeSubpath()
            }
        }
    }
}

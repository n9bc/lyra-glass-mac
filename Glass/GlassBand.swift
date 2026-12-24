// Lyra Glass: rewinding the whole band. The Band button in the title bar, the Band Rewind card and their model. The engine keeps the last
// three minutes, plays them and saves them (src/recorder/BandReplay.h); nothing here touches the radio.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The replay, or while nothing plays the stretch there is to rewind.
struct BandReading: Equatable {
    var available = false, active = false, fromFile = false, saving = false
    var length = 0.0, position = 0.0, back = 0.0, history = 0.0
    var start: Date?, at: Date?, end: Date?
    var path = ""
}

/// A saved stretch of the band.
struct BandFile: Equatable, Identifiable {
    var path: String, hz: Int64, mode: String, start: Date?, seconds: Double
    var id: String { path }
    var url: URL { URL(filePath: path) }
    /// "40m  7.030 000 CWU", as far as the file says.
    var place: String {
        guard hz > 0 else { return url.deletingPathExtension().lastPathComponent }
        let band = BandHelper.band(hz: hz)
        return [band == BandHelper.unknown ? nil : band, ConsoleFormat.frequency(hz), mode.isEmpty ? nil : mode].compactMap(\.self).joined(separator: "  ")
    }
    var when: String {
        [start?.formatted(date: .abbreviated, time: .shortened), BandTime.length(seconds)].compactMap(\.self).joined(separator: ", ")
    }
}

enum BandTime {
    static func length(_ s: Double) -> String { Duration.seconds(s.rounded()).formatted(.time(pattern: .minuteSecond)) }
    static func clock(_ d: Date?) -> String { d?.formatted(.dateTime.hour().minute().second()) ?? "\u{2014}" }
    /// What a chip says about being behind.
    static func back(_ s: Double) -> String { "\(Int(s.rounded())) s back" }
    /// The lengths to save there is enough band for; the shortest is offered with less.
    static func savable(_ history: Double) -> [(title: String, seconds: Double)] {
        let all: [(String, Double)] = [("30 s", 30), ("1 min", 60), ("2 min", 120), ("3 min", 180)]
        return history < 1 ? [] : all.filter { $0.1 <= max(history + 2, 30) }.map { (title: $0.0, seconds: $0.1) }
    }
}

@MainActor @Observable
final class BandModel {
    /// What the engine does for this, apart so that the views can be tried without one.
    struct Engine {
        var read: () -> BandReading, files: () -> [BandFile], refresh: () -> Void
        var rewind: (Double) -> Void, skip: (Double) -> Void, seek: (Double) -> Void
        var open: (String) -> Void, live: () -> Void, save: (Double) -> Void, saveFromHere: () -> Void
    }
    /// One press of the Band button, in seconds.
    static let step = 15.0

    private(set) var now = BandReading()
    private(set) var files: [BandFile] = []
    // Apart from `now`, which changes all the time: the title bar needs only these.
    private(set) var active = false
    private(set) var ready = false
    private(set) var label = "Band"
    @ObservationIgnored let engine: Engine
    @ObservationIgnored private var watch: Task<Void, Never>?

    init(engine: Engine) {
        self.engine = engine
        update()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                update()
                try? await Task.sleep(for: active ? .milliseconds(250) : .seconds(1))
            }
        }
    }

    /// Also called by the engine at each change.
    func update() {
        let r = engine.read(), f = engine.files()
        if r != now { now = r }
        if f != files { files = f }
        if r.active != active { active = r.active }
        let can = r.available && (r.active || r.history >= 1)
        if can != ready { ready = can }
        let text = !r.active ? "Band" : r.fromFile ? "Band recording" : "Band \(BandTime.back(r.back))"
        if text != label { label = text }
    }

    /// 15 seconds back; while the band plays, 15 more, as far as there is.
    func goBack() { active ? engine.skip(-Self.step) : engine.rewind(Self.step); update() }
    func goForward() { engine.skip(Self.step); update() }
    func goLive() { engine.live(); update() }
    /// To this many seconds from the start of the timeline, starting a replay if none is on. Closer to its end than `near` is now.
    func go(to seconds: Double, near: Double) {
        update()
        switch BandTimelineMove.to(seconds, length: now.length, near: near, active: now.active, fromFile: now.fromFile) {
        case .stay: return
        case .goLive: engine.live()
        case .seek(let s): engine.seek(s)
        case .rewind(let s): engine.rewind(s)
        }
        update()
    }
    func save(_ seconds: Double) { engine.save(seconds); update() }
    func saveFromHere() { engine.saveFromHere(); update() }
    func replay(_ path: String) { if engine.read().available { engine.open(path) }; update() }

    func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wav]
        panel.directoryURL = files.first?.url.deletingLastPathComponent()
        panel.message = "Pick a recording of the band to replay"
        panel.begin { [weak self] answer in
            MainActor.assumeIsolated { if answer == .OK, let url = panel.url { self?.replay(url.path(percentEncoded: false)) } }
        }
    }
}

extension GlassDesk {
    /// Only while receiving, as the engine sees it too.
    var canRewind: Bool { band?.ready == true && backend.snapshot.transmit.state == .idle }
}

/// The Band button. Red Live while an old stretch plays, since the radio can't transmit then.
struct BandControl: View {
    @Environment(GlassDesk.self) private var desk
    /// Only the way back, where the title bar has no room for more.
    var short = false
    var body: some View {
        if let band = desk.band {
            let ready = desk.canRewind
            HStack(spacing: 5) {
                if !short || !band.active {
                    Chip(title: band.label, on: band.active) { band.goBack() }
                        .help("Go back 15 seconds on the whole band, and tune around in it. Press again for 15 more, up to 3 minutes. Shift-Command-R")
                        .disabled(!ready).opacity(ready ? 1 : 0.45)
                }
                if band.active {
                    Chip(title: "Live", on: true, alert: true) { band.goLive() }
                        .help("Back to the radio as it is now. Transmit is off until then.")
                }
            }
            .fixedSize()
        }
    }
}

struct BandRewindFace: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        if let band = desk.band {
            let now = band.now
            VStack(alignment: .leading, spacing: 8) {
                timeline(band, now)
                HStack(spacing: 5) {
                    Chip(title: "\u{2212}15 s", on: false) { band.goBack() }.help("Back 15 seconds").disabled(!desk.canRewind)
                    Chip(title: "+15 s", on: false) { band.goForward() }.help("Forward 15 seconds").disabled(!now.active)
                    Chip(title: "Live", on: now.active, alert: now.active) { band.goLive() }
                        .help("Back to the radio as it is now").disabled(!now.active)
                    Spacer(minLength: 4)
                    Text(status(now)).font(glassFont(11, .bold)).monospacedDigit().opacity(0.75).lineLimit(1).minimumScaleFactor(0.8)
                }
                .opacity(desk.canRewind ? 1 : 0.45)
                saving(band, now)
                Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                recordings(band)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            Text("Connect a radio to rewind the band.").font(glassFont(12, .bold)).opacity(0.6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func status(_ r: BandReading) -> String {
        if r.active { return r.fromFile ? "Playing a recording" : BandTime.back(r.back) }
        return r.length < 1 ? "Nothing to rewind yet" : "\(BandTime.length(r.length)) to rewind"
    }

    private func timeline(_ band: BandModel, _ r: BandReading) -> some View {
        VStack(spacing: 3) {
            GeometryReader { g in
                let share = r.length > 0 ? min(max(r.position / r.length, 0), 1) : 1
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.14)).frame(height: 6)
                    Capsule().fill(r.active ? AnyShapeStyle(lit) : AnyShapeStyle(.white.opacity(0.3))).frame(width: max(6, g.size.width * share), height: 6)
                    Circle().fill(.white).frame(width: 12, height: 12).offset(x: (g.size.width - 12) * share)
                }
                .frame(maxHeight: .infinity).contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { move in
                    guard desk.canRewind, r.length > 0, g.size.width > 0 else { return }
                    // The knob's own width at the end is now.
                    band.go(to: r.length * min(max(move.location.x / g.size.width, 0), 1), near: r.length * 12 / g.size.width)
                })
            }
            .frame(height: 18)
            .accessibilityElement().accessibilityLabel("Place in the band replay").accessibilityValue(r.active ? BandTime.clock(r.at) : "Live")
            .accessibilityAdjustableAction { $0 == .increment ? band.goForward() : band.goBack() }
            HStack {
                Text(BandTime.clock(r.start)).opacity(0.6)
                Spacer()
                if r.active { Text(BandTime.clock(r.at)).foregroundStyle(lit) }
                Spacer()
                Text(r.fromFile ? BandTime.clock(r.end) : "Now").opacity(0.6)
            }
            .font(glassFont(10.5, .bold)).monospacedDigit()
        }
    }

    private func saving(_ band: BandModel, _ r: BandReading) -> some View {
        HStack(spacing: 5) {
            Text(r.saving ? "Saving\u{2026}" : "Save the last").font(glassFont(11, .bold)).opacity(0.75).lineLimit(1).fixedSize()
            ForEach(BandTime.savable(r.history), id: \.seconds) { s in
                Chip(title: s.title, on: false) { band.save(s.seconds) }.help("Save the last \(s.title) of the whole band").fixedSize()
            }
            if r.active, !r.fromFile { Chip(title: "From here", on: false) { band.saveFromHere() }.help("Save from the point you hear up to now").fixedSize() }
            Spacer(minLength: 0)
        }
        .disabled(r.saving || r.history < 1).opacity(r.saving || r.history < 1 ? 0.45 : 1)
    }

    private func recordings(_ band: BandModel) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Recordings").font(glassFont(11)).opacity(0.75)
                Spacer()
                Chip(title: "Open a File\u{2026}", on: false) { band.openFile() }.help("Replay a recording from anywhere on this Mac").fixedSize()
                    .disabled(!band.now.available)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if band.files.isEmpty { Text("Saved stretches of the band are listed here.").font(glassFont(11, .medium)).opacity(0.55) }
                    ForEach(band.files) { f in row(band, f) }
                }
            }
            .scrollIndicators(.automatic)
        }
        .onAppear { band.engine.refresh() }
    }

    private func row(_ band: BandModel, _ f: BandFile) -> some View {
        let playing = band.now.fromFile && band.now.path == f.path
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(f.place).font(glassFont(11.5, .bold)).foregroundStyle(playing ? AnyShapeStyle(lit) : AnyShapeStyle(.foreground))
                Text(f.when).font(glassFont(10.5, .medium)).opacity(0.6)
            }
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            Chip(title: "Replay", on: playing) { band.replay(f.path) }.fixedSize().disabled(!band.now.available)
            Button { NSWorkspace.shared.activateFileViewerSelecting([f.url]) } label: {
                Image(systemName: "folder").font(.system(size: 11, weight: .bold)).frame(width: 22, height: 20).contentShape(.rect)
            }
            .buttonStyle(.plain).help("Show in Finder").accessibilityLabel("Show in Finder")
        }
    }
}

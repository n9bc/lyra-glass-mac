// Lyra Glass: the What's Wrong? window. The rules are in Observatory/Console/WhatsWrong.swift; this shows them, and
// opens the card or the page of Settings that puts it right.
import AppKit
import SwiftUI

extension WhatsWrong.Facts {
    @MainActor init(_ desk: GlassDesk) {
        self.init()
        radioInUse = desk.radioWasInUse()
        tuneOn = desk.stream?.bool("tuneEnabled") == true
        twoToneOn = desk.stream?.bool("twoToneEnabled") == true
        spectrumShown = !desk.isHidden(.spectrum) && !desk.fit(.spectrum).compact
        spectrumShare = desk.split
        if let store = desk.settings { read(store) }
    }
}

extension WhatsWrong.Place {
    @MainActor var title: String {
        switch self {
        case .card(let c): "Show the \(c.id.title) card"
        case .settings(let id): "Open Settings, \(SettingsCatalog.name(id))"
        }
    }
}

extension WhatsWrong.Place.Card {
    var id: CardID {
        switch self {
        case .levels: .levels
        case .receiver: .receiver
        case .secondReceiver: .vfob
        case .noiseAndLevels: .dsplevels
        case .dsp: .dsp
        case .filter: .filter
        case .frequency: .frequency
        case .bandAndMode: .band
        case .spectrum: .spectrum
        case .transmit: .transmit
        case .transmitMeters: .txmeters
        }
    }
}

/// The problems to pick from, and what was found for the one picked.
struct WhatsWrongPage: View {
    @Binding var problem: WhatsWrong.Problem?
    let findings: [WhatsWrong.Finding], byHand: [String]
    let open: (WhatsWrong.Place) -> Void

    var body: some View {
        let stopping = findings.filter { $0.kind == .stopping }, check = findings.filter { $0.kind == .check }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                words("Pick the problem. Lyra looks at its settings and readings, and changes nothing.").opacity(0.75)
                FlowLayout(spacing: 8) { ForEach(WhatsWrong.Problem.allCases) { pick($0) } }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading).background(.black.opacity(0.25))
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let problem {
                        if findings.isEmpty {
                            heading("Lyra found nothing wrong")
                            words("Its settings and readings look right for this. The cause is probably outside Lyra.")
                        }
                        section(problem == .weakReceive ? "This is causing it" : "This is stopping it", stopping)
                        section("Worth checking", check)
                        if stopping.isEmpty, !byHand.isEmpty {
                            heading("Check these yourself").padding(.top, findings.isEmpty ? 6 : 10)
                            ForEach(byHand, id: \.self) { line in
                                HStack(alignment: .firstTextBaseline, spacing: 10) { Text("\u{2022}").frame(width: 18).accessibilityHidden(true); words(line) }
                            }
                        }
                    }
                }
                .textSelection(.enabled).padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(.white)
        .frame(minWidth: 400, minHeight: 360)
        .background(Color(white: 0.12)).environment(\.colorScheme, .dark)
    }

    private func pick(_ p: WhatsWrong.Problem) -> some View {
        let on = p == problem
        return Button { problem = p } label: {
            Text(p.title).font(.system(size: 14, weight: .semibold)).fixedSize()
                .padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(on ? .black : .white)
                .background(on ? AnyShapeStyle(lit) : AnyShapeStyle(.white.opacity(0.1)), in: .rect(cornerRadius: 9))
                .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private func section(_ title: String, _ findings: [WhatsWrong.Finding]) -> some View {
        if !findings.isEmpty {
            heading(title).padding(.top, title == "Worth checking" ? 6 : 0)
            ForEach(findings) { row($0) }
        }
    }

    private func row(_ f: WhatsWrong.Finding) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: f.kind == .stopping ? "exclamationmark.circle.fill" : "circle").font(.system(size: 14, weight: .semibold))
                .foregroundStyle(f.kind == .stopping ? AnyShapeStyle(lit) : AnyShapeStyle(.white.opacity(0.55))).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(f.cause).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                words(f.fix).opacity(0.85)
                if let place = f.place {
                    Button { open(place) } label: {
                        Text(place.title).font(.system(size: 13, weight: .semibold)).multilineTextAlignment(.leading)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.white.opacity(0.1), in: .rect(cornerRadius: 7)).contentShape(.rect(cornerRadius: 7))
                    }
                    .buttonStyle(.plain).padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func heading(_ s: String) -> some View { Text(s).font(.system(size: 18, weight: .bold)).accessibilityAddTraits(.isHeader) }
    private func words(_ s: String) -> some View { Text(s).font(.system(size: 14)).lineSpacing(2).fixedSize(horizontal: false, vertical: true) }
}

/// Looks again a few times a second while the window is open, so a cause that is put right goes away.
struct WhatsWrongView: View {
    let desk: GlassDesk
    let open: (WhatsWrong.Place) -> Void
    @State private var problem: WhatsWrong.Problem?
    @State private var findings: [WhatsWrong.Finding] = []
    @State private var byHand: [String] = []

    var body: some View {
        WhatsWrongPage(problem: $problem, findings: findings, byHand: byHand, open: open)
            .onChange(of: problem) { look() }
            .task {
                while !Task.isCancelled {
                    look()
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
    }

    private func look() {
        guard let problem else { return }
        var facts = WhatsWrong.Facts(desk)
        let radio = desk.overload.radio(&facts)
        let found = WhatsWrong.findings(problem, radio, facts), hand = WhatsWrong.byHand(problem, radio, facts)
        if found != findings { findings = found }
        if hand != byHand { byHand = hand }
    }
}

/// One window, raised each time it is asked for.
@MainActor
enum WhatsWrongWindow {
    static let title = "What\u{2019}s wrong?"
    static let help = "Find out why there is no sound, no power or no spectrum"
    private static var window: NSWindow?

    static func show() {
        let w = window ?? {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 600), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = title
            w.isReleasedWhenClosed = false
            w.center()
            // Closed, it stops looking.
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated { window?.contentView = nil }
            }
            return w
        }()
        window = w
        if !(w.contentView is NSHostingView<WhatsWrongView>) { w.contentView = NSHostingView(rootView: WhatsWrongView(desk: .shared, open: open)) }
        w.makeKeyAndOrderFront(nil)
    }

    private static func open(_ place: WhatsWrong.Place) {
        let desk = GlassDesk.shared!
        switch place {
        case .settings(let id): desk.openSettings?(id)
        case .card(let card):
            desk.show(card.id)
            // That raised the Lyra window, over the words that say what to do there. A card in its own window came up
            // alone, and stays in front.
            if !desk.place(card.id).floating { DispatchQueue.main.async { window?.orderFront(nil) } }
        }
    }
}

import AppKit
import SwiftUI

/// What the About window shows: the bundle's short version, the release codename and the credits.
struct AboutModel: Equatable, Sendable {
    let name: String
    let version: String
    let codename: String

    /// `info` is the bundle's Info.plist (`Bundle.main.infoDictionary`).
    nonisolated init(info: [String: Any]?, codename: String) {
        name = (info?["CFBundleDisplayName"] as? String) ?? "Lyra Mac Edition"
        version = (info?["CFBundleShortVersionString"] as? String) ?? "?"
        self.codename = codename
    }

    /// "Version 0.25.46 “Jugum”", or without the codename when there is none.
    nonisolated var versionLine: String {
        codename.isEmpty ? "Version \(version)" : "Version \(version) \u{201C}\(codename)\u{201D}"
    }

    nonisolated var creditLine: String { "Built on Lyra by Rick Langford (N8SDR)" }

    nonisolated var thanksLine: String {
        "\(name) exists because of Rick's hard work. Rick created Lyra, the SDR transceiver it is built on, "
            + "and SDRLoggerPlus, the logbook it carries, with their contributors."
    }

    nonisolated var copyrightLine: String {
        "Copyright \u{00A9} 2026 Rick Langford (N8SDR) and Lyra contributors. GPL v3 or later, with no warranty."
    }
}

struct AboutView: View {
    let model: AboutModel

    var body: some View {
        VStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text(model.name)
                .font(.system(size: 22, weight: .semibold))
            Text(model.versionLine)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text(model.creditLine)
                .font(.system(size: 14, weight: .semibold))
                .padding(.top, 8)
            Text(model.thanksLine)
                .font(.system(size: 12))
                .wrapped()
            Link("Lyra by N8SDR on GitHub", destination: FirstRunSetupContent.githubURL)
                .font(.system(size: 12))
            Text("Mac version by Brent Crier (N9BC)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            Text("Built by a fellow ham, for the community. 73 de N8SDR")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(model.copyrightLine)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .wrapped()
        }
        .padding(24)
        .frame(minWidth: 300)
    }
}

private extension View {
    /// Centred, wrapped at a readable width, and as tall as its lines need.
    func wrapped() -> some View {
        multilineTextAlignment(.center)
            .frame(width: 340)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The About Lyra Mac Edition window; one instance, raised on each open.
@MainActor
final class AboutWindowController {
    private var window: NSWindow?
    private let model: AboutModel

    init(model: AboutModel) {
        self.model = model
    }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered,
                             defer: false)
            w.title = "About \(model.name)"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: AboutView(model: model))
            w.setContentSize(w.contentView?.fittingSize ?? NSSize(width: 300, height: 220))
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

/// Reveal Log: selects the engine's log file in Finder. The path comes from the engine (its log
/// buffer); nothing here builds an Application Support path.
@MainActor
struct LogRevealer {
    let path: () -> String?
    let reveal: ([URL]) -> Void

    init(path: @escaping () -> String?,
         reveal: @escaping ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }) {
        self.path = path
        self.reveal = reveal
    }

    /// False when the engine has no log file open; the menu item is disabled then.
    var isAvailable: Bool { !(path() ?? "").isEmpty }

    func revealLog() {
        guard let p = path(), !p.isEmpty else { return }
        reveal([URL(fileURLWithPath: p)])
    }
}

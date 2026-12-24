import AppKit
import SwiftUI
import Testing
@testable import Observatory

/// Draws logger views to PNG files so their look can be checked without opening the app. Does
/// nothing unless LOGGER_PICTURES names a folder.
@MainActor
enum PanelPictures {
    nonisolated static let folder = ProcessInfo.processInfo.environment["LOGGER_PICTURES"].map { URL(filePath: $0) }

    static func draw(_ view: some View, name: String, size: CGSize) throws {
        guard let folder else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (suffix, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            // Stands in for the desktop behind the glass, which an offscreen window does not have.
            let ground = look == .aqua ? Color(hex: "#C9D2F2") : Color(hex: "#10142A")
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
                .background(LoggerBackdrop()).background(ground))
            host.appearance = NSAppearance(named: look)
            host.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = host.appearance
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: folder.appending(path: "\(name)-\(suffix).png"))
        }
    }
}

@MainActor
struct LoggerCardPictures {
    @Test(.enabled(if: PanelPictures.folder != nil)) func cards() throws {
        try PanelPictures.draw(LoggerPanelFrame {
            LoggerCard("Log Entry", icon: "square.and.pencil", detail: "20m CW") {
                LoggerPill("New band", color: LoggerStyle.green)
            } content: {
                HStack {
                    LoggerField("Call", text: .constant("DL6KVA"), size: 22)
                    LoggerField("RST sent", text: .constant("599"))
                }
                HStack {
                    Button("Log contact") {}.buttonStyle(.loggerBold(fullWidth: true))
                    Button("Clear") {}.buttonStyle(.loggerPlain)
                    LoggerChip("POTA", isOn: true, color: LoggerStyle.green) {}
                }
                LoggerNote("DL6KVA already logged 12 min ago on 20m CW", kind: .warning)
            }
            LoggerCard("Awards", icon: "trophy.fill", detail: "Mixed", fill: LoggerStyle.blue) {
                HStack(spacing: 24) { LoggerStat("Worked", "187"); LoggerStat("Confirmed", "142") }
            }
        }, name: "cards", size: CGSize(width: 520, height: 330))
    }
}

@MainActor
struct LogEntryPictures {
    @Test(.enabled(if: PanelPictures.folder != nil)) func logEntry() async throws {
        let store = try LoggerTest.store()
        let radio = FakeRadio()
        let settings = LoggerSettingsStore(url: nil)
        func model(_ kind: LogEntryModel.Kind) -> LogEntryModel {
            let m = LogEntryModel(book: LogBook(store: store), radio: radio, settings: settings,
                                  lookup: FakeLookup(answers: ["DL6KVA": LogEntryModelTests.info("DL6KVA", "Axel")]), pause: .zero)
            m.kind = kind
            return m
        }
        let m = model(.pota)
        m.type(call: "DL6KVA")
        await m.log()
        m.activatingPark = "US-0001"
        m.suggester = CallSuggester(worked: ["DL6KVB"], known: ["DL6KVC", "DL6KVD"])
        m.type(call: "DL6KV")
        try PanelPictures.draw(LogEntryPanelView(model: m), name: "logentry-suggest", size: CGSize(width: 560, height: 560))
        m.type(call: "DL6KVA")
        _ = try await LoggerTest.eventually { m.info != nil }
        try PanelPictures.draw(LogEntryPanelView(model: m), name: "logentry-pota", size: CGSize(width: 560, height: 560))
        let s = model(.sat)
        s.satellite = .init(name: "RS-44", uplinkMhz: 145.965, downlinkMhz: 435.64, upMode: "LSB", downMode: "USB")
        s.setFollowsRadio(false)
        try PanelPictures.draw(LogEntryPanelView(model: s), name: "logentry-sat", size: CGSize(width: 480, height: 560))
    }

    @Test(.enabled(if: PanelPictures.folder != nil)) func settings() async throws {
        let m = LoggerSettingsModel(store: LoggerSettingsStore(url: nil), secrets: MemorySecretStore([.qrzPassword: "x"]))
        for page in LoggerSettingsPanelView.Page.allCases {
            let v = LoggerSettingsPanelView(model: m, testLogin: { _ in nil }, lyra: .init(callsign: "W1AW", grid: "FN31pr"), page: page)
            try PanelPictures.draw(v, name: "settings-\(page.rawValue.lowercased())", size: CGSize(width: 600, height: 460))
        }
    }
}

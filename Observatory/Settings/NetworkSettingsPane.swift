import AppKit
import SwiftUI

/// Settings → Network, natively (SettingsDialog::buildNetworkTab): the TCI server,
/// DX-cluster spots and their feeds, and the QRV board. The MCP server has its own page
/// (McpSettingsPane).
struct NetworkSettingsPane: View {
    /// The page's cards, for an app that puts them on different pages.
    enum Part: CaseIterable { case tci, qrv, spots, feeds }

    @Bindable var store: SettingsStore
    var parts = Set(Part.allCases)

    /// The TCI status line and whether it reads as an error.
    nonisolated static func tciStatus(_ v: SettingValue) -> (text: String, error: Bool) {
        if v["running"]?.boolValue == true {
            let n = v["clients"]?.intValue ?? 0
            return ("Listening, \(n) client\(n == 1 ? "" : "s") connected.", false)
        }
        if let e = v["error"]?.stringValue, !e.isEmpty { return ("Couldn't start: \(e)", true) }
        return ("Stopped.", false)
    }

    /// CW Skim's spot colour (SpotStore "spots/skim_color"): Skim spots, and any spot whose call
    /// CW Skim still hears, are drawn in it whatever the marker colour mode.
    nonisolated static let skimColourKey = "spots.skimColor"
    nonisolated static let skimColourDefault = "#00e5ff"

    nonisolated static let colorModes: [(value: Int, title: String)] = [
        (0, "Source / client colour"), (1, "Single colour"), (2, "By mode"), (3, "By region"), (4, "By country"),
    ]

    @ViewBuilder var body: some View {
        if parts.count == Part.allCases.count { page } else {
            VStack(alignment: .leading, spacing: 14) {
                if parts.contains(.tci) { tciCard }
                if parts.contains(.qrv) { qrvCard }
                if parts.contains(.feeds) { feedsCard }
                if parts.contains(.spots) { spotsCard }
            }
        }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsColumns {
                VStack(alignment: .leading, spacing: 14) {
                    tciCard
                    qrvCard
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 14) {
                    spotsCard
                    feedsCard
                }
                .frame(maxWidth: .infinity)
            }
            SettingsNote("TCI lets logging and cluster software (SDRLogger+, Log4OM, WSJT-X, …) control and read Lyra over a WebSocket: frequency, mode, start/stop and DX-cluster spots. The de-facto default port is 50001. Bind to 127.0.0.1 for apps on this Mac, or 0.0.0.0 to allow other machines on your network. Implements the public TCI v1.9 / v2.0 specification (© EESDR Expert Electronics).")
        }
    }

    // MARK: TCI

    private var tciCard: some View {
        let status = Self.tciStatus(store.page("tci.status", .map([:])))
        return SettingsCard("TCI server") {
            SettingsCheck("TCI server running", isOn: store.pageBool("tci.running", false))
            SettingsNote(status.text, tone: status.error ? LyraDS.Palette.pink : LyraDS.Palette.textMuted)
            SettingsRow("Bind address") {
                SettingsTextField("Bind address", text: store.pageString("tci.host", "127.0.0.1"), placeholder: "127.0.0.1",
                                  width: 160)
            }
            SettingsRow("Port") {
                SettingsNumberField("TCI port", value: store.pageInt("tci.port", 50001), range: 1...65535)
            }
            SettingsRow("Rate limit", help: "Minimum interval between repeated broadcasts of the same parameter (0 = unlimited).") {
                SettingsNumberField("Rate limit", value: store.pageInt("tci.rateLimitMs", 0), range: 0...1000,
                                    step: 10, suffix: "ms", zeroText: "unlimited")
            }
            SettingsRow("RX-out gain", help: "Attenuate (or boost) the audio Lyra sends to TCI clients (MSHV, JTDX, WSJT-X, etc.). 0 dB matches Lyra's RX level. Takes effect on the next audio packet.") {
                SettingsNumberField("RX-out gain", value: store.doubleBinding("tciRxGainDb"), range: -40...10,
                                    step: 1, decimals: 1, suffix: "dB")
            }
            SettingsCheck("Send full state to clients on connect", isOn: store.pageBool("tci.sendInitialState", true))
            SettingsCheck("Add “CW” to the modulations list (CWL/CWU alias)", isOn: store.pageBool("tci.cwluBecomesCw", false))
            SettingsCheck("SDRLogger+ Combo (share CW Console contact)", isOn: store.pageBool("tci.combo", false))
                .help("Two-way link with SDRLogger+ over this TCI connection: a callsign from the CW Decoder or CW Console fills the SDRLogger+ entry, and a macro with {LOG} logs the QSO there.")
            SettingsCheck("Emulate ExpertSDR3 (protocol name “ExpertSDR3”)", isOn: store.pageBool("tci.emulateExpertSdr3", true))
                .help("JTDX and WSJT-X only attach if the protocol name is ExpertSDR3. Un-tick to advertise Lyra.")
            SettingsCheck("Emulate SunSDR2 PRO (device name “SunSDR2PRO”)", isOn: store.pageBool("tci.emulateSunSdr2", false))
        }
    }

    // MARK: Spots

    private var spotsCard: some View {
        let colorMode = store.pageInt("spots.colorMode", 0)
        return SettingsCard("DX-cluster spots") {
            SettingsCheck("Show spots on the panadapter", isOn: store.pageBool("spots.show", true))
            SettingsRow("Max spots", help: "How many spots to keep in memory. Settings, \(SettingsCatalog.name("visuals")) sets how many labels the spectrum shows.") {
                SettingsNumberField("Max spots", value: store.pageInt("spots.max", 500), range: 1...5000, step: 50)
            }
            SettingsRow("Per-freq max", help: "Max spots per frequency before the rest collapse into a “+K” badge (tames FT8 pile-ups).") {
                SettingsNumberField("Per-frequency max", value: store.pageInt("spots.bucketMax", 3), range: 0...100,
                                    zeroText: "off")
            }
            SettingsRow("Bucket width", help: "How close two spots must be to share a bucket.") {
                SettingsNumberField("Bucket width", value: store.pageInt("spots.bucketHz", 500), range: 50...20000,
                                    step: 50, suffix: "Hz")
            }
            SettingsRow("Spot lifetime") {
                SettingsNumberField("Spot lifetime", value: store.pageInt("spots.lifetimeMin", 0), range: 0...1440,
                                    suffix: "min", zeroText: "never expire")
            }
            SettingsRow("Show modes", help: "Only these mode families: CW, SSB, DIGI, AM, FM. Blank shows every mode.") {
                SettingsTextField("Show modes", text: store.pageString("spots.modeFilter", ""),
                                  placeholder: "CW, SSB, DIGI  (blank = all)", width: 200)
            }
            SettingsRow("Show regions", help: "Continent codes NA/EU/AS/SA/AF/OC, or country codes like US, CA, DE. Blank = all.") {
                SettingsTextField("Show regions", text: store.pageString("spots.regionFilter", ""),
                                  placeholder: "NA, EU, US  (blank = all)", width: 200)
            }
            SettingsRow("Marker colour") {
                SettingsMenuPicker("Marker colour", selection: colorMode, options: Self.colorModes)
            }
            if colorMode.wrappedValue == 1 {
                SettingsRow("Single colour") {
                    SettingsColorWell("Single spot colour", hex: store.pageString("spots.singleColor", "#00e5ff"))
                }
            }
            SettingsCheck("Show colour legend on the panadapter", isOn: store.pageBool("spots.legend", false))
            SettingsCheck("Highlight my callsign when spotted", isOn: store.pageBool("spots.highlightOwn", true))
            SettingsRow("Highlight colour") {
                SettingsColorWell("My-callsign highlight colour", hex: store.pageString("spots.highlightColor", "#ff4fd8"))
            }
            SettingsCheck("Colour new spots", isOn: store.pageBool("spots.flashNew", false))
                .help("Show a freshly arrived spot in its own colour for a few seconds, then settle to its normal colour.")
            SettingsRow("New-spot colour") {
                HStack(spacing: 12) {
                    SettingsColorWell("New-spot colour", hex: store.pageString("spots.flashColor", "#ffe14d"))
                    SettingsNumberField("New for", value: store.pageInt("spots.flashSec", 8), range: 1...60, suffix: "s")
                }
            }
            SettingsRow("CW Skim spot colour", help: "Spots CW Skim made here, and any spot whose call CW Skim still hears.") {
                SettingsColorWell("CW Skim spot colour", hex: store.pageString(Self.skimColourKey, Self.skimColourDefault))
            }
            SettingsCheck("Pop up a notification when I'm spotted", isOn: store.pageBool("spots.notifyOwn", false))
            SettingsRow("Re-notify after", help: "Don't notify again about your callsign until this long has passed.") {
                SettingsNumberField("Re-notify after", value: store.pageInt("spots.notifyCooldownMin", 10),
                                    range: 0...240, suffix: "min", zeroText: "every time")
            }
            Button("Clear spots now") { store.perform("spots.clear") }
                .buttonStyle(ConsoleChipButtonStyle(.warn))
        }
    }

    private var feedsCard: some View {
        let status = store.page("feeds.status", .map([:]))
        return SettingsCard("Spot feeds", subtitle: "Both pour into the same spot list as TCI") {
            SettingsCheck("Fetch DX spots from SpotHole (no logger needed)", isOn: store.pageBool("spothole.enabled", false))
            Group {
                SettingsRow("Sources", help: "Which SpotHole sub-feeds to include, e.g. Cluster, POTA, SOTA. Blank = every source.") {
                    SettingsTextField("SpotHole sources", text: store.pageString("spothole.sources", ""),
                                      placeholder: "Cluster,POTA  (blank = all)", width: 200)
                }
                SettingsCheck("Only the band I'm on", isOn: store.pageBool("spothole.bandOnly", true))
                SettingsRow("Poll every") {
                    SettingsNumberField("Poll every", value: store.pageInt("spothole.intervalSec", 30), range: 10...600,
                                        step: 10, suffix: "s")
                }
                SettingsRow("Initial age", help: "On connect, pull spots received within this window.") {
                    SettingsNumberField("Initial age", value: store.pageInt("spothole.maxAgeMin", 10), range: 1...120,
                                        suffix: "min")
                }
                statusRow("Refresh now", status["spotHole"]?.stringValue ?? "") { store.perform("spothole.refresh") }
            }
            .disabled(!store.pageBool("spothole.enabled", false).wrappedValue)

            Divider().overlay(LyraDS.Palette.chipBorder)

            SettingsCheck("Connect to a DX-cluster node (telnet)", isOn: store.pageBool("cluster.enabled", false))
            Group {
                SettingsRow("Host") {
                    SettingsTextField("Cluster host", text: store.pageString("cluster.host", ""),
                                      placeholder: "dxc.ve7cc.net", width: 200)
                }
                SettingsRow("Port") {
                    SettingsNumberField("Cluster port", value: store.pageInt("cluster.port", 7300), range: 1...65535)
                }
                SettingsRow("Login call", help: "Leave blank to use your callsign, or set a club or node-registered call.") {
                    SettingsTextField("Login call", text: store.pageString("cluster.loginCall", ""),
                                      placeholder: "defaults to your callsign", width: 200,
                                      transform: { $0.trimmingCharacters(in: .whitespaces).uppercased() })
                }
                SettingsRow("Login commands", help: "Sent right after login (node filters etc.). Separate several with ';'.") {
                    SettingsTextField("Login commands", text: store.pageString("cluster.loginCommands", ""),
                                      placeholder: "optional, e.g. set/ft8", width: 200)
                }
                statusRow("Reconnect", status["cluster"]?.stringValue ?? "",
                          isProblem: status["clusterFailing"]?.boolValue == true) { store.perform("cluster.reconnect") }
            }
            .disabled(!store.pageBool("cluster.enabled", false).wrappedValue)
        }
    }

    /// A problem says what failed and when the next try is, so none of it is cut off.
    private func statusRow(_ title: String, _ text: String, isProblem: Bool = false, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Button(title, action: action).buttonStyle(ConsoleChipButtonStyle(.plain))
            Text(text).font(.system(size: 11)).foregroundStyle(isProblem ? LyraDS.Palette.pink : LyraDS.Palette.textMuted)
                .lineLimit(isProblem ? nil : 2).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: QRV

    private var qrvCard: some View {
        let key = store.page("qrv.installKey", .string("")).stringValue ?? ""
        return SettingsCard("QRV board", subtitle: "Opt-in; off by default") {
            SettingsCheck("Enable QRV board", isOn: store.pageBool("qrv.optIn", false))
                .help("Publish a small presence record (call, band, mode, app) so other Lyra operators can see you are QRV. Lyra talks only to the QRV service, never to Discord.")
            SettingsRow("Callsign") {
                SettingsTextField("QRV callsign", text: store.pageString("qrv.callsign", ""), placeholder: "your callsign",
                                  width: 160, transform: { $0.trimmingCharacters(in: .whitespaces).uppercased() })
            }
            SettingsRow("Note") {
                SettingsTextField("QRV note", text: store.pageString("qrv.note", ""),
                                  placeholder: "optional, 40 characters, in-app only",
                                  transform: { String($0.trimmingCharacters(in: .whitespaces).prefix(40)) })
            }
            SettingsCheck("Share exact frequency", isOn: store.pageBool("qrv.shareHz", false))
                .help("Visible to anyone using the QRV service; never posted to Discord.")
            SettingsRow("API base URL") {
                SettingsTextField("QRV API base URL", text: store.pageString("qrv.apiBase", ""),
                                  placeholder: "https://qrvsdr.cc")
            }
            SettingsRow("Install key") {
                HStack(spacing: 8) {
                    Text(key.isEmpty ? "not issued yet (sent on first QRV)" : key)
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(LyraDS.Palette.textMuted)
                    Button("Regenerate") { store.perform("qrv.regenerateKey") }
                        .buttonStyle(ConsoleChipButtonStyle(.plain))
                        .help("Drop this install's key. The next QRV heartbeat asks the service for a new one.")
                }
            }
            SettingsNote("When QRV, Lyra posts call, band, mode and app to the API base URL. Exact Hz is included only if you tick the box above. The optional note stays in-app (the public Discord #qrv message never gets Hz or note). The service sees your IP in ordinary web logs. Going QRT (button, disable or quit) removes you from the roster.")
        }
    }
}

#Preview("Network") {
    let backend = MockSettingsBackend()
    backend.pageValues["tci.status"] = .map(["running": .bool(true), "clients": .int(2)])
    return NetworkSettingsPane(store: SettingsStore(backend: backend))
        .padding(20)
        .frame(width: 1000)
        .background(LyraDS.Palette.void)
}

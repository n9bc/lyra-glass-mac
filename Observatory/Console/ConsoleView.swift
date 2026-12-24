import SwiftUI

/// The native console: top bar, VFO row, body (receiver | display | band/mode),
/// transmit deck and status bar. Reads only the backend's snapshot and capabilities.
struct ConsoleView: View {
    let backend: any RadioBackend
    let displayStore: DisplayStore
    /// The top bar's gear runs this; nil leaves the gear disabled with its reason.
    let openSettings: (@MainActor () -> Void)?
    /// The LP-100A wattmeter, the band/mode column's last section while its tool is on; nil when the
    /// console has none (sample data).
    let lp100a: LP100AModel?
    /// The transmit deck's voice clips and CW macros: the engine's on the live console, samples otherwise.
    let keyer: KeyerStripModel
    /// Held for the view's lifetime: `NeonSpectrumView`'s renderer binds to the first bridge it sees,
    /// so creating one per body evaluation would leave it reading a stale instance. Both bridges
    /// share one `SpectrumPump`, so the two stacks drawing in one frame make a single engine pull.
    @State private var spectrum: SpectrumBridge
    @State private var subSpectrum: SpectrumBridge
    /// Stops the shared pump while the console window cannot be seen.
    @State private var occlusion: SpectrumOcclusionGate
    /// The live audio terrain, or nil on sample data. Its engine tap runs only while it is expanded,
    /// the window is visible and the radio is streaming.
    @State private var terrain: TerrainFeed?

    /// `spectrumSource` is where frames come from: the engine's facade on the live console,
    /// sample data otherwise.
    init(backend: any RadioBackend, displayStore: DisplayStore = DisplayStore(),
         spectrumSource: any SpectrumSource = SyntheticSpectrumSource(),
         terrainSource: (any TerrainAudioSource)? = nil,
         openSettings: (@MainActor () -> Void)? = nil,
         lp100a: LP100AModel? = nil, keyer: KeyerStripModel? = nil) {
        self.backend = backend
        self.displayStore = displayStore
        self.openSettings = openSettings
        self.lp100a = lp100a
        self.keyer = keyer ?? .sample()
        let pump = SpectrumPump(source: spectrumSource)
        _spectrum = State(initialValue: SpectrumBridge(pump: pump, receiver: .main))
        _subSpectrum = State(initialValue: SpectrumBridge(pump: pump, receiver: .sub))
        let feed = terrainSource.map { TerrainFeed(source: $0) }
        _terrain = State(initialValue: feed)
        _occlusion = State(initialValue: SpectrumOcclusionGate(pump: pump, terrain: feed))
    }

    var body: some View {
        let snapshot = backend.snapshot
        let gap = ConsoleLayout.gap
        VStack(spacing: gap) {
            TopBarView(snapshot: snapshot, capabilities: backend.capabilities, send: backend.send,
                       openSettings: openSettings)
                .frame(height: ConsoleLayout.topBarHeight)

            HStack(spacing: gap) {
                VFOPanelView(receiver: snapshot.main, title: "MAIN \u{00B7} \(snapshot.main.bandName)",
                             transmitState: snapshot.transmit.state,
                             focused: snapshot.session.focused == snapshot.main.id,
                             capabilities: backend.capabilities, zeroBeat: snapshot.session.zeroBeat,
                             send: backend.send)
                    .frame(maxHeight: .infinity)
                VFOCenterColumn(session: snapshot.session, sub: snapshot.sub,
                                splitTx: snapshot.main.splitTx || snapshot.sub.splitTx,
                                capabilities: backend.capabilities, send: backend.send)
                    .frame(width: ConsoleLayout.vfoCenterWidth)
                    .frame(maxHeight: .infinity)
                VFOPanelView(receiver: snapshot.sub, title: "SUB \u{00B7} \(snapshot.sub.bandName)",
                             transmitState: snapshot.transmit.state,
                             focused: snapshot.session.focused == snapshot.sub.id,
                             capabilities: backend.capabilities, send: backend.send)
                    .frame(maxHeight: .infinity)
            }
            .frame(height: ConsoleLayout.vfoRowHeight)

            HStack(spacing: gap) {
                ReceiverColumnView(snapshot: snapshot, capabilities: backend.capabilities, send: backend.send)
                DisplayAreaView(display: snapshot.display, notches: snapshot.dsp.notches,
                                main: snapshot.main, sub: snapshot.sub,
                                capabilities: backend.capabilities,
                                focused: snapshot.session.focused, store: displayStore,
                                subSpectrum: subSpectrum,
                                sampleSpectrum: DisplayAreaView.showsSampleMarker(backend.capabilities),
                                sampleWaterfall: DisplayAreaView.showsSampleMarker(backend.capabilities, for: .waterfall),
                                sampleTerrain: DisplayAreaView.showsSampleMarker(backend.capabilities, for: .audioTerrain),
                                terrain: terrain,
                                ctunEnabled: snapshot.session.ctunEnabled, send: backend.send)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                BandModeColumnView(snapshot: snapshot, capabilities: backend.capabilities, send: backend.send,
                                   lp100a: lp100a)
            }
            .frame(maxHeight: .infinity)

            TransmitDeckView(transmit: snapshot.transmit, keyer: keyer,
                             monitorTx: snapshot.audio.monitorTx, openTools: snapshot.session.openTools,
                             capabilities: backend.capabilities, send: backend.send)

            StatusBarView(snapshot: snapshot, capabilities: backend.capabilities)
                .frame(height: ConsoleLayout.statusBarHeight)
        }
        .padding(gap)
        .background(LyraDS.Palette.void)
        .background(ConsoleKeyMonitor(snapshot: { backend.snapshot }, send: backend.send, keyer: keyer))
        .background(ConsoleWindowAttachment { occlusion.watch($0) })
        // The pump pulls only from a streaming radio; otherwise the panes go blank and dim.
        .onChange(of: snapshot.connection.phase == .streaming, initial: true) { _, streaming in
            spectrum.setStreaming(streaming)
            subSpectrum.setStreaming(streaming)
            terrain?.isStreaming = streaming
        }
        .onChange(of: TerrainFeed.receives(snapshot.transmit.state), initial: true) { _, receiving in
            terrain?.hearing = receiving ? .receiver : .nothing
        }
        // The terrain spans Main's audio band: its receive filter's, FM's demodulated band, or
        // 0-3 kHz while the edges are unknown (`TerrainAxis.forReceiver`).
        .onChange(of: TerrainAxis.forReceiver(mode: snapshot.main.mode,
                                              filterHz: snapshot.display.mainFilterHz),
                  initial: true) { _, axis in
            terrain?.axis = axis
        }
        .onChange(of: displayStore.terrainExpanded, initial: true) { _, expanded in
            terrain?.isExpanded = expanded
        }
        .onAppear { terrain?.start() }
        .onDisappear { terrain?.stop() }
        .environment(spectrum)
        .preferredColorScheme(.dark)
        .frame(minWidth: ConsoleLayout.minWindow.width, minHeight: ConsoleLayout.minWindow.height)
    }
}

#Preview("Console 1600x1100") {
    ConsoleView(backend: MockRadioBackend())
        .frame(width: 1600, height: 1100)
}

#Preview("Console 1280x800") {
    ConsoleView(backend: MockRadioBackend())
        .frame(width: 1280, height: 800)
}

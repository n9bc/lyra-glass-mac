import Foundation
import SwiftUI
import Testing
@testable import Observatory

@MainActor @Suite struct DevicesPanelTests {
    private func model(_ store: LoggerSettingsStore) -> DevicesModel {
        let book = SatLogbook(log: { _ in }, parseAdif: { _ in [] }, entity: { _ in (nil, nil) }, position: { nil })
        return DevicesModel(settings: store, satellite: SatController(http: FakeHttpTransport(""), logbook: book), timing: .test)
    }

    /// `LoggerTest.eventually` for main-actor state.
    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + .seconds(30)
        while !condition(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        return condition()
    }

    @Test func theRotatorTurnsToTheStationInFocusAndFollowsTheSettings() async throws {
        let device = try await FakeDevice.start { $0 == "p" ? "10\n0\n" : "RPRT 0\n" }
        defer { device.stop() }
        let store = LoggerSettingsStore(url: nil), model = model(store)
        model.start()
        try store.update {
            $0.rotator.enabled = true
            $0.rotator.port = device.port
        }
        #expect(try await eventually { model.readings.rotator.link == .connected })
        #expect(model.settings.rotator.enabled)
        model.turn(to: BeamPath.long.heading(short: 47))
        #expect(try await eventually { device.received.contains("P 227.0 0") })
        #expect(try await eventually { model.readings.rotator.target == 227 })
        try store.update { $0.rotator.enabled = false }
        #expect(try await eventually { model.readings.rotator.link == .off })
        await model.stop()
    }

    /// The whole way from the mouse to the wire, on a pretend rotor. Moving the map must never move the antenna.
    @Test func aClickOnTheMapTurnsTheAntennaAndADragDoesNot() async throws {
        let device = try await FakeDevice.start { $0 == "p" ? "10\n0\n" : "RPRT 0\n" }
        defer { device.stop() }
        let s = try LoggerApp(radio: LyraRadioLink(backend: MockRadioBackend())).services.get()
        try s.settings.update {
            $0.station.grid = "EN61xm"
            $0.rotator.enabled = true
            $0.rotator.host = "127.0.0.1"
            $0.rotator.port = device.port
        }
        s.devices.start()
        #expect(try await eventually { s.devices.readings.rotator.link == .connected && s.devices.readings.rotator.heading != nil })
        s.worldMap.window.center.longitude = -88
        let size = CGSize(width: 900, height: 600)
        let host = NSHostingView(rootView: WorldMapPanelView(services: s, model: s.worldMap).frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // Gestures only work in a window that is on the screen, so this one is, unseen.
        _ = NSApplication.shared
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) async throws {
            let e = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: size.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(e)
            try await Task.sleep(for: .milliseconds(40))
        }
        func orders() -> [String] { device.received.filter { $0.hasPrefix("P ") } }
        let before = s.worldMap.window
        // Out and back again, to end where it began.
        try await mouse(.leftMouseDown, 600, 200)
        for x in stride(from: 605.0, through: 660, by: 5) { try await mouse(.leftMouseDragged, x, 200) }
        #expect(s.worldMap.window != before, "the map moved")
        for x in stride(from: 655.0, through: 600, by: -5) { try await mouse(.leftMouseDragged, x, 200) }
        try await mouse(.leftMouseUp, 600, 200)
        try await Task.sleep(for: .milliseconds(300))
        #expect(orders().isEmpty)
        try await mouse(.leftMouseDown, 600, 200)
        try await mouse(.leftMouseUp, 600, 200)
        #expect(try await eventually { orders().count == 1 && s.devices.readings.rotator.target != nil })
        s.devices.stopRotator()
        #expect(try await eventually { device.received.contains("S") && s.devices.readings.rotator.target == nil })
        // Off, the layer leaves the antenna alone.
        s.worldMap.toggle(.antenna)
        try await Task.sleep(for: .milliseconds(100))
        try await mouse(.leftMouseDown, 500, 250)
        try await mouse(.leftMouseUp, 500, 250)
        try await Task.sleep(for: .milliseconds(200))
        #expect(orders().count == 1)
        s.worldMap.toggle(.antenna)
        await s.devices.stop()
    }

    @Test func aFailedCommandIsShown() async throws {
        let model = model(LoggerSettingsStore(url: nil))
        model.setAmplifier(operating: true)
        #expect(try await eventually { model.problem?.hasPrefix("Power Genius: ") == true })
    }

    @Test(.enabled(if: PanelPictures.folder != nil)) func pictures() throws {
        let store = LoggerSettingsStore(url: nil)
        try PanelPictures.draw(DevicesPanelView(model: model(store)), name: "devices-none", size: CGSize(width: 560, height: 140))
        try store.update {
            $0.rotator.enabled = true
            $0.rotator.presets += [.init(name: "VK long path", azimuth: 240), .init(name: "JA", azimuth: 330)]
            $0.antennaGenius.enabled = true
            $0.tunerGenius.enabled = true
            $0.powerGenius.enabled = true
            $0.sat.enabled = true
            $0.sat.controllerIp = "192.168.1.60"
        }
        let m = model(store)
        var r = DevicesModel.Readings()
        r.rotator = .init(link: .connected, heading: 312, target: 47, isMoving: true)
        r.antenna.link = .connected
        r.antenna.name = "Shack 4O3A"
        r.antenna.status.antennas = [.init(id: 1, name: "Hex Beam"), .init(id: 2, name: "80m Dipole"), .init(id: 3, name: "6m Yagi")]
        r.antenna.status.bands = [5: "20m", 2: "80m"]
        r.antenna.status.ports = [1: .init(band: 5, rxAntenna: 1, txAntenna: 1, isTransmitting: true), 2: .init(band: 2, rxAntenna: 2, txAntenna: 2)]
        r.tuner.link = .connected
        r.tuner.status.take(reply: ["status fwd=50 swr=-17 freqA=14025 bandB=80 state=1 pttA=1 active=1 relayL=42 relayC1=118 relayC2=7"], to: "status")
        r.amplifier.link = .connected
        r.amplifier.status.take(reply: ["state=TRANSMIT_A bandA=20 biasA=RADIO_AB biasB=RADIO_AAB fwd=60.8 swr=-20 id=38.2 temp=44.2 meffa=HIGH_SWR"], to: "status")
        r.satellite.isActive = true
        r.satellite.take(.transponder(name: "FM voice", uplink: "145850000", uplinkMode: "FM", downlink: "436795000", downlinkMode: "FM"), at: Date())
        r.satellite.take(try #require(SatTrack(Data(#"{"mode":1,"satname":"SO-50","ttaos":0,"ttlos":412,"aosAZ":212.5,"losAZ":33,"az":178,"el":35,"satAZ":180,"satEL":35.5,"maxEL":48.2,"rng":950.2,"satAlt":605.9,"rssi":-97,"freq":[{"descr":"FM voice","upFreq":145850000,"downFreq":436795000,"dop_up":1318,"dop_down":-3950}]}"#.utf8))),
                         at: Date(), station: (40, -84))
        r.satellite.contacts = [.init(satellite: "SO-50", callsign: "K5P", grid: "EM12", mode: "FM"), .init(satellite: "SO-50", callsign: "VE3ABC", grid: "FN03", mode: "FM")]
        m.readings = r
        try PanelPictures.draw(DevicesPanelView(model: m, focusedCall: "DL6KVA", focusedBearing: 47), name: "devices", size: CGSize(width: 560, height: 1280))
        r.rotator = .init(link: .retrying(reason: "Connection refused."))
        r.antenna = .init(link: .searching)
        r.tuner = .init(link: .retrying(reason: "It did not answer."))
        r.amplifier.status.take(reply: ["state=STANDBY fwd=0 meffa=OK"], to: "status")
        r.satellite = .init()
        m.readings = r
        try PanelPictures.draw(DevicesPanelView(model: m), name: "devices-waiting", size: CGSize(width: 480, height: 820))
    }

    @Test func theNeedleTakesTheShortWayOverNorth() {
        #expect(Heading.unwrapped(10, near: 350) == 370)
        #expect(Heading.unwrapped(350, near: 370) == 350)
        #expect(Heading.unwrapped(90, near: 730) == 810)
    }

    @Test func aimingOnTheDial() {
        #expect(Heading.aimed(at: CGPoint(x: 100, y: 10), radius: 100) == 0)
        #expect(Heading.aimed(at: CGPoint(x: 190, y: 100), radius: 100) == 90)
        #expect(Heading.aimed(at: CGPoint(x: 10, y: 100), radius: 100) == 270)
        #expect(Heading.aimed(at: CGPoint(x: 105, y: 95), radius: 100) == nil, "the middle")
        #expect(Heading.aimed(at: CGPoint(x: 230, y: 100), radius: 100) == nil, "let go outside")
        #expect(["N", "NW", "N"] == [0, 312, 355].map(Heading.compassPoint))
    }

    @Test func theDialFitsEveryCard() {
        let usual = RotorLayout(CGSize(width: 486, height: 250)), small = RotorLayout(CGSize(width: 215, height: 140))
        #expect(usual.shape == .side && usual.dial == 250)
        #expect(RotorLayout(CGSize(width: 300, height: 480)).shape == .stacked)
        #expect(small.shape == .dialOnly && small.dial == 140)
        for w in stride(from: 60.0, through: 1600, by: 35) {
            for h in stride(from: 60.0, through: 1200, by: 35) {
                let l = RotorLayout(CGSize(width: w, height: h))
                #expect(l.dial > 0 && l.dial <= min(w, h))
            }
        }
    }

    @Test func theGlobeIsSeenFromAboveTheStation() throws {
        let home = Maidenhead.Point(latitude: 41.5, longitude: -88), berlin = Maidenhead.Point(latitude: 52.5, longitude: 13.4)
        let middle = try #require(EarthGlobe.place(x: 0, y: 0, over: home))
        #expect(abs(middle.latitude - 41.5) < 1e-9 && abs(middle.longitude + 88) < 1e-9)
        // A place is seen along its heading, at its distance.
        let path = PathTo(from: home, to: berlin), a = path.bearing * .pi / 180, out = try #require(EarthGlobe.reach(km: path.km))
        let seen = try #require(EarthGlobe.place(x: out * sin(a), y: out * cos(a), over: home))
        #expect(abs(seen.latitude - 52.5) < 0.01 && abs(seen.longitude - 13.4) < 0.01)
        #expect(EarthGlobe.place(x: 0.8, y: 0.8, over: home) == nil)
        #expect(EarthGlobe.reach(km: 15000) == nil, "beyond the horizon")
    }

    @Test func theGlobeIsLightByDayAndDarkByNight() throws {
        let globe = try #require(EarthGlobe()), kansas = Maidenhead.Point(latitude: 38.5, longitude: -98)
        func brightness(sunAt longitude: Double) throws -> Int {
            let image = try #require(globe.image(side: 64, over: kansas, sun: .init(latitude: 0, longitude: longitude)))
            let data = try #require(image.dataProvider?.data as Data?), i = (32 * 64 + 32) * 4
            #expect(data[3] == 0, "clear outside the globe")
            return Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2])
        }
        #expect(try brightness(sunAt: -98) > 2 * brightness(sunAt: 82))
    }

    @Test(.enabled(if: PanelPictures.folder != nil)) func rotorPictures() async throws {
        LoggerLook.shared.scheme = .init(accent: Color(hex: "#5B9BFF"), glassTop: Color(hex: "#2A2F3C"), glassBottom: Color(hex: "#10131B"))
        defer { LoggerLook.shared.scheme = nil }
        let store = LoggerSettingsStore(url: nil)
        try store.update { $0.rotator.enabled = true }
        let m = model(store)
        let home = Maidenhead.Point(latitude: 41.5, longitude: -88)
        func draw(_ name: String, _ w: CGFloat, _ h: CGFloat, call: String? = "DL6KVA", hour: Double = 14) async throws {
            await EarthPictures.shared.draw(side: 1024, over: home, at: Date(timeIntervalSince1970: 1_797_811_200 + hour * 3600))
            let view = DevicesPanelView(model: m, focusedCall: call, focusedBearing: call == nil ? nil : 47, focusedKm: call == nil ? nil : 7060, home: home)
                .environment(\.loggerHostTitle, "Station Devices").padding(12)
            try PanelPictures.draw(view, name: name, size: CGSize(width: w, height: h))
        }
        m.readings.rotator = .init(link: .connected, heading: 312, target: 47, isMoving: true)
        try await draw("rotor-default", 510, 274)
        try await draw("rotor-large", 860, 560)
        try await draw("rotor-tall", 320, 560)
        try await draw("rotor-small", 200, 170)
        m.readings.rotator = .init(link: .connected, heading: 47)
        try await draw("rotor-ready", 400, 210, call: nil)
        m.readings.rotator = .init(link: .retrying(reason: "Connection refused."))
        try await draw("rotor-off", 510, 274, call: nil)
        m.readings.rotator = .init(link: .connected, heading: 205, target: 130, isMoving: true)
        try await draw("rotor-night", 510, 274, hour: 5.5)
        try await draw("rotor-noon", 510, 274, hour: 18)
    }
}

import Foundation
import Observation

/// The station's devices as the Devices panel shows and commands them. Starting it connects the
/// devices that are switched on in the settings; the satellite controller logs its contacts
/// whether the panel is open or not, so start it with the logger and stop it when Lyra quits.
@MainActor @Observable
final class DevicesModel {
    struct Readings: Equatable {
        var rotator = RotatorStatus()
        var antenna = GeniusReading<AntennaGeniusStatus>()
        var tuner = GeniusReading<TunerGeniusStatus>()
        var amplifier = GeniusReading<PowerGeniusStatus>()
        var satellite = SatState()
    }

    var readings = Readings()
    private(set) var settings: LoggerSettings
    /// The last command that failed, until one succeeds.
    private(set) var problem: String?

    /// The rotor is the one device switched on, so it can have all the room.
    var showsOnlyRotor: Bool {
        settings.rotator.enabled && !(settings.antennaGenius.enabled || settings.tunerGenius.enabled || settings.powerGenius.enabled || settings.sat.enabled)
    }

    private let store: LoggerSettingsStore
    private let rotator: Rotator
    private let antenna: AntennaGenius
    private let tuner: TunerGenius
    private let amplifier: PowerGenius
    private let satellite: SatController
    private var tasks: [Task<Void, Never>] = []

    init(settings: LoggerSettingsStore, satellite: SatController, timing: DeviceTiming = .init()) {
        store = settings
        self.settings = settings.current
        self.satellite = satellite
        rotator = Rotator(timing: timing)
        antenna = AntennaGenius(timing: timing)
        tuner = TunerGenius(timing: timing)
        amplifier = PowerGenius(timing: timing)
    }

    func start() {
        guard tasks.isEmpty else { return }
        follow(rotator.changes) { $0.readings.rotator = $1 }
        follow(antenna.changes) { $0.readings.antenna = $1 }
        follow(tuner.changes) { $0.readings.tuner = $1 }
        follow(amplifier.changes) { $0.readings.amplifier = $1 }
        follow(satellite.changes) { $0.readings.satellite = $1 }
        let changes = store.changes.stream()
        tasks.append(Task { [weak self, store] in
            await self?.apply(store.current)
            for await s in changes { await self?.apply(s) }
        })
    }

    func stop() async {
        for t in tasks { t.cancel() }
        tasks = []
        await rotator.disconnect()
        await antenna.disconnect()
        await tuner.disconnect()
        await amplifier.disconnect()
        await satellite.disconnect()
        readings = Readings()
    }

    private func follow<T: Sendable>(_ changes: Broadcaster<T>, _ take: @escaping @MainActor (DevicesModel, T) -> Void) {
        let stream = changes.stream()
        tasks.append(Task { [weak self] in
            for await value in stream {
                guard let self else { return }
                take(self, value)
            }
        })
    }

    private func apply(_ s: LoggerSettings) async {
        guard !Task.isCancelled else { return }
        settings = s
        await rotator.apply(s.rotator)
        await antenna.apply(s.antennaGenius)
        await tuner.apply(s.tunerGenius)
        await amplifier.apply(s.powerGenius)
        await satellite.apply(s.sat)
    }

    // MARK: Commands. Each one is a click; nothing here runs by itself.

    func turn(to heading: Double) { command("Rotator") { [rotator] in try await rotator.turn(to: heading) } }
    func stopRotator() { command("Rotator") { [rotator] in try await rotator.stop() } }
    func select(antenna id: Int, port: Int) {
        command("Antenna Genius") { [antenna] in try await antenna.select(antenna: id, port: port) }
    }
    func autotune() { command("Tuner Genius") { [tuner] in try await tuner.autotune() } }
    func setTuner(bypassed: Bool) { command("Tuner Genius") { [tuner] in try await tuner.set(bypassed: bypassed) } }
    func setTuner(operating: Bool) { command("Tuner Genius") { [tuner] in try await tuner.set(operating: operating) } }
    func activate(radio: Int) { command("Tuner Genius") { [tuner] in try await tuner.activate(radio: radio) } }
    func setAmplifier(operating: Bool) {
        command("Power Genius") { [amplifier] in try await amplifier.set(operating: operating) }
    }
    func setSatellite(active: Bool) { command("Satellites") { [satellite] in await satellite.set(active: active) } }

    private func command(_ device: String, _ body: @escaping @Sendable () async throws -> Void) {
        Task {
            do {
                try await body()
                problem = nil
            } catch {
                problem = "\(device): \(error.localizedDescription)"
            }
        }
    }
}

import AppKit
import Testing
@testable import Observatory

@MainActor
struct MicPickerTests {
    private func store(source: String, device: Int = 0) -> (SettingsStore, MockSettingsBackend) {
        var values = MockSettingsBackend.defaults
        values["micSource"] = .string(source)
        let backend = MockSettingsBackend(values: values)
        backend.pageValues = ["audio.micDevices": .list([.string("macOS default input"), .string("USB Mic")]),
                              "audio.micDevice": .int(device)]
        return (SettingsStore(backend: backend), backend)
    }

    /// The Mac's mics must be offered whatever the source is now, or a USB mic looks missing.
    @Test func usbMicsShowEvenWhenAnotherSourceIsInUse() {
        let (s, _) = store(source: "tci")
        #expect(MicChoice.all(s).map(\.title).contains("USB Mic"))
        #expect(MicChoice.current(s)?.source == "tci")
    }

    @Test func choosingAUsbMicSetsTheSourceAndTheDevice() {
        let (s, backend) = store(source: "tci")
        MicChoice.all(s).first { $0.title == "USB Mic" }?.choose(s)
        #expect(backend.values["micSource"] == .string("micpc"))
        #expect(backend.pageValues["audio.micDevice"] == .int(1))
        #expect(MicChoice.current(s)?.title == "USB Mic")
    }

    @Test func theRadiosJackLeavesTheMacDeviceAlone() {
        let (s, backend) = store(source: "micpc", device: 1)
        MicChoice.all(s).first { $0.source == "mic1" }?.choose(s)
        #expect(backend.values["micSource"] == .string("mic1"))
        #expect(backend.pageValues["audio.micDevice"] == .int(1))
    }
}

struct SettingsWindowFrameTests {
    private let screen = NSRect(x: 0, y: 0, width: 1512, height: 944)

    @Test func aFrameFromAWiderScreenComesBackOnScreen() {
        let f = SettingsWindowController.fitted(NSRect(x: 965, y: 298, width: 2423, height: 780), in: screen, maxWidth: 1280)
        #expect(f.width == 1280 && f.height == 780)
        #expect(screen.contains(f))
    }

    @Test func aFrameThatFitsIsLeftAlone() {
        let f = NSRect(x: 100, y: 80, width: 1180, height: 780)
        #expect(SettingsWindowController.fitted(f, in: screen, maxWidth: 1280) == f)
    }

    @Test func aScreenLeftOfTheMainOneWorksToo() {
        let left = NSRect(x: -1920, y: 0, width: 1920, height: 1080)
        let f = SettingsWindowController.fitted(NSRect(x: -200, y: 900, width: 1180, height: 780), in: left, maxWidth: 1280)
        #expect(left.contains(f))
    }
}

// Lyra Glass: the Audio button in the title bar, which plays the last seconds again, and its keys. The audio is kept and played by the engine
// (src/dsp/InstantReplay.h).
import SwiftUI

@MainActor @Observable
final class ReplayModel {
    /// How far back the replay started, in seconds; 0 while the audio is live.
    private(set) var back = 0
    @ObservationIgnored private let press: () -> Void
    @ObservationIgnored private let stop: () -> Void
    @ObservationIgnored private let read: () -> Int
    @ObservationIgnored private var watch: Task<Void, Never>?

    init(press: @escaping () -> Void, stop: @escaping () -> Void, read: @escaping () -> Int) {
        (self.press, self.stop, self.read) = (press, stop, read)
    }

    /// 15 seconds back; while one plays, 15 more, up to a minute.
    func goBack() { press(); follow() }
    func goLive() { stop(); back = 0; follow() }

    /// The engine ends a replay itself: at its end, or when the radio transmits.
    private func follow() {
        watch?.cancel()
        watch = Task { [weak self] in
            repeat {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self else { return }
                if back != read() { back = read() }
            } while self?.back != 0
        }
    }
}

extension GlassDesk {
    /// Only while receiving: a press kept for later would play old audio at the next connect.
    /// Nor while the whole band replays: the last seconds of audio are not the radio's then.
    var canReplay: Bool { backend.snapshot.connection.phase == .streaming && backend.snapshot.transmit.state == .idle && band?.active != true }
}

struct ReplayControl: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        if let replay = desk.replay {
            let ready = desk.canReplay
            HStack(spacing: 5) {
                Chip(title: replay.back == 0 ? "Audio" : "Audio \(replay.back) s back", on: replay.back > 0) { replay.goBack() }
                    .help("Hear the last 15 seconds again. Press again for 15 more, up to a minute. Command-R")
                    .disabled(!ready).opacity(ready ? 1 : 0.45)
                if replay.back > 0 { Chip(title: "Stop", on: false) { replay.goLive() }.help("Stop and go back to the live audio") }
            }
            .fixedSize()
        }
    }
}

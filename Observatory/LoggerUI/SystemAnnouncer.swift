import AppKit
import AVFoundation

/// Speaks with the voice chosen in the logger's settings.
@MainActor final class SystemAnnouncer: LoggerAnnouncer {
    private let settings: LoggerSettingsStore
    private let speech = AVSpeechSynthesizer()

    init(settings: LoggerSettingsStore) { self.settings = settings }

    func say(_ text: String) {
        let voice = settings.current.voice
        let u = AVSpeechUtterance(string: text)
        if let v = voice.identifier.nonBlank.flatMap(AVSpeechSynthesisVoice.init(identifier:)) { u.voice = v }
        // The setting is a multiple of normal speed.
        u.rate = min(max(Float(voice.rate) * AVSpeechUtteranceDefaultSpeechRate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        u.volume = Float(min(max(voice.volume, 0), 1))
        speech.stopSpeaking(at: .immediate)
        speech.speak(u)
    }

    /// A chime that is still sounding is enough.
    func chime() {
        guard let sound = NSSound(named: "Glass"), !sound.isPlaying else { return }
        sound.volume = Float(min(max(settings.current.voice.volume, 0), 1))
        sound.play()
    }
}

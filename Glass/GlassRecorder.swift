// Lyra Glass: records its own window for 15 or 30 seconds, with its sound, as a sharp video.
//
// Only this app's window is captured, so macOS needs no screen recording permission
// (SCShareableContent's current-process content). Nothing is sent anywhere: the file stays in Movies/Lyra Glass.
import AVFoundation
import ScreenCaptureKit
import SwiftUI

@MainActor @Observable
final class WindowRecorder {
    enum State: Equatable { case idle, recording(left: Int), saving, done(URL) }
    private(set) var state = State.idle
    /// How long a recording runs. Remembered.
    var seconds = UserDefaults.standard.integer(forKey: "recordSeconds") == 30 ? 30 : 15 {
        didSet { UserDefaults.standard.set(seconds, forKey: "recordSeconds") }
    }
    @ObservationIgnored private var run: Task<Void, Never>?
    /// Says what went wrong.
    @ObservationIgnored var say: (String) -> Void = { _ in }

    static var folder: URL { URL.moviesDirectory.appending(path: "Lyra Glass", directoryHint: .isDirectory) }

    static func fileName(_ date: Date, _ zone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Lyra Glass \(f.string(from: date)).mp4"
    }

    /// Two pixels for each point, with even sides, as H.264 wants. On a Retina screen that is every pixel there is. On
    /// another it doubles each one, because H.264 keeps color at half the detail and would smear small colored text.
    /// A window too big for that keeps its own pixels: any size in between blurs every letter.
    static func videoSize(_ window: CGSize, pixels: CGFloat) -> (width: Int, height: Int) {
        func fits(_ s: CGFloat) -> Bool { max(window.width, window.height) * s <= 4096 && window.width * window.height * s * s <= 4096 * 2304 }
        let most = min(4096 / max(window.width, window.height, 1), (4096 * 2304 / max(window.width * window.height, 1)).squareRoot())
        let scale = fits(2) ? 2 : fits(pixels) ? pixels : most
        return (max(2, Int(window.width * scale) / 2 * 2), max(2, Int(window.height * scale) / 2 * 2))
    }

    /// The picture's bits per second. Fewer smear the small text behind a moving waterfall.
    static let videoBits = 12_000_000

    var isBusy: Bool { switch state { case .recording, .saving: true; case .idle, .done: false } }

    /// Ends a recording early and keeps what there is. A second press changes nothing.
    func stop() { if case .recording = state { run?.cancel() } }

    /// Starts, or stops.
    func toggle(_ window: NSWindow?) {
        switch state {
        case .recording: stop()
        case .saving: break
        case .idle, .done:
            guard let window else { return }
            let length = seconds
            state = .recording(left: length)
            run = Task { await record(CGWindowID(window.windowNumber), length) }
        }
    }

    func dismiss() { if case .done = state { state = .idle } }

    private func record(_ id: CGWindowID, _ length: Int) async {
        var film: VideoFile?
        do {
            let content = try await SCShareableContent.currentProcess
            guard !Task.isCancelled else { throw Problem.nothing }
            guard let window = content.windows.first(where: { $0.windowID == id }) else { throw Problem.noWindow }
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            let url = Self.folder.appending(path: Self.fileName(.now))
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let size = Self.videoSize(filter.contentRect.size, pixels: CGFloat(filter.pointPixelScale))
            let config = SCStreamConfiguration()
            (config.width, config.height) = size
            config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            config.scalesToFit = true
            config.captureResolution = .best
            config.capturesAudio = true
            config.sampleRate = 48_000
            config.channelCount = 2
            let file = try VideoFile(url: url, width: size.width, height: size.height, bits: Self.videoBits)
            film = file
            let stream = SCStream(filter: filter, configuration: config, delegate: nil)
            try stream.addStreamOutput(file, type: .screen, sampleHandlerQueue: file.queue)
            try stream.addStreamOutput(file, type: .audio, sampleHandlerQueue: file.queue)
            try await stream.startCapture()
            for left in stride(from: length, to: 0, by: -1) where !Task.isCancelled {
                state = .recording(left: left)
                try? await Task.sleep(for: .seconds(1))
            }
            state = .saving
            let stopped = ContinuousClock.now
            try? await stream.stopCapture()
            try await file.finish()
            await settle(since: stopped)
            state = .done(url)
        } catch {
            film?.discard()
            let isStop = Task.isCancelled && (error as? Problem) == .nothing
            state = .saving
            await settle(since: .now)
            state = .idle
            say(isStop ? "Stopped before the first picture, so there is no video." : "Couldn't record: \(error.localizedDescription)")
        }
    }

    /// Keeps "Saving…" up for as long as a double-click takes, so a second click on Stop does not land on the
    /// buttons that come back in its place. In a task of its own: this one is cancelled, and would not wait.
    private func settle(since start: ContinuousClock.Instant) async {
        let until = start + .seconds(NSEvent.doubleClickInterval)
        await Task { try? await Task.sleep(until: until, clock: .continuous) }.value
    }

    enum Problem: LocalizedError {
        case noWindow, nothing
        var errorDescription: String? { self == .noWindow ? "the window was not found" : "no picture arrived" }
    }
}

/// Writes the picture and sound to an MP4. Everything after init runs on `queue`.
fileprivate final class VideoFile: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "lyra.glass.recorder")
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput
    private var started = false

    static let audioBits = 128_000

    init(url: URL, width: Int, height: Int, bits: Int) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bits, AVVideoMaxKeyFrameIntervalKey: 60,
                                              AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        ])
        audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: Self.audioBits,
        ])
        for input in [video, audio] {
            input.expectsMediaDataInRealTime = true
            writer.add(input)
        }
        super.init()
        guard writer.startWriting() else { throw writer.error ?? WindowRecorder.Problem.nothing }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) { add(sample, type) }

    func add(_ sample: CMSampleBuffer, _ type: SCStreamOutputType) {
        guard sample.isValid else { return }
        switch type {
        case .screen:
            // A frame that did not change carries no picture.
            guard sample.imageBuffer != nil else { return }
            if !started {
                started = true
                writer.startSession(atSourceTime: sample.presentationTimeStamp)
            }
            if video.isReadyForMoreMediaData { video.append(sample) }
        case .audio: if started, audio.isReadyForMoreMediaData { audio.append(sample) }
        default: break
        }
    }

    func finish() async throws {
        let ok = await withCheckedContinuation { done in
            queue.async { [self] in
                guard started else { done.resume(returning: false); return }
                video.markAsFinished()
                audio.markAsFinished()
                writer.finishWriting { done.resume(returning: self.writer.status == .completed) }
            }
        }
        if !ok { throw writer.error ?? WindowRecorder.Problem.nothing }
    }

    /// Leaves no broken file behind.
    func discard() {
        queue.sync {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: writer.outputURL)
        }
    }
}

struct RecordControl: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        let recorder = desk.recorder
        HStack(spacing: 5) {
            // What shows while it records takes the room of the usual buttons, so the title bar stays as it is.
            ZStack(alignment: .leading) {
                start(recorder).opacity(recorder.isBusy ? 0 : 1).disabled(recorder.isBusy).accessibilityHidden(recorder.isBusy)
                if case .recording(let left) = recorder.state {
                    HStack(spacing: 5) {
                        // Padded with a space as wide as a digit, so Stop stays where it is.
                        Chip(title: "\u{25CF} \(left < 10 ? "\u{2007}" : "")\(left) s", on: true, alert: true) { recorder.stop() }
                            .accessibilityLabel("Recording, \(left) seconds left")
                        Chip(title: "Stop", on: false) { recorder.stop() }
                    }
                    .help("Stop now and keep the video so far")
                } else if recorder.state == .saving {
                    Chip(title: "Saving\u{2026}", on: false) {}.disabled(true)
                }
            }
            if case .done(let url) = recorder.state {
                Chip(title: "Show", on: false) { NSWorkspace.shared.activateFileViewerSelecting([url]) }.help("Show \(url.lastPathComponent) in Finder")
                Chip(title: "\u{2715}", on: false) { recorder.dismiss() }.accessibilityLabel("Hide the Show button")
            }
        }
        .fixedSize()
    }

    private func start(_ recorder: WindowRecorder) -> some View {
        HStack(spacing: 5) {
            Chip(title: "Video", on: false) { recorder.toggle(desk.hub) }
                .help("Record this window for \(recorder.seconds) seconds, with its sound")
            HStack(spacing: 2) {
                ForEach([15, 30], id: \.self) { s in
                    Chip(title: "\(s) s", on: recorder.seconds == s) { recorder.seconds = s }
                        .help("Make videos \(s) seconds long")
                        .accessibilityLabel("Video length \(s) seconds")
                        .accessibilityAddTraits(recorder.seconds == s ? .isSelected : [])
                }
            }
        }
    }
}

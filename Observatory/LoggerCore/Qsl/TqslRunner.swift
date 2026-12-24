import Foundation

/// Runs the operator's TQSL, an outside program, by argument list (never through a shell), with
/// a time limit.
///
/// TQSL's only way to take a certificate password is `-p` on its command line, where every user of
/// the Mac can read it in the process list. So Lyra never passes one: a callsign certificate
/// with a password has to be unlocked in TQSL itself.
struct TqslRunner: Sendable {
    struct Run: Equatable, Sendable {
        var exitCode: Int32
        var output: String
        var errors: String
        var timedOut = false
    }

    var timeLimit: Duration = .seconds(300)
    /// TQSL prints a few lines; a program that prints without end is cut off here.
    static let maxOutput = 256 * 1024

    /// `tqsl -d -q [-l location] -u file`: no duplicate prompt, quit when done, sign and upload.
    static func uploadArguments(file: URL, stationLocation: String) -> [String] {
        var args = ["-d", "-q"]
        if let l = stationLocation.nonBlank { args += ["-l", l] }
        return args + ["-u", file.path]
    }

    func upload(tqsl: URL, file: URL, stationLocation: String) async throws -> Run {
        try await run(tqsl, Self.uploadArguments(file: file, stationLocation: stationLocation))
    }

    /// TQSL's version line, for the settings' Test button.
    func version(tqsl: URL) async -> (ok: Bool, text: String) {
        do {
            let r = try await run(tqsl, ["--version"])
            // Some builds print it on stderr.
            let said = (r.output.nonBlank ?? r.errors).trimmed
            if r.timedOut { return (false, "TQSL did not answer in time.") }
            return r.exitCode == 0 || !said.isEmpty ? (true, said.isEmpty ? "TQSL runs." : said) : (false, "TQSL stopped with code \(r.exitCode).")
        } catch {
            return (false, "TQSL could not be started: \(error.localizedDescription)")
        }
    }

    func run(_ executable: URL, _ arguments: [String]) async throws -> Run {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let outText = Self.collect(out), errText = Self.collect(err)
        let box = ProcessBox(process)
        let watchdog = Task { [timeLimit] in
            try? await Task.sleep(for: timeLimit)
            if !Task.isCancelled { box.stop(timedOut: true) }
        }
        defer { watchdog.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                process.terminationHandler = { _ in c.resume() }
                do { try process.run() } catch {
                    process.terminationHandler = nil
                    c.resume(throwing: error)
                }
            }
        } onCancel: { box.stop() }
        let result = finish(box, out: out, err: err, outText: outText, errText: errText)
        try Task.checkCancellation()
        return result
    }

    private func finish(_ box: ProcessBox, out: Pipe, err: Pipe, outText: Locked<Data>, errText: Locked<Data>) -> Run {
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        func text(_ pipe: Pipe, _ got: Locked<Data>) -> String {
            let rest = (try? pipe.fileHandleForReading.readToEnd()) ?? nil
            return got.withLock { d in
                if let rest { d.append(rest.prefix(max(0, Self.maxOutput - d.count))) }
                return String(decoding: d, as: UTF8.self)
            }
        }
        return Run(exitCode: box.process.terminationStatus, output: text(out, outText), errors: text(err, errText),
                   timedOut: box.didTimeOut)
    }

    private static func collect(_ pipe: Pipe) -> Locked<Data> {
        let got = Locked(Data())
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            got.withLock { if $0.count < maxOutput { $0.append(d.prefix(maxOutput - $0.count)) } }
        }
        return got
    }
}

/// The running program, for the watchdog and for cancelling.
private final class ProcessBox: @unchecked Sendable {
    let process: Process
    private let timedOut = Locked(false)
    init(_ process: Process) { self.process = process }
    var didTimeOut: Bool { timedOut.withLock { $0 } }

    func stop(timedOut: Bool = false) {
        if timedOut { self.timedOut.withLock { $0 = true } }
        guard process.isRunning else { return }
        process.terminate()
        // A program that ignores the polite request is stopped outright a moment later.
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

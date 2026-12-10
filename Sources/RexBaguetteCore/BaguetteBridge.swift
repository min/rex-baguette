import Darwin
import Foundation

public struct SimulatorDimensions: Equatable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    /// Estimates logical point dimensions from a stream frame when baguette cannot report them.
    /// Phone-shaped screens (taller than 16:10) with a long side of 1800+ native pixels render
    /// at 3x; everything else, including every iPad, renders at 2x.
    public static func estimated(frameWidth: Int, frameHeight: Int, streamScale: Int) -> Self {
        let nativeW = Double(frameWidth * max(1, streamScale))
        let nativeH = Double(frameHeight * max(1, streamScale))
        let longSide = max(nativeW, nativeH)
        let shortSide = max(1.0, min(nativeW, nativeH))
        let isPhoneShaped = longSide / shortSide > 1.6
        let divisor = isPhoneShaped && longSide >= 1800 ? 3.0 : 2.0
        return Self(width: (nativeW / divisor).rounded(), height: (nativeH / divisor).rounded())
    }
}

struct BinaryProcessOutput {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
}

struct ProcessOutput {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

/// Manages child `baguette` processes:
/// - `baguette boot` (optional)
/// - `baguette describe-ui` / `baguette chrome layout` for accurate point dimensions
/// - `baguette stream --format mjpeg` for live framebuffer streaming + runtime retuning
/// - persistent `baguette input` process for low-latency JSONL touch/key/button gestures
/// - `baguette orientation` for rotation
public final class BaguetteBridge {
    public let baguettePath: String
    public let udid: String
    public let deviceSet: String?

    var streamProcess: Process?
    var streamStdin: FileHandle?
    var inputProcess: Process?
    var inputStdin: FileHandle?

    let inputQueue = DispatchQueue(label: "rex.baguette.input")
    let streamQueue = DispatchQueue(label: "rex.baguette.stream")
    let parser = MJPEGParser()

    /// Guards `stopped`, `streamProcess` and `streamStdin`, which are touched from the caller's
    /// queue, `streamQueue`, and Foundation's process-termination thread.
    private let stateLock = NSLock()
    private var stopped = false
    /// Only read and written on `streamQueue`.
    var receivedAnyStreamFrame = false
    var fallbackActive = false

    public var onFrame: ((Data) -> Void)?
    public var onStatus: ((String) -> Void)?
    public var onStreamEnded: ((Int32, String) -> Void)?

    public init(baguettePath: String, udid: String, deviceSet: String? = nil) {
        self.baguettePath = baguettePath
        self.udid = udid
        self.deviceSet = deviceSet
    }

    /// True once `stop()` has been called; a stopped bridge never spawns another process.
    public var isStopped: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }

    /// Creates a pipe for a child's stdin whose write end reports `EPIPE` instead of raising
    /// `SIGPIPE` once the child has exited, so a late command can never kill the streamer.
    static func makeStdinPipe() -> Pipe {
        let pipe = Pipe()
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        return pipe
    }

    func baseArgs(subcommand: String) -> [String] {
        var args = [subcommand, "--udid", udid]
        if let deviceSet, !deviceSet.isEmpty {
            args.append(contentsOf: ["--device-set", deviceSet])
        }
        return args
    }

    /// Starts `baguette stream --format mjpeg` and delivers complete JPEG frames to `onFrame`.
    /// Does nothing if the bridge was already stopped (e.g. the user switched simulators while
    /// this one was still booting), so a stream that nothing would terminate is never spawned.
    public func startStream(fps: Int, quality: Double, scale: Int) throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !stopped else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: baguettePath)
        var args = baseArgs(subcommand: "stream")
        args.append(contentsOf: [
            "--format", "mjpeg",
            "--fps", "\(fps)",
            "--quality", String(format: "%.2f", quality),
            "--scale", "\(scale)",
        ])
        proc.arguments = args

        let stdinPipe = Self.makeStdinPipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        attachStreamPipeHandlers(
            proc: proc,
            stdoutPipe: stdoutPipe,
            stderrPipe: stderrPipe,
            quality: quality,
            scale: scale
        )

        do {
            try proc.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        streamProcess = proc
        streamStdin = stdinPipe.fileHandleForWriting
    }

    private func attachStreamPipeHandlers(
        proc: Process,
        stdoutPipe: Pipe,
        stderrPipe: Pipe,
        quality: Double,
        scale: Int
    ) {
        let stderrLock = NSLock()
        var stderrBuffer = Data()
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            stderrLock.lock()
            if stderrBuffer.count < 8192 {
                stderrBuffer.append(chunk)
            }
            stderrLock.unlock()
        }

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            guard let self else { return }
            streamQueue.async {
                let frames = self.parser.append(chunk: chunk)
                if let latest = frames.last {
                    self.receivedAnyStreamFrame = true
                    self.onFrame?(latest)
                }
            }
        }

        proc.terminationHandler = { [weak self] process in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            guard let self, !releaseStreamStdin(process: process) else { return }
            stderrLock.lock()
            let errText = String(data: stderrBuffer, encoding: .utf8) ?? ""
            stderrLock.unlock()
            let status = process.terminationStatus
            // Hop to streamQueue so frames that are still queued are counted before deciding
            // whether the stream ever produced one.
            streamQueue.async {
                self.handleStreamTermination(status: status, errText: errText, quality: quality, scale: scale)
            }
        }
    }

    public func setFPS(fps: Int) {
        sendStreamCommand(payload: ["cmd": "set_fps", "fps": fps])
    }

    public func setScale(scale: Int) {
        sendStreamCommand(payload: ["cmd": "set_scale", "scale": scale])
    }

    public func requestSnapshot() {
        sendStreamCommand(payload: ["cmd": "snapshot"])
    }

    public func stop() {
        stateLock.lock()
        stopped = true
        let proc = streamProcess
        streamProcess = nil
        streamStdin = nil
        stateLock.unlock()

        if let proc, proc.isRunning {
            proc.terminate()
        }

        inputQueue.sync {
            if let proc = inputProcess {
                if proc.isRunning {
                    proc.terminate()
                }
                inputProcess = nil
            }
            inputStdin = nil
        }
    }

    /// Drops the stdin handle of a stream process that has exited, so later commands are skipped
    /// instead of being written to a closed pipe. Returns whether the bridge was stopped.
    private func releaseStreamStdin(process: Process) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if streamProcess === process {
            streamStdin = nil
        }
        return stopped
    }

    private func currentStreamStdin() -> FileHandle? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return streamStdin
    }

    private func handleStreamTermination(status: Int32, errText: String, quality: Double, scale: Int) {
        guard !isStopped else { return }
        if !receivedAnyStreamFrame, !fallbackActive {
            fallbackActive = true
            onStatus?("stream unavailable (exit \(status)) — screenshot fallback (try: brew upgrade baguette)")
            runScreenshotFallbackLoop(quality: quality, scale: scale)
            return
        }
        onStreamEnded?(status, errText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func sendStreamCommand(payload: [String: Any]) {
        streamQueue.async { [weak self] in
            guard let self,
                  let handle = currentStreamStdin(),
                  var data = try? JSONSerialization.data(withJSONObject: payload) else {
                return
            }
            data.append(0x0A)
            try? handle.write(contentsOf: data)
        }
    }

    private func runScreenshotFallbackLoop(quality: Double, scale: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var consecutiveFailures = 0
            while let self, !isStopped {
                var args = baseArgs(subcommand: "screenshot")
                args.append(contentsOf: ["--quality", String(format: "%.2f", quality), "--scale", "\(scale)"])
                let res = runCommandSyncBinary(args: args, timeout: 10)
                if isStopped {
                    break
                }

                if res.exitCode == 0, res.stdout.count > 2, res.stdout[0] == 0xFF, res.stdout[1] == 0xD8 {
                    consecutiveFailures = 0
                    onFrame?(res.stdout)
                } else {
                    consecutiveFailures += 1
                    if consecutiveFailures >= 5 {
                        let errMsg = String(data: res.stderr, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "screenshot failed"
                        onStreamEnded?(res.exitCode, errMsg)
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.25)
                }
            }
        }
    }
}

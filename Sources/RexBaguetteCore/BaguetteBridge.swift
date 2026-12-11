import Darwin
import Foundation

public struct SimulatorDimensions: Equatable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    public static func estimated(frameWidth: Int, frameHeight: Int, streamScale: Int) -> Self {
        let nativeW = Double(frameWidth * max(1, streamScale))
        let nativeH = Double(frameHeight * max(1, streamScale))
        let longSide = max(nativeW, nativeH)
        let divisor = (longSide / max(1.0, min(nativeW, nativeH)) > 1.6 && longSide >= 1800) ? 3.0 : 2.0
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

struct PipedProcess {
    let proc: Process
    let stdin: Pipe
    let stdout: Pipe
    let stderr: Pipe
}

/// Manages child `baguette` processes: boot, dimension queries, MJPEG stream, and persistent input.
public final class BaguetteBridge {
    public let baguettePath: String
    public let udid: String
    public let deviceSet: String?
    public var onFrame: ((Data) -> Void)?
    public var onStatus: ((String) -> Void)?
    public var onStreamEnded: ((Int32, String) -> Void)?

    var streamProcess: Process?
    var streamStdin: FileHandle?
    var inputProcess: Process?
    var inputStdin: FileHandle?
    let inputQueue = DispatchQueue(label: "rex.baguette.input")
    let streamQueue = DispatchQueue(label: "rex.baguette.stream")
    let parser = MJPEGParser()
    var receivedAnyStreamFrame = false
    var fallbackActive = false

    private let stateLock = NSLock()
    private var stopped = false

    public init(baguettePath: String, udid: String, deviceSet: String? = nil) {
        self.baguettePath = baguettePath
        self.udid = udid
        self.deviceSet = deviceSet
    }

    public var isStopped: Bool {
        stateLock.withLock { stopped }
    }

    static func makeStdinPipe() -> Pipe {
        let pipe = Pipe()
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        return pipe
    }

    static func writeJSONLine(handle: FileHandle, payload: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        data.append(0x0A)
        try? handle.write(contentsOf: data)
    }

    static func readPipe(pipe: Pipe, onData: @escaping (Data) -> Void) {
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil; return
            }
            onData(chunk)
        }
    }

    func args(subcommands: [String], includeUDID: Bool = true) -> [String] {
        var out = subcommands
        if includeUDID {
            out.append(contentsOf: ["--udid", udid])
        }
        if let deviceSet, !deviceSet.isEmpty {
            out.append(contentsOf: ["--device-set", deviceSet])
        }
        return out
    }

    func makePipedProcess(args: [String]) -> PipedProcess {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: baguettePath)
        proc.arguments = args
        let stdinPipe = Self.makeStdinPipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        return PipedProcess(proc: proc, stdin: stdinPipe, stdout: stdoutPipe, stderr: stderrPipe)
    }

    public func startStream(fps: Int, quality: Double, scale: Int) throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !stopped else { return }

        let streamArgs = args(subcommands: ["stream"]) + [
            "--format", "mjpeg", "--fps", "\(fps)",
            "--quality", String(format: "%.2f", quality), "--scale", "\(scale)",
        ]
        let piped = makePipedProcess(args: streamArgs)
        let stderrLock = NSLock()
        var stderrBuffer = Data()
        Self.readPipe(pipe: piped.stderr) { chunk in
            stderrLock.withLock {
                if stderrBuffer.count < 8192 {
                    stderrBuffer.append(chunk)
                }
            }
        }
        Self.readPipe(pipe: piped.stdout) { [weak self] chunk in
            self?.streamQueue.async { [weak self] in
                guard let self, let latest = parser.append(chunk: chunk).last else { return }
                receivedAnyStreamFrame = true
                onFrame?(latest)
            }
        }
        piped.proc.terminationHandler = { [weak self] process in
            piped.stdout.fileHandleForReading.readabilityHandler = nil
            piped.stderr.fileHandleForReading.readabilityHandler = nil
            guard let self, !stateLock.withLock({
                if self.streamProcess === process {
                    self.streamStdin = nil
                }
                return self.stopped
            }) else { return }
            let errText = stderrLock.withLock { String(data: stderrBuffer, encoding: .utf8) ?? "" }
            let status = process.terminationStatus
            streamQueue.async {
                self.handleStreamTermination(status: status, errText: errText, quality: quality, scale: scale)
            }
        }
        do { try piped.proc.run() } catch {
            piped.stdout.fileHandleForReading.readabilityHandler = nil
            piped.stderr.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        streamProcess = piped.proc
        streamStdin = piped.stdin.fileHandleForWriting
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
        let proc: Process? = stateLock.withLock {
            stopped = true
            let existing = streamProcess
            streamProcess = nil
            streamStdin = nil
            return existing
        }
        if let proc, proc.isRunning {
            proc.terminate()
        }
        inputQueue.sync {
            if let proc = inputProcess, proc.isRunning {
                proc.terminate()
            }
            inputProcess = nil
            inputStdin = nil
        }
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
            guard let self, let handle = stateLock.withLock({ self.streamStdin }) else { return }
            Self.writeJSONLine(handle: handle, payload: payload)
        }
    }

    private func runScreenshotFallbackLoop(quality: Double, scale: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var failures = 0
            let shotArgs = (self?.args(subcommands: ["screenshot"]) ?? []) + [
                "--quality", String(format: "%.2f", quality), "--scale", "\(scale)",
            ]
            while let self, !isStopped {
                let res = runCommandSyncBinary(args: shotArgs, timeout: 10)
                if isStopped {
                    break
                }
                if res.exitCode == 0, res.stdout.count > 2, res.stdout[0] == 0xFF, res.stdout[1] == 0xD8 {
                    failures = 0; onFrame?(res.stdout)
                } else {
                    failures += 1
                    if failures >= 5 {
                        let msg = String(data: res.stderr, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "screenshot failed"
                        onStreamEnded?(res.exitCode, msg)
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.25)
                }
            }
        }
    }
}

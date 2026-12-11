import Darwin
import Foundation

public extension BaguetteBridge {
    func startInput() {
        inputQueue.async { [weak self] in self?.spawnInputProcessLocked() }
    }

    func sendInput(payload: [String: Any]) {
        inputQueue.async { [weak self] in
            guard let self, !isStopped else { return }
            if inputProcess?.isRunning != true {
                spawnInputProcessLocked()
            }
            if let handle = inputStdin {
                Self.writeJSONLine(handle: handle, payload: payload)
            }
        }
    }

    func sendTouch(phase: String, point: DevicePoint, includeEdge: Bool = false) {
        var obj: [String: Any] = [
            "type": phase,
            "x": point.x,
            "y": point.y,
            "width": point.width,
            "height": point.height,
        ]
        if includeEdge, let edge = point.edge {
            obj["edge"] = edge
        }
        sendInput(payload: obj)
    }

    func sendScroll(deltaX: Double, deltaY: Double) {
        sendInput(payload: ["type": "scroll", "deltaX": deltaX, "deltaY": deltaY])
    }

    func sendButton(button: String, duration: Double = 0.0) {
        var obj: [String: Any] = ["type": "button", "button": button]
        if duration > 0 {
            obj["duration"] = duration
        }
        sendInput(payload: obj)
    }

    func sendKeyCommand(command: BaguetteKeyCommand) {
        switch command {
        case .key(let code, let modifiers):
            var obj: [String: Any] = ["type": "key", "code": code]
            if !modifiers.isEmpty {
                obj["modifiers"] = modifiers
            }
            sendInput(payload: obj)
        case .type(let text): sendInput(payload: ["type": "type", "text": text])
        case .paste(let text): sendInput(payload: ["type": "paste", "text": text])
        }
    }

    func setOrientationAsync(orientation: DeviceOrientation, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let res = runCommandSync(args: args(subcommands: ["orientation"]) + [orientation.rawValue], timeout: 15)
            completion(res.exitCode == 0)
        }
    }

    func listSimulatorsSync() -> [SimulatorInfo] {
        let res = runCommandSyncBinary(args: args(subcommands: ["list", "--json"], includeUDID: false), timeout: 15)
        return res.exitCode == 0 ? SessionStore.parseSimulatorListJSON(data: res.stdout) : []
    }

    func bootSync() -> (ok: Bool, error: String?) {
        let res = runCommandSync(args: args(subcommands: ["boot"]), timeout: 120)
        if res.exitCode == 0 {
            return (true, nil)
        }
        return (false, (res.stderr.isEmpty ? res.stdout : res.stderr).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func queryScreenDimensions() -> SimulatorDimensions? {
        decodeDimensions(args: args(subcommands: ["describe-ui"]))
            ?? decodeDimensions(args: args(subcommands: ["chrome", "layout"]))
    }

    static func runExecutableSync(
        executable: String,
        args: [String],
        timeout: TimeInterval = 20
    ) -> (exitCode: Int32, stdout: Data) {
        let res = runBinary(executable: executable, args: args, timeout: timeout)
        return (res.exitCode, res.stdout)
    }
}

extension BaguetteBridge {
    func spawnInputProcessLocked() {
        guard !isStopped, inputProcess?.isRunning != true else { return }
        let piped = makePipedProcess(args: args(subcommands: ["input"]))
        var ackBuffer = Data()
        Self.readPipe(pipe: piped.stdout) { [weak self] chunk in
            ackBuffer.append(chunk)
            while let newline = ackBuffer.firstIndex(of: 0x0A) {
                let line = Data(ackBuffer[ackBuffer.startIndex..<newline])
                ackBuffer.removeSubrange(ackBuffer.startIndex...newline)
                if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   obj["ok"] as? Bool == false {
                    self?
                        .onStatus?(
                            "Input error: \((obj["error"] as? String) ?? "input rejected (check baguette version)")"
                        )
                }
            }
        }
        Self.readPipe(pipe: piped.stderr) { [weak self] chunk in
            guard let text = String(data: chunk, encoding: .utf8) else { return }
            if text.contains("SimDeviceLegacyHIDClient class not found") {
                self?.onStatus?("HID unavailable on this baguette version — run: brew upgrade baguette")
            } else if text.contains("Device Hub has attached") {
                self?.onStatus?("Xcode Device Hub shadows input — run: baguette heal --udid \(self?.udid ?? "")")
            }
        }
        piped.proc.terminationHandler = { [weak self] _ in
            piped.stdout.fileHandleForReading.readabilityHandler = nil
            piped.stderr.fileHandleForReading.readabilityHandler = nil
            self?.inputQueue.async { self?.inputProcess = nil; self?.inputStdin = nil }
        }
        do {
            try piped.proc.run()
            inputProcess = piped.proc
            inputStdin = piped.stdin.fileHandleForWriting
        } catch {
            onStatus?("input spawn failed: \(error.localizedDescription)")
        }
    }

    func runCommandSyncBinary(args: [String], timeout: TimeInterval = 20) -> BinaryProcessOutput {
        Self.runBinary(executable: baguettePath, args: args, timeout: timeout)
    }

    func runCommandSync(args: [String], timeout: TimeInterval = 20) -> ProcessOutput {
        let res = runCommandSyncBinary(args: args, timeout: timeout)
        return ProcessOutput(
            exitCode: res.exitCode,
            stdout: String(data: res.stdout, encoding: .utf8) ?? "",
            stderr: String(data: res.stderr, encoding: .utf8) ?? ""
        )
    }

    private static func runBinary(executable: String, args: [String], timeout: TimeInterval) -> BinaryProcessOutput {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        let exited = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exited.signal() }
        do { try proc.run() } catch {
            return BinaryProcessOutput(exitCode: -1, stdout: Data(), stderr: Data(error.localizedDescription.utf8))
        }

        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        for (pipe, isErr) in [(outPipe, false), (errPipe, true)] {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                if isErr {
                    errData = data
                } else {
                    outData = data
                }
                group.leave()
            }
        }
        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            proc.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(proc.processIdentifier, SIGKILL); exited.wait()
            }
        }
        group.wait()
        if timedOut {
            let note = "baguette \(args.first ?? "") timed out after \(Int(timeout.rounded()))s"
            return BinaryProcessOutput(exitCode: -1, stdout: outData, stderr: Data(note.utf8))
        }
        return BinaryProcessOutput(exitCode: proc.terminationStatus, stdout: outData, stderr: errData)
    }

    private func decodeDimensions(args: [String]) -> SimulatorDimensions? {
        struct Box: Decodable { let width, height: Double? }
        struct Response: Decodable { let screen, frame: Box? }
        let res = runCommandSyncBinary(args: args, timeout: 10)
        guard res.exitCode == 0, let parsed = try? JSONDecoder().decode(Response.self, from: res.stdout) else {
            return nil
        }
        for box in [parsed.screen, parsed.frame] {
            if let width = box?.width, let height = box?.height, width > 0, height > 0 {
                return SimulatorDimensions(width: width, height: height)
            }
        }
        return nil
    }
}

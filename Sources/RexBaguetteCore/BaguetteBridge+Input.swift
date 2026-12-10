import Darwin
import Foundation

public extension BaguetteBridge {
    /// Starts the persistent `baguette input` process for low-latency gesture injection.
    func startInput() {
        inputQueue.async { [weak self] in
            self?.spawnInputProcessLocked()
        }
    }

    /// Sends a newline-delimited JSON gesture object to the persistent `baguette input` process.
    func sendInput(payload: [String: Any]) {
        inputQueue.async { [weak self] in
            guard let self, !isStopped else { return }
            if inputProcess == nil || inputProcess?.isRunning == false {
                spawnInputProcessLocked()
            }
            guard let handle = inputStdin,
                  var data = try? JSONSerialization.data(withJSONObject: payload) else {
                return
            }
            data.append(0x0A)
            try? handle.write(contentsOf: data)
        }
    }

    func sendTouchDown(point: DevicePoint) {
        var obj: [String: Any] = [
            "type": "touch1-down",
            "x": point.x,
            "y": point.y,
            "width": point.width,
            "height": point.height,
        ]
        if let edge = point.edge {
            obj["edge"] = edge
        }
        sendInput(payload: obj)
    }

    func sendTouchMove(point: DevicePoint) {
        sendInput(payload: [
            "type": "touch1-move",
            "x": point.x,
            "y": point.y,
            "width": point.width,
            "height": point.height,
        ])
    }

    func sendTouchUp(point: DevicePoint) {
        sendInput(payload: [
            "type": "touch1-up",
            "x": point.x,
            "y": point.y,
            "width": point.width,
            "height": point.height,
        ])
    }

    func sendScroll(deltaX: Double, deltaY: Double) {
        sendInput(payload: [
            "type": "scroll",
            "deltaX": deltaX,
            "deltaY": deltaY,
        ])
    }

    func sendButton(button: String, duration: Double = 0.0) {
        var obj: [String: Any] = [
            "type": "button",
            "button": button,
        ]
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
        case .type(let text):
            sendInput(payload: ["type": "type", "text": text])
        case .paste(let text):
            sendInput(payload: ["type": "paste", "text": text])
        }
    }

    func setOrientationAsync(orientation: DeviceOrientation, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var args = baseArgs(subcommand: "orientation")
            args.append(orientation.rawValue)
            let res = runCommandSync(args: args, timeout: 15)
            completion(res.exitCode == 0)
        }
    }
}

extension BaguetteBridge {
    func spawnInputProcessLocked() {
        guard !isStopped else { return }
        if let existing = inputProcess, existing.isRunning {
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: baguettePath)
        proc.arguments = baseArgs(subcommand: "input")

        let stdinPipe = Self.makeStdinPipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        attachInputPipeHandlers(stdoutPipe: stdoutPipe, stderrPipe: stderrPipe)

        proc.terminationHandler = { [weak self] _ in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            self?.inputQueue.async {
                self?.inputProcess = nil
                self?.inputStdin = nil
            }
        }

        do {
            try proc.run()
            inputProcess = proc
            inputStdin = stdinPipe.fileHandleForWriting
        } catch {
            onStatus?("input spawn failed: \(error.localizedDescription)")
        }
    }

    /// Runs a one-shot `baguette` subcommand and collects its output. A command that is still
    /// running after `timeout` seconds is terminated and reported as a failure (exit code -1).
    func runCommandSyncBinary(args: [String], timeout: TimeInterval = 20) -> BinaryProcessOutput {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: baguettePath)
        proc.arguments = args

        let outPipe = Pipe()
        let errPipe = Pipe()
        // Helpers must never read from the raw-mode terminal this process owns.
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let exited = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exited.signal() }

        do {
            try proc.run()
        } catch {
            return BinaryProcessOutput(exitCode: -1, stdout: Data(), stderr: Data(error.localizedDescription.utf8))
        }

        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            proc.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(proc.processIdentifier, SIGKILL)
                exited.wait()
            }
        }
        group.wait()

        if timedOut {
            let note = "baguette \(args.first ?? "") timed out after \(Int(timeout.rounded()))s"
            return BinaryProcessOutput(exitCode: -1, stdout: outData, stderr: Data(note.utf8))
        }
        return BinaryProcessOutput(exitCode: proc.terminationStatus, stdout: outData, stderr: errData)
    }

    func runCommandSync(args: [String], timeout: TimeInterval = 20) -> ProcessOutput {
        let res = runCommandSyncBinary(args: args, timeout: timeout)
        return ProcessOutput(
            exitCode: res.exitCode,
            stdout: String(data: res.stdout, encoding: .utf8) ?? "",
            stderr: String(data: res.stderr, encoding: .utf8) ?? ""
        )
    }

    private func attachInputPipeHandlers(stdoutPipe: Pipe, stderrPipe: Pipe) {
        var ackBuffer = Data()
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            ackBuffer.append(chunk)
            while let newline = ackBuffer.firstIndex(of: 0x0A) {
                let lineData = Data(ackBuffer[ackBuffer.startIndex..<newline])
                ackBuffer.removeSubrange(ackBuffer.startIndex...newline)
                if let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                   let ok = obj["ok"] as? Bool, !ok {
                    let msg = (obj["error"] as? String) ?? "input rejected (check baguette version)"
                    self?.onStatus?("Input error: \(msg)")
                }
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: chunk, encoding: .utf8) {
                if text.contains("SimDeviceLegacyHIDClient class not found") {
                    self?.onStatus?("HID unavailable on this baguette version — run: brew upgrade baguette")
                } else if text.contains("Device Hub has attached") {
                    self?.onStatus?("Xcode Device Hub shadows input — run: baguette heal --udid \(self?.udid ?? "")")
                }
            }
        }
    }
}

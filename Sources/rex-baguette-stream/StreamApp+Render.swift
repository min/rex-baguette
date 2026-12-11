import Foundation
import RexBaguetteCore

extension StreamApp {
    func launchBootstrap(activeBridge: BaguetteBridge, generation: Int, deviceName: String, boot: Bool) {
        let fps = currentFPS
        let scale = currentStreamScale
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            if boot {
                onRender(generation: generation) { app in
                    app.setStatus(message: "Booting \(deviceName)…", clearAfter: nil)
                    if !app.devicePicker.isOpen {
                        app.renderSplash(message: "Booting \(deviceName)…")
                    }
                }
                let res = activeBridge.bootSync()
                if !res.ok, let err = res.error, !err.lowercased().contains("booted") {
                    onRender(generation: generation) { $0.setStatus(message: "Boot warning: \(err)", clearAfter: 4.0) }
                }
            }
            guard !activeBridge.isStopped else { return }
            if let dims = activeBridge.queryScreenDimensions() {
                onRender(generation: generation) { app in app.deviceDims = dims; app.hasQueriedDeviceDims = true }
            }
            attachBridgeCallbacks(activeBridge: activeBridge, generation: generation)
            activeBridge.startInput()
            do {
                try activeBridge.startStream(fps: fps, quality: config.quality, scale: scale)
                onRender(generation: generation) { app in
                    if fps != app.currentFPS { activeBridge.setFPS(fps: app.currentFPS) }
                    if scale != app.currentStreamScale { activeBridge.setScale(scale: app.currentStreamScale) }
                    app.setStatus(message: "Streaming \(deviceName)", clearAfter: 2.0)
                }
            } catch {
                onRender(generation: generation) { app in
                    app.setStatus(
                        message: "Failed to start baguette stream: \(error.localizedDescription)",
                        clearAfter: nil
                    )
                    if !app.devicePicker.isOpen {
                        app.renderSplash(message: "Error: \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    func handleResize() {
        queriedPixelSize = nil
        refreshTerminalGeometry()
        if devicePicker.isOpen {
            renderPickerOverlay(); return
        }
        var seq = Data("\u{1B}_Ga=d,d=A,q=2\u{1B}\\\u{1B}[2J\u{1B}[H\u{1B}[14t".utf8)
        if let jpeg = lastRenderedJPEG {
            writeStdout(data: seq)
            renderJPEG(jpeg: jpeg, forceClear: false)
        } else {
            seq.append(statusBar.render(state: currentStatusBarState()))
            writeStdout(data: seq)
        }
    }

    func currentStatusBarState(overrideMessage: String? = nil, showHelpOverride: Bool? = nil) -> StatusBarState {
        StatusBarState(
            cols: terminalGeom.cols, row: terminalGeom.rows, deviceName: currentDeviceName,
            mode: inputMode, fps: measuredFPS, targetFPS: pacing.fps(target: currentFPS),
            displayScale: currentDisplayScale,
            statusMessage: overrideMessage ?? statusMessage, showHelp: showHelpOverride ?? showHelp
        )
    }

    func renderSplash(message: String) {
        let midRow = max(1, (terminalGeom.rows - 1) / 2)
        let text = "🥖 \(TerminalText.singleLine(text: message))"
        let col = max(1, (terminalGeom.cols - text.count) / 2 + 1)
        var out = Data("\u{1B}[2J\u{1B}[\(midRow);\(col)H\u{1B}[1;38;5;252m\(text)\u{1B}[0m".utf8)
        out.append(statusBar.render(state: currentStatusBarState()))
        writeStdout(data: out)
    }

    func redrawStatusBar() {
        guard !devicePicker.isOpen else { return }
        writeStdout(data: statusBar.render(state: currentStatusBarState()))
    }

    func setStatus(message: String, clearAfter: Double?) {
        statusClearWorkItem?.cancel()
        statusMessage = message
        redrawStatusBar()
        if let clearAfter {
            let item = DispatchWorkItem { [weak self] in self?.statusMessage = nil; self?.redrawStatusBar() }
            statusClearWorkItem = item
            renderQueue.asyncAfter(deadline: .now() + clearAfter, execute: item)
        }
    }

    func onRender(generation: Int, work: @escaping (StreamApp) -> Void) {
        renderQueue.async { [weak self] in
            guard let self, bridgeGeneration == generation else { return }
            work(self)
        }
    }

    private func attachBridgeCallbacks(activeBridge: BaguetteBridge, generation: Int) {
        activeBridge.onFrame = { [weak self] data in self?.enqueueFrame(jpeg: data, generation: generation) }
        activeBridge.onStatus = { [weak self] msg in
            self?.onRender(generation: generation) { $0.setStatus(message: msg, clearAfter: 3.0) }
        }
        activeBridge.onStreamEnded = { [weak self] code, errText in
            self?.onRender(generation: generation) { app in
                let detail = errText.split(whereSeparator: \.isNewline).last.map(String.init) ?? "exit \(code)"
                app.setStatus(message: "Stream ended: \(detail) (press d to switch or q to close)", clearAfter: nil)
                if !app.devicePicker.isOpen {
                    app.renderSplash(message: "Stream ended: \(detail)")
                }
            }
        }
    }

    func recordFrameTimestamp() -> CFAbsoluteTime {
        let now = CFAbsoluteTimeGetCurrent()
        frameTimestamps.append(now)
        frameTimestamps.removeAll { now - $0 > 1.0 }
        measuredFPS = Double(frameTimestamps.count)
        idleFPSWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            frameTimestamps.removeAll()
            measuredFPS = 0
            redrawStatusBar()
        }
        idleFPSWorkItem = item
        renderQueue.asyncAfter(deadline: .now() + 1.2, execute: item)
        return now
    }
}

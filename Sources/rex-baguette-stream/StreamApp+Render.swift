import Foundation
import RexBaguetteCore

extension StreamApp {
    func launchBootstrap(activeBridge: BaguetteBridge, generation: Int, deviceName: String, boot: Bool) {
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
                try activeBridge.startStream(fps: currentFPS, quality: config.quality, scale: currentStreamScale)
                onRender(generation: generation) { app in
                    app.setStatus(message: "Streaming \(deviceName)", clearAfter: 2.0)
                    if !app.devicePicker.isOpen {
                        app.redrawStatusBar()
                    }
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
            mode: inputMode, fps: measuredFPS, targetFPS: currentFPS, displayScale: currentDisplayScale,
            statusMessage: overrideMessage ?? statusMessage, showHelp: showHelpOverride ?? showHelp
        )
    }

    func renderJPEG(jpeg: Data, forceClear: Bool) {
        guard let decoded = encoder.decodeJPEG(data: jpeg) else { return }
        lastRenderedJPEG = jpeg
        if !hasQueriedDeviceDims, !hasFallbackDeviceDims {
            hasFallbackDeviceDims = true
            deviceDims = SimulatorDimensions.estimated(
                frameWidth: decoded.width, frameHeight: decoded.height, streamScale: currentStreamScale
            )
        }
        let maxDim = (currentDisplayScale <= 0 || currentDisplayScale > 1.5) ? max(config.maxDim, 2000) : config.maxDim
        let newLayout = ViewportLayout.compute(input: ViewportComputeInput(
            terminal: terminalGeom, frameWidth: decoded.width, frameHeight: decoded.height,
            deviceWidth: deviceDims.width, deviceHeight: deviceDims.height,
            statusBarRows: 1, maxRenderDimension: maxDim, maxDisplayScale: currentDisplayScale
        ))
        let layoutChanged = currentLayout != newLayout
        currentLayout = newLayout
        guard let kitty = encoder.encodeFrame(
            image: decoded.image, layout: newLayout, codec: config.codec, quantize: config.quantize
        ) else { return }

        let now = recordFrameTimestamp()
        var out = Data()
        if forceClear || layoutChanged {
            out.append(contentsOf: "\u{1B}_Ga=d,d=A,q=2\u{1B}\\\u{1B}[2J".utf8)
        }
        out.append(kitty)
        if forceClear || layoutChanged || (now - lastStatusBarUpdate) >= 0.25 {
            lastStatusBarUpdate = now
            out.append(statusBar.render(state: currentStatusBarState()))
        }
        writeStdout(data: out)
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

    private func enqueueFrame(jpeg: Data, generation: Int) {
        let shouldSchedule: Bool = frameLock.withLock {
            pendingJPEG = jpeg
            pendingGeneration = generation
            guard !isRenderingFrame else { return false }
            isRenderingFrame = true
            return true
        }
        if shouldSchedule {
            renderQueue.async { [weak self] in self?.renderPendingFrame() }
        }
    }

    /// Renders one frame then yields `renderQueue` so input events are never starved over slow links.
    private func renderPendingFrame() {
        let item: (Data, Int)? = frameLock.withLock {
            guard let jpeg = pendingJPEG else { isRenderingFrame = false; return nil }
            pendingJPEG = nil
            return (jpeg, pendingGeneration)
        }
        guard let (jpeg, generation) = item else { return }
        if bridgeGeneration == generation {
            lastRenderedJPEG = jpeg
            if !devicePicker.isOpen {
                renderJPEG(jpeg: jpeg, forceClear: false)
            }
        }
        renderQueue.async { [weak self] in self?.renderPendingFrame() }
    }

    private func recordFrameTimestamp() -> CFAbsoluteTime {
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

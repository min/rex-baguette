import Foundation
import RexBaguetteCore

extension StreamApp {
    func bootstrapSimulator(
        activeBridge: BaguetteBridge,
        generation: Int,
        deviceName: String,
        bootIfNeeded: Bool
    ) {
        if bootIfNeeded {
            bootSimulatorBeforeStream(activeBridge: activeBridge, generation: generation, deviceName: deviceName)
        }
        // The user may have switched to another simulator while this one was booting.
        guard !activeBridge.isStopped else { return }
        if let dims = activeBridge.queryScreenDimensions() {
            renderQueue.async {
                guard self.bridgeGeneration == generation else { return }
                self.deviceDims = dims
                self.hasQueriedDeviceDims = true
            }
        }
        attachBridgeCallbacks(activeBridge: activeBridge, generation: generation)
        activeBridge.startInput()
        startBridgeStream(activeBridge: activeBridge, generation: generation, deviceName: deviceName)
    }

    func handleResize() {
        queriedPixelSize = nil
        refreshTerminalGeometry()
        if devicePicker.isOpen {
            renderPickerOverlay()
            return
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
            cols: terminalGeom.cols,
            row: terminalGeom.rows,
            deviceName: currentDeviceName,
            mode: inputMode,
            fps: measuredFPS,
            targetFPS: currentFPS,
            displayScale: currentDisplayScale,
            statusMessage: overrideMessage ?? statusMessage,
            showHelp: showHelpOverride ?? showHelp
        )
    }

    func renderJPEG(jpeg: Data, forceClear: Bool) {
        guard let decoded = encoder.decodeJPEG(data: jpeg) else { return }
        lastRenderedJPEG = jpeg
        updateFallbackDimensionsIfNeeded(decoded: decoded)

        let effectiveMaxDim = (currentDisplayScale <= 0 || currentDisplayScale > 1.5)
            ? max(config.maxDim, 2000)
            : config.maxDim

        let newLayout = ViewportLayout.compute(input: ViewportComputeInput(
            terminal: terminalGeom,
            frameWidth: decoded.width,
            frameHeight: decoded.height,
            deviceWidth: deviceDims.width,
            deviceHeight: deviceDims.height,
            statusBarRows: 1,
            maxRenderDimension: effectiveMaxDim,
            maxDisplayScale: currentDisplayScale
        ))

        let layoutChanged = currentLayout != newLayout
        currentLayout = newLayout

        guard let kittyData = encoder.encodeFrame(
            image: decoded.image,
            layout: newLayout,
            codec: config.codec,
            quantize: config.quantize
        ) else {
            return
        }

        let now = recordFrameTimestamp()
        var out = Data()
        if forceClear || layoutChanged {
            out.append(contentsOf: "\u{1B}_Ga=d,d=A,q=2\u{1B}\\\u{1B}[2J".utf8)
        }
        out.append(kittyData)
        if forceClear || layoutChanged || (now - lastStatusBarUpdate) >= 0.25 {
            lastStatusBarUpdate = now
            out.append(statusBar.render(state: currentStatusBarState()))
        }
        writeStdout(data: out)
    }

    func renderSplash(message: String) {
        let midRow = max(1, (terminalGeom.rows - 1) / 2)
        let text = "🥖 \(message)"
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
            let item = DispatchWorkItem { [weak self] in
                self?.statusMessage = nil
                self?.redrawStatusBar()
            }
            statusClearWorkItem = item
            renderQueue.asyncAfter(deadline: .now() + clearAfter, execute: item)
        }
    }

    private func bootSimulatorBeforeStream(
        activeBridge: BaguetteBridge,
        generation: Int,
        deviceName: String
    ) {
        renderQueue.async {
            guard self.bridgeGeneration == generation else { return }
            self.setStatus(message: "Booting \(deviceName)…", clearAfter: nil)
            if !self.devicePicker.isOpen {
                self.renderSplash(message: "Booting \(deviceName)…")
            }
        }
        let boot = activeBridge.bootSync()
        if !boot.ok {
            let err = boot.error ?? "boot failed"
            if !err.lowercased().contains("booted") {
                renderQueue.async {
                    guard self.bridgeGeneration == generation else { return }
                    self.setStatus(message: "Boot warning: \(err)", clearAfter: 4.0)
                }
            }
        }
    }

    private func attachBridgeCallbacks(activeBridge: BaguetteBridge, generation: Int) {
        activeBridge.onFrame = { [weak self] jpegData in
            self?.enqueueFrame(jpeg: jpegData, generation: generation)
        }
        activeBridge.onStatus = { [weak self] msg in
            self?.renderQueue.async { [weak self] in
                guard let self, bridgeGeneration == generation else { return }
                setStatus(message: msg, clearAfter: 3.0)
            }
        }
        activeBridge.onStreamEnded = { [weak self] code, errText in
            self?.renderQueue.async { [weak self] in
                guard let self, bridgeGeneration == generation else { return }
                let detail = errText.isEmpty
                    ? "exit \(code)"
                    : errText.split(whereSeparator: \.isNewline).last.map(String.init) ?? "exit \(code)"
                setStatus(message: "Stream ended: \(detail) (press d to switch or q to close)", clearAfter: nil)
                if !devicePicker.isOpen {
                    renderSplash(message: "Stream ended: \(detail)")
                }
            }
        }
    }

    private func startBridgeStream(activeBridge: BaguetteBridge, generation: Int, deviceName: String) {
        do {
            try activeBridge.startStream(fps: currentFPS, quality: config.quality, scale: currentStreamScale)
            renderQueue.async {
                guard self.bridgeGeneration == generation else { return }
                self.setStatus(message: "Streaming \(deviceName)", clearAfter: 2.0)
                if !self.devicePicker.isOpen {
                    self.redrawStatusBar()
                }
            }
        } catch {
            renderQueue.async {
                guard self.bridgeGeneration == generation else { return }
                self.setStatus(
                    message: "Failed to start baguette stream: \(error.localizedDescription)",
                    clearAfter: nil
                )
                if !self.devicePicker.isOpen {
                    self.renderSplash(message: "Error: \(error.localizedDescription)")
                }
            }
        }
    }

    private func enqueueFrame(jpeg: Data, generation: Int) {
        frameLock.lock()
        pendingJPEG = jpeg
        pendingGeneration = generation
        let shouldSchedule = !isRenderingFrame
        if shouldSchedule {
            isRenderingFrame = true
        }
        frameLock.unlock()

        if shouldSchedule {
            renderQueue.async { [weak self] in
                self?.renderPendingFrame()
            }
        }
    }

    /// Renders the newest pending frame, then yields the queue before taking the next one.
    /// Looping here instead would starve keyboard and mouse handling (which share this queue)
    /// whenever frames arrive faster than they can be drawn, e.g. over a slow remote link.
    private func renderPendingFrame() {
        frameLock.lock()
        let nextJPEG = pendingJPEG
        let generation = pendingGeneration
        pendingJPEG = nil
        if nextJPEG == nil {
            isRenderingFrame = false
        }
        frameLock.unlock()

        guard let jpeg = nextJPEG else { return }
        if bridgeGeneration == generation {
            lastRenderedJPEG = jpeg
            if !devicePicker.isOpen {
                renderJPEG(jpeg: jpeg, forceClear: false)
            }
        }
        renderQueue.async { [weak self] in
            self?.renderPendingFrame()
        }
    }

    private func updateFallbackDimensionsIfNeeded(decoded: DecodedFrameInfo) {
        // Estimate once, from the first frame, while its scale is known: later frames can still
        // be at the previous scale right after a zoom, and screenshot-fallback frames never rescale.
        guard !hasQueriedDeviceDims, !hasFallbackDeviceDims else { return }
        hasFallbackDeviceDims = true
        deviceDims = SimulatorDimensions.estimated(
            frameWidth: decoded.width,
            frameHeight: decoded.height,
            streamScale: currentStreamScale
        )
    }

    private func recordFrameTimestamp() -> CFAbsoluteTime {
        let now = CFAbsoluteTimeGetCurrent()
        frameTimestamps.append(now)
        frameTimestamps.removeAll { now - $0 > 1.0 }
        measuredFPS = Double(frameTimestamps.count)

        idleFPSWorkItem?.cancel()
        let idleItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            frameTimestamps.removeAll()
            measuredFPS = 0
            redrawStatusBar()
        }
        idleFPSWorkItem = idleItem
        renderQueue.asyncAfter(deadline: .now() + 1.2, execute: idleItem)
        return now
    }
}

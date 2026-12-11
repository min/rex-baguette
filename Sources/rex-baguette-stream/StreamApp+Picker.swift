import Foundation
import RexBaguetteCore

extension StreamApp {
    func adjustDisplayScale(delta: Double) {
        let base: Double = if currentDisplayScale > 0 {
            currentDisplayScale
        } else if let layout = currentLayout {
            (layout.imagePixelHeight / max(1.0, layout.deviceHeight) * 4.0).rounded() / 4.0
        } else {
            1.5
        }
        applyDisplayScale(newScale: min(3.0, max(0.5, ((base + delta) * 4.0).rounded() / 4.0)))
    }

    func toggleFitScale() {
        let defaultScale = config.maxDisplayScale > 0 ? config.maxDisplayScale : 1.5
        applyDisplayScale(newScale: currentDisplayScale <= 0 ? defaultScale : 0)
    }

    func openDevicePicker() {
        redrawVersion += 1
        displayedJPEG = nil
        devicePicker.open(currentUDID: currentUDID)
        renderPickerOverlay()
        let activeBridge = bridge
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let devices = activeBridge.listSimulatorsSync()
            self?.renderQueue.async { [weak self] in
                guard let self, devicePicker.isOpen else { return }
                devicePicker.setDevices(devices: devices)
                renderPickerOverlay()
            }
        }
    }

    func renderPickerOverlay() {
        var out = devicePicker.render(cols: terminalGeom.cols, rows: terminalGeom.rows)
        out.append(statusBar.render(state: currentStatusBarState(
            overrideMessage: "Select a simulator (Enter / tap) · Esc to cancel", showHelpOverride: false
        )))
        writeStdout(data: out)
    }

    func handlePickerMouse(mouse: MouseEvent, cellRow: Int) {
        if mouse.phase == .scroll, mouse.button == .wheelUp || mouse.button == .wheelDown {
            devicePicker.moveSelection(delta: mouse.button == .wheelUp ? -1 : 1)
            renderPickerOverlay()
        } else if mouse.button == .left, mouse.phase == .down {
            if let picked = devicePicker.device(row: cellRow) {
                closeDevicePicker(redrawFrame: false)
                switchSimulator(simulator: picked)
            } else if cellRow >= terminalGeom.rows {
                closeDevicePicker(redrawFrame: true)
            }
        }
    }

    func handlePickerKey(key: TerminalKey) {
        switch key {
        case .escape, .ctrl("p"): closeDevicePicker(redrawFrame: true)
        case .arrowUp, .backtab, .ctrl("k"): devicePicker.moveSelection(delta: -1); renderPickerOverlay()
        case .arrowDown, .tab, .ctrl("n"): devicePicker.moveSelection(delta: 1); renderPickerOverlay()
        case .enter:
            if let picked = devicePicker.selectedDevice() {
                closeDevicePicker(redrawFrame: false)
                switchSimulator(simulator: picked)
            }
        case .backspace: devicePicker.backspaceFilter(); renderPickerOverlay()
        case .character(let char): devicePicker.appendFilter(text: char); renderPickerOverlay()
        default: break
        }
    }

    private func applyDisplayScale(newScale: Double) {
        currentDisplayScale = newScale
        let desiredStream = (newScale <= 0 || newScale > 1.5) ? 1 : max(1, config.scale)
        if desiredStream != currentStreamScale {
            currentStreamScale = desiredStream
            bridge.setScale(scale: desiredStream)
            bridge.requestSnapshot()
        }
        let label = newScale <= 0 ? "Size: Fit pane" : "Size: \(StatusBarRenderer.scaleText(scale: newScale))"
        setStatus(message: label, clearAfter: 1.5)
        if let jpeg = lastRenderedJPEG {
            renderJPEG(jpeg: jpeg, forceClear: true)
        }
    }

    private func closeDevicePicker(redrawFrame: Bool) {
        devicePicker.close()
        guard redrawFrame else { return }
        if let jpeg = lastRenderedJPEG {
            renderJPEG(jpeg: jpeg, forceClear: true)
        } else {
            renderSplash(message: "Streaming \(currentDeviceName)…")
        }
    }

    private func switchSimulator(simulator: SimulatorInfo) {
        if simulator.udid == currentUDID {
            if let jpeg = lastRenderedJPEG {
                renderJPEG(jpeg: jpeg, forceClear: true)
            }
            return
        }
        bridgeGeneration += 1
        pacing = FramePacing()
        needsClear = true
        bridge.stop()
        currentUDID = simulator.udid
        currentDeviceName = simulator.name
        hasQueriedDeviceDims = false
        hasFallbackDeviceDims = false
        currentOrientation = .portrait
        lastRenderedJPEG = nil
        currentLayout = nil
        frameTimestamps.removeAll()
        measuredFPS = 0
        isTouchActive = false
        lastTouchPoint = nil

        if !config.sessionID.isEmpty {
            sessionStore.save(sessionID: config.sessionID, udid: simulator.udid, name: simulator.name)
        }
        let seq = "\u{1B}_Ga=d,d=A,q=2\u{1B}\\" + TerminalText.streamingTitle(name: simulator.name)
        writeStdout(data: Data(seq.utf8))

        let newBridge = BaguetteBridge(
            baguettePath: config.baguettePath, udid: simulator.udid, deviceSet: config.deviceSet
        )
        bridge = newBridge
        let needsBoot = !simulator.isBooted
        renderSplash(message: needsBoot ? "Booting \(simulator.name)…" : "Switching to \(simulator.name)…")
        launchBootstrap(
            activeBridge: newBridge, generation: bridgeGeneration, deviceName: simulator.name, boot: needsBoot
        )
    }
}

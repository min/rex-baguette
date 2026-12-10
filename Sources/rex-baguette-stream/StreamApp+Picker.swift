import Foundation
import RexBaguetteCore

extension StreamApp {
    func adjustDisplayScale(delta: Double) {
        var base = currentDisplayScale
        if base <= 0 {
            if let layout = currentLayout {
                base = (layout.imagePixelHeight / max(1.0, layout.deviceHeight) * 4.0).rounded() / 4.0
            } else {
                base = 1.5
            }
        }
        let next = min(3.0, max(0.5, ((base + delta) * 4.0).rounded() / 4.0))
        applyDisplayScale(newScale: next)
    }

    func toggleFitScale() {
        if currentDisplayScale <= 0 {
            applyDisplayScale(newScale: config.maxDisplayScale > 0 ? config.maxDisplayScale : 1.5)
        } else {
            applyDisplayScale(newScale: 0)
        }
    }

    func openDevicePicker() {
        devicePicker.open(currentUDID: currentUDID)
        renderPickerOverlay()
        let currentBridge = bridge
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let devices = currentBridge.listSimulatorsSync()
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
            overrideMessage: "Select a simulator (Enter / tap) · Esc to cancel",
            showHelpOverride: false
        )))
        writeStdout(data: out)
    }

    func handlePickerMouse(mouse: MouseEvent, cellRow: Int) {
        if mouse.phase == .scroll {
            if mouse.button == .wheelUp {
                devicePicker.moveSelection(delta: -1)
                renderPickerOverlay()
            } else if mouse.button == .wheelDown {
                devicePicker.moveSelection(delta: 1)
                renderPickerOverlay()
            }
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
        case .escape, .ctrl("p"):
            closeDevicePicker(redrawFrame: true)
        case .arrowUp, .backtab, .ctrl("k"):
            devicePicker.moveSelection(delta: -1)
            renderPickerOverlay()
        // Ctrl+J cannot be bound here: terminals send it as a line feed, which reads as Enter.
        case .arrowDown, .tab, .ctrl("n"):
            devicePicker.moveSelection(delta: 1)
            renderPickerOverlay()
        case .enter:
            if let picked = devicePicker.selectedDevice() {
                closeDevicePicker(redrawFrame: false)
                switchSimulator(simulator: picked)
            }
        case .backspace:
            devicePicker.backspaceFilter()
            renderPickerOverlay()
        case .character(let char):
            devicePicker.appendFilter(text: char)
            renderPickerOverlay()
        default:
            break
        }
    }

    private func applyDisplayScale(newScale: Double) {
        currentDisplayScale = newScale
        let desiredStreamScale = (newScale <= 0 || newScale > 1.5) ? 1 : max(1, config.scale)
        if desiredStreamScale != currentStreamScale {
            currentStreamScale = desiredStreamScale
            bridge.setScale(scale: desiredStreamScale)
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
        let gen = bridgeGeneration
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

        var titleSeq = "\u{1B}_Ga=d,d=A,q=2\u{1B}\\"
        titleSeq += "\u{1B}]2;Sim: \(simulator.name)\u{07}"
        titleSeq += "\u{1B}]7501;state=working;app=baguette;msg=Streaming \(simulator.name)\u{07}"
        writeStdout(data: Data(titleSeq.utf8))

        let newBridge = BaguetteBridge(
            baguettePath: config.baguettePath,
            udid: simulator.udid,
            deviceSet: config.deviceSet
        )
        bridge = newBridge

        let needsBoot = !simulator.isBooted
        renderSplash(message: needsBoot ? "Booting \(simulator.name)…" : "Switching to \(simulator.name)…")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.bootstrapSimulator(
                activeBridge: newBridge,
                generation: gen,
                deviceName: simulator.name,
                bootIfNeeded: needsBoot
            )
        }
    }
}

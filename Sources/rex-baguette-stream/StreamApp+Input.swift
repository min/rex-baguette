import Darwin
import Foundation
import RexBaguetteCore

extension StreamApp {
    func readStdin() {
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let bytesRead = read(STDIN_FILENO, &buf, buf.count)
            if bytesRead > 0 {
                escapeTimer?.cancel()
                let events = inputParser.feed(data: Data(bytes: buf, count: bytesRead))
                for event in events {
                    handleEvent(event: event)
                }
                scheduleEscapeFlushIfNeeded()
                continue
            }
            if bytesRead < 0, errno == EINTR {
                continue
            }
            if bytesRead < 0, errno == EAGAIN {
                return
            }
            // EOF or a dead terminal: nothing more can arrive, and the read source would
            // otherwise fire forever.
            cleanupAndExit(code: 0)
        }
    }

    func performToolbarAction(action: ToolbarAction) {
        let buttonActions: [ToolbarAction: (button: String, label: String)] = [
            .home: ("home", "Home"),
            .appSwitcher: ("app-switcher", "App Switcher"),
            .lock: ("lock", "Lock"),
        ]
        if let mapped = buttonActions[action] {
            bridge.sendButton(button: mapped.button)
            setStatus(message: mapped.label, clearAfter: 1.5)
            return
        }
        switch action {
        case .pickDevice: openDevicePicker()
        case .rotate: rotateSimulator()
        case .toggleType: toggleTypeMode()
        case .paste: pasteClipboard()
        case .zoomOut: adjustDisplayScale(delta: -0.25)
        case .zoomIn: adjustDisplayScale(delta: 0.25)
        case .zoomReset: toggleFitScale()
        case .quit: cleanupAndExit(code: 0)
        case .home, .appSwitcher, .lock: break
        }
    }

    private func scheduleEscapeFlushIfNeeded() {
        guard inputParser.hasPendingEscape else { return }
        let timer = DispatchWorkItem { [weak self] in
            guard let self else { return }
            for event in inputParser.flushPendingEscape() {
                handleEvent(event: event)
            }
        }
        escapeTimer = timer
        renderQueue.asyncAfter(deadline: .now() + 0.025, execute: timer)
    }

    private func handleEvent(event: TerminalEvent) {
        switch event {
        case .decrqmResponse(let mode, let status):
            if mode == 1016, status == 1 || status == 2, config.mouseMode == "auto" {
                enablePixelMouse()
            }
        case .pixelSizeResponse(let height, let width):
            if width > 0, height > 0 {
                queriedPixelSize = (width, height)
                refreshTerminalGeometry()
                if let jpeg = lastRenderedJPEG, !devicePicker.isOpen {
                    renderJPEG(jpeg: jpeg, forceClear: false)
                }
            }
        case .mouse(let mouse):
            handleMouse(mouse: mouse)
        case .key(let key):
            handleKey(key: key)
        }
    }

    private func handleMouse(mouse: MouseEvent) {
        let cellPos = resolveCellPosition(mouse: mouse)

        if devicePicker.isOpen {
            handlePickerMouse(mouse: mouse, cellRow: cellPos.row)
            return
        }

        if cellPos.row >= terminalGeom.rows {
            handleStatusBarMouse(mouse: mouse, cellCol: cellPos.col)
            return
        }

        guard let layout = currentLayout else { return }
        if mouse.phase == .scroll {
            handleScroll(button: mouse.button)
            return
        }
        guard mouse.button == .left else { return }
        handleTouchMouse(mouse: mouse, layout: layout)
    }

    private func resolveCellPosition(mouse: MouseEvent) -> (col: Int, row: Int) {
        if usePixelMouse, let layout = currentLayout {
            return layout.cell(pixelX: mouse.x, pixelY: mouse.y)
        }
        if usePixelMouse {
            let col = max(1, Int(Double(mouse.x - 1) / terminalGeom.cellPixelWidth) + 1)
            let row = max(1, Int(Double(mouse.y - 1) / terminalGeom.cellPixelHeight) + 1)
            return (col, row)
        }
        return (mouse.x, mouse.y)
    }

    private func handleStatusBarMouse(mouse: MouseEvent, cellCol: Int) {
        if mouse.button == .left, mouse.phase == .down {
            if let action = statusBar.action(column: cellCol) {
                performToolbarAction(action: action)
            } else if showHelp {
                showHelp = false
                redrawStatusBar()
            }
        }
        if mouse.phase == .released, isTouchActive, let lastPt = lastTouchPoint {
            isTouchActive = false
            lastTouchPoint = nil
            bridge.sendTouchUp(point: lastPt)
        }
    }

    private func handleScroll(button: MouseButton) {
        switch button {
        case .wheelUp: bridge.sendScroll(deltaX: 0, deltaY: 60)
        case .wheelDown: bridge.sendScroll(deltaX: 0, deltaY: -60)
        case .wheelLeft: bridge.sendScroll(deltaX: 60, deltaY: 0)
        case .wheelRight: bridge.sendScroll(deltaX: -60, deltaY: 0)
        default: break
        }
    }

    private func handleTouchMouse(mouse: MouseEvent, layout: ViewportLayout) {
        let mapPoint: (Bool) -> DevicePoint? = { clamp in
            self.usePixelMouse
                ? layout.mapPixel(x: mouse.x, y: mouse.y, clampToImage: clamp)
                : layout.mapCell(col: mouse.x, row: mouse.y, clampToImage: clamp)
        }

        switch mouse.phase {
        case .down:
            if let point = mapPoint(false) {
                isTouchActive = true
                lastTouchPoint = point
                lastMoveTime = CFAbsoluteTimeGetCurrent()
                bridge.sendTouchDown(point: point)
            }
        case .drag:
            guard isTouchActive else { return }
            let now = CFAbsoluteTimeGetCurrent()
            guard now - lastMoveTime >= (1.0 / 60.0) else { return }
            if let point = mapPoint(true), point != lastTouchPoint {
                lastTouchPoint = point
                lastMoveTime = now
                bridge.sendTouchMove(point: point)
            }
        case .released:
            guard isTouchActive else { return }
            isTouchActive = false
            let point = mapPoint(true) ?? lastTouchPoint
            lastTouchPoint = nil
            if let point {
                bridge.sendTouchUp(point: point)
            }
        case .scroll:
            break
        }
    }

    private func handleKey(key: TerminalKey) {
        if key == .ctrl("c") {
            cleanupAndExit(code: 0)
        }
        if devicePicker.isOpen {
            handlePickerKey(key: key)
            return
        }
        if key == .ctrl("p") {
            openDevicePicker()
            return
        }
        if key == .ctrl("k") || key == .ctrl("]") {
            toggleTypeMode()
            return
        }
        if inputMode == .type {
            handleTypeModeKey(key: key)
            return
        }
        handleTouchModeKey(key: key)
    }

    private func handleTypeModeKey(key: TerminalKey) {
        if key == .escape {
            inputMode = .touch
            setStatus(message: "Touch mode", clearAfter: 1.5)
            return
        }
        if let cmd = BaguetteKeyMapper.command(key: key) {
            bridge.sendKeyCommand(command: cmd)
        }
    }

    private func handleTouchModeKey(key: TerminalKey) {
        if key == .escape {
            if showHelp {
                showHelp = false
                redrawStatusBar()
            }
            return
        }
        if key == .enter {
            performToolbarAction(action: .toggleType)
            return
        }
        guard case .character(let char) = key else { return }
        handleTouchShortcut(char: char.lowercased())
    }

    private func handleTouchShortcut(char: String) {
        let toolbarMap: [String: ToolbarAction] = [
            "q": .quit,
            "d": .pickDevice,
            "h": .home,
            "s": .appSwitcher,
            "l": .lock,
            "r": .rotate,
            "i": .toggleType,
            "t": .toggleType,
            "p": .paste,
            "[": .zoomOut,
            "<": .zoomOut,
            "]": .zoomIn,
            ">": .zoomIn,
            "0": .zoomReset,
        ]
        if let action = toolbarMap[char] {
            performToolbarAction(action: action)
            return
        }
        let buttonMap: [String: (button: String, label: String)] = [
            "k": ("software-keyboard", "Toggle software keyboard"),
            "+": ("volume-up", "Volume Up"),
            "=": ("volume-up", "Volume Up"),
            "-": ("volume-down", "Volume Down"),
            "_": ("volume-down", "Volume Down"),
            "a": ("action", "Action button"),
            "n": ("pull-down-to-notification-center", "Notification Center"),
        ]
        if let mapped = buttonMap[char] {
            bridge.sendButton(button: mapped.button)
            setStatus(message: mapped.label, clearAfter: 1.5)
        } else if char == "f" {
            cycleFPS()
        } else if char == "?" {
            showHelp.toggle()
            redrawStatusBar()
        }
    }

    private func rotateSimulator() {
        // Baguette cannot report the current orientation, so this tracks what was last requested
        // (starting from portrait) and rolls back when a request fails.
        let previous = currentOrientation
        let next = previous.nextClockwise()
        currentOrientation = next
        setStatus(message: "Rotating: \(next.rawValue)…", clearAfter: 2.0)
        bridge.setOrientationAsync(orientation: next) { [weak self] ok in
            self?.renderQueue.async {
                if !ok, self?.currentOrientation == next {
                    self?.currentOrientation = previous
                }
                self?.setStatus(
                    message: ok ? "Orientation: \(next.rawValue)" : "Rotate failed",
                    clearAfter: ok ? 2.0 : 2.5
                )
            }
        }
    }

    private func toggleTypeMode() {
        inputMode = (inputMode == .touch) ? .type : .touch
        showHelp = false
        let msg = inputMode == .type
            ? "Type mode — keys go to simulator (Esc or Ctrl+K to exit)"
            : "Touch mode"
        setStatus(message: msg, clearAfter: inputMode == .type ? 2.5 : 1.5)
    }

    private func cycleFPS() {
        let nextFPS = switch currentFPS {
        case ..<20: 30
        case 20..<45: 60
        default: 15
        }
        currentFPS = nextFPS
        bridge.setFPS(fps: nextFPS)
        setStatus(message: "Target FPS: \(nextFPS)", clearAfter: 2.0)
    }

    private func pasteClipboard() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/pbpaste")
            let pipe = Pipe()
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = pipe
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                let text = String(data: data, encoding: .utf8) ?? ""
                guard !text.isEmpty else {
                    renderQueue.async { self.setStatus(message: "Clipboard is empty", clearAfter: 1.5) }
                    return
                }
                bridge.sendKeyCommand(command: .paste(text: text))
                renderQueue.async { self.setStatus(message: "Pasted \(text.count) chars", clearAfter: 1.5) }
            } catch {
                renderQueue.async { self.setStatus(message: "Paste failed", clearAfter: 2.0) }
            }
        }
    }
}

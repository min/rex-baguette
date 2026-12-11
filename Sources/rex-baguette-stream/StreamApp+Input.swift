import Darwin
import Foundation
import RexBaguetteCore

extension StreamApp {
    private static let toolbarButtons: [ToolbarAction: (String, String)] = [
        .home: ("home", "Home"), .appSwitcher: ("app-switcher", "App Switcher"), .lock: ("lock", "Lock"),
    ]
    private static let touchToolbarKeys: [String: ToolbarAction] = [
        "q": .quit, "d": .pickDevice, "h": .home, "s": .appSwitcher, "l": .lock, "r": .rotate,
        "i": .toggleType, "t": .toggleType, "p": .paste,
        "[": .zoomOut, "<": .zoomOut, "]": .zoomIn, ">": .zoomIn, "0": .zoomReset,
    ]
    private static let touchButtonKeys: [String: (String, String)] = [
        "k": ("software-keyboard", "Toggle software keyboard"),
        "+": ("volume-up", "Volume Up"), "=": ("volume-up", "Volume Up"),
        "-": ("volume-down", "Volume Down"), "_": ("volume-down", "Volume Down"),
        "a": ("action", "Action button"), "n": ("pull-down-to-notification-center", "Notification Center"),
    ]
    private static let scrollDeltas: [MouseButton: (Double, Double)] = [
        .wheelUp: (0, 60), .wheelDown: (0, -60), .wheelLeft: (60, 0), .wheelRight: (-60, 0),
    ]

    func readStdin() {
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(STDIN_FILENO, &buf, buf.count)
            if count > 0 {
                escapeTimer?.cancel()
                for event in inputParser.feed(data: Data(bytes: buf, count: count)) {
                    handleEvent(event: event)
                }
                if inputParser.hasPendingEscape {
                    let timer = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        for event in inputParser.flushPendingEscape() {
                            handleEvent(event: event)
                        }
                    }
                    escapeTimer = timer
                    renderQueue.asyncAfter(deadline: .now() + 0.025, execute: timer)
                }
                continue
            }
            if count < 0, errno == EINTR {
                continue
            }
            if count < 0, errno == EAGAIN {
                return
            }
            cleanupAndExit(code: 0)
        }
    }

    func performToolbarAction(action: ToolbarAction) {
        if let mapped = Self.toolbarButtons[action] {
            bridge.sendButton(button: mapped.0); setStatus(message: mapped.1, clearAfter: 1.5); return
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

    func handleEvent(event: TerminalEvent) {
        switch event {
        case .decrqmResponse(let mode, let status):
            if mode == 1016, status == 1 || status == 2, config.mouseMode == "auto" {
                enablePixelMouse()
            }
        case .pixelSizeResponse(let height, let width):
            guard width > 0, height > 0 else { return }
            queriedPixelSize = (width, height)
            refreshTerminalGeometry()
            if let jpeg = lastRenderedJPEG, !devicePicker.isOpen {
                renderJPEG(jpeg: jpeg, forceClear: false)
            }
        case .mouse(let mouse): handleMouse(mouse: mouse)
        case .key(let key): handleKey(key: key)
        case .paste(let text):
            guard inputMode == .type, !devicePicker.isOpen else { return }
            bridge.sendKeyCommand(command: .paste(text: text))
        }
    }

    private func handleMouse(mouse: MouseEvent) {
        let cell = resolveCell(mouse: mouse)
        if devicePicker.isOpen {
            handlePickerMouse(mouse: mouse, cellRow: cell.row); return
        }
        if cell.row >= terminalGeom.rows {
            handleStatusBarMouse(mouse: mouse, cellCol: cell.col); return
        }
        guard let layout = currentLayout else { return }
        if mouse.phase == .scroll {
            if let delta = Self.scrollDeltas[mouse.button] {
                bridge.sendScroll(deltaX: delta.0, deltaY: delta.1)
            }
            return
        }
        if mouse.button == .left {
            handleTouchMouse(mouse: mouse, layout: layout)
        }
    }

    private func resolveCell(mouse: MouseEvent) -> (col: Int, row: Int) {
        guard usePixelMouse else { return (mouse.x, mouse.y) }
        if let layout = currentLayout {
            return layout.cell(pixelX: mouse.x, pixelY: mouse.y)
        }
        return (
            max(1, Int(Double(mouse.x - 1) / terminalGeom.cellPixelWidth) + 1),
            max(1, Int(Double(mouse.y - 1) / terminalGeom.cellPixelHeight) + 1)
        )
    }

    private func handleStatusBarMouse(mouse: MouseEvent, cellCol: Int) {
        if mouse.button == .left, mouse.phase == .down {
            if let action = statusBar.action(column: cellCol) {
                performToolbarAction(action: action)
            } else if showHelp {
                showHelp = false; redrawStatusBar()
            }
        }
        if mouse.phase == .released, isTouchActive, let lastPt = lastTouchPoint {
            isTouchActive = false; lastTouchPoint = nil; bridge.sendTouch(phase: "touch1-up", point: lastPt)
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
                isTouchActive = true; lastTouchPoint = point; lastMoveTime = CFAbsoluteTimeGetCurrent()
                bridge.sendTouch(phase: "touch1-down", point: point, includeEdge: true)
            }
        case .drag:
            let now = CFAbsoluteTimeGetCurrent()
            guard isTouchActive, now - lastMoveTime >= (1.0 / 60.0),
                  let point = mapPoint(true), point != lastTouchPoint else { return }
            lastTouchPoint = point; lastMoveTime = now; bridge.sendTouch(phase: "touch1-move", point: point)
        case .released:
            guard isTouchActive else { return }
            isTouchActive = false
            let point = mapPoint(true) ?? lastTouchPoint
            lastTouchPoint = nil
            if let point {
                bridge.sendTouch(phase: "touch1-up", point: point)
            }
        case .scroll: break
        }
    }

    private func handleKey(key: TerminalKey) {
        if key == .ctrl("c") {
            cleanupAndExit(code: 0)
        }
        if devicePicker.isOpen {
            handlePickerKey(key: key); return
        }
        if key == .ctrl("p") {
            openDevicePicker(); return
        }
        if key == .ctrl("k") || key == .ctrl("]") {
            toggleTypeMode(); return
        }
        if inputMode == .type {
            if key == .escape {
                inputMode = .touch; setStatus(message: "Touch mode", clearAfter: 1.5); return
            }
            if let cmd = BaguetteKeyMapper.command(key: key) {
                bridge.sendKeyCommand(command: cmd)
            }
            return
        }
        handleTouchKey(key: key)
    }

    private func handleTouchKey(key: TerminalKey) {
        if key == .escape {
            if showHelp {
                showHelp = false; redrawStatusBar()
            }; return
        }
        if key == .enter {
            performToolbarAction(action: .toggleType); return
        }
        guard case .character(let raw) = key else { return }
        let char = raw.lowercased()
        if let action = Self.touchToolbarKeys[char] {
            performToolbarAction(action: action)
        } else if let btn = Self.touchButtonKeys[char] {
            bridge.sendButton(button: btn.0); setStatus(message: btn.1, clearAfter: 1.5)
        } else if char == "f" {
            currentFPS = currentFPS < 20 ? 30 : (currentFPS < 45 ? 60 : 15)
            pacing = FramePacing()
            bridge.setFPS(fps: currentFPS); setStatus(message: "Target FPS: \(currentFPS)", clearAfter: 2.0)
        } else if char == "?" {
            showHelp.toggle(); redrawStatusBar()
        }
    }

    private func rotateSimulator() {
        let previous = currentOrientation
        let next = previous.nextClockwise()
        currentOrientation = next
        setStatus(message: "Rotating: \(next.rawValue)…", clearAfter: 2.0)
        bridge.setOrientationAsync(orientation: next) { [weak self] ok in
            self?.renderQueue.async { [weak self] in
                guard let self else { return }
                if !ok, currentOrientation == next {
                    currentOrientation = previous
                }
                setStatus(message: ok ? "Orientation: \(next.rawValue)" : "Rotate failed", clearAfter: ok ? 2.0 : 2.5)
            }
        }
    }

    private func toggleTypeMode() {
        inputMode = inputMode == .touch ? .type : .touch
        showHelp = false
        let msg = inputMode == .type ? "Type mode — keys go to simulator (Esc or Ctrl+K to exit)" : "Touch mode"
        setStatus(message: msg, clearAfter: inputMode == .type ? 2.5 : 1.5)
    }

    private func pasteClipboard() {
        let generation = bridgeGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let res = BaguetteBridge.runExecutableSync(executable: "/usr/bin/pbpaste", args: [], timeout: 5)
            let text = res.exitCode == 0 ? String(data: res.stdout, encoding: .utf8) : nil
            completeClipboardPaste(text: text, generation: generation)
        }
    }

    func completeClipboardPaste(text: String?, generation: Int) {
        onRender(generation: generation) { app in
            guard let text else {
                app.setStatus(message: "Paste failed", clearAfter: 2)
                return
            }
            if !text.isEmpty {
                app.bridge.sendKeyCommand(command: .paste(text: text))
            }
            app.setStatus(message: text.isEmpty ? "Clipboard is empty" : "Pasted \(text.count) chars", clearAfter: 1.5)
        }
    }
}

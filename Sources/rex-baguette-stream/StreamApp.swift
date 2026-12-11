import Darwin
import Foundation
import RexBaguetteCore

final class StreamApp {
    let config: CLIConfig
    var bridge: BaguetteBridge
    let encoder = KittyGraphicsEncoder()
    let inputParser = TerminalInputParser()
    let statusBar = StatusBarRenderer()
    let devicePicker = DevicePickerOverlay()
    let sessionStore = SessionStore()

    var currentUDID: String
    var currentDeviceName: String
    var bridgeGeneration = 0

    let renderQueue = DispatchQueue(label: "rex.baguette.render")
    let frameLock = NSLock()
    var pendingJPEG: Data?
    var pendingGeneration = 0
    var lastRenderedJPEG: Data?
    var isRenderingFrame = false

    var terminalGeom = TerminalGeometry(cols: 80, rows: 24, pixelWidth: 720, pixelHeight: 432)
    var queriedPixelSize: (width: Int, height: Int)?
    var currentLayout: ViewportLayout?
    var deviceDims = SimulatorDimensions(width: 402, height: 874)
    var hasQueriedDeviceDims = false
    var hasFallbackDeviceDims = false

    var usePixelMouse = false
    var inputMode: InputMode = .touch
    var showHelp = false
    var currentOrientation: DeviceOrientation = .portrait
    var currentFPS: Int
    var currentDisplayScale: Double
    var currentStreamScale: Int
    var measuredFPS = 0.0
    var frameTimestamps: [CFAbsoluteTime] = []

    var statusMessage: String?
    var statusClearWorkItem: DispatchWorkItem?
    var idleFPSWorkItem: DispatchWorkItem?
    var lastStatusBarUpdate: CFAbsoluteTime = 0

    var isTouchActive = false
    var lastTouchPoint: DevicePoint?
    var lastMoveTime: CFAbsoluteTime = 0
    var escapeTimer: DispatchWorkItem?

    private var originalTermios = termios()
    private var originalStdinFlags: Int32 = -1
    private var rawModeEnabled = false
    private var cleanedUp = false
    private var signalSources: [DispatchSourceSignal] = []
    private var stdinSource: DispatchSourceRead?

    init(config: CLIConfig) {
        self.config = config
        currentUDID = config.udid
        currentDeviceName = config.deviceName
        currentFPS = config.fps
        currentDisplayScale = config.maxDisplayScale
        currentStreamScale = config.scale
        bridge = BaguetteBridge(baguettePath: config.baguettePath, udid: config.udid, deviceSet: config.deviceSet)
    }

    func run() -> Int32 {
        guard isatty(STDIN_FILENO) != 0, isatty(STDOUT_FILENO) != 0 else {
            fputs("Error: rex-baguette-stream must be run inside an interactive terminal (Rex pane).\n", stderr)
            return 1
        }
        setupTerminal()
        setupSignals()
        setupStdinReader()
        refreshTerminalGeometry()
        if config.mouseMode == "pixel" {
            enablePixelMouse()
        } else {
            writeStdout(data: Data((config.mouseMode == "auto" ? "\u{1B}[?1016$p\u{1B}[14t" : "\u{1B}[14t").utf8))
        }

        renderSplash(message: config
            .bootIfNeeded ? "Booting \(currentDeviceName)…" : "Connecting to \(currentDeviceName)…")
        if !config.sessionID.isEmpty {
            sessionStore.save(sessionID: config.sessionID, udid: currentUDID, name: currentDeviceName)
        }
        launchBootstrap(
            activeBridge: bridge, generation: bridgeGeneration, deviceName: currentDeviceName, boot: config.bootIfNeeded
        )
        dispatchMain()
    }

    func enablePixelMouse() {
        usePixelMouse = true
        writeStdout(data: Data("\u{1B}[?1016h".utf8))
    }

    func cleanupAndExit(code: Int32 = 0) -> Never {
        if !cleanedUp {
            cleanedUp = true
            bridge.stop()
            let seq = "\u{1B}_Ga=d,d=A,q=2\u{1B}\\\u{1B}[?1016l\u{1B}[?1006l\u{1B}[?1002l\u{1B}[?1000l"
                + "\u{1B}[?25h\u{1B}]7501;state=idle\u{07}\u{1B}[?1049l"
            writeStdout(data: Data(seq.utf8))
            if rawModeEnabled {
                tcsetattr(STDIN_FILENO, TCSAFLUSH, &originalTermios)
                rawModeEnabled = false
            }
            if originalStdinFlags >= 0 {
                _ = fcntl(STDIN_FILENO, F_SETFL, originalStdinFlags)
            }
        }
        exit(code)
    }

    func refreshTerminalGeometry() {
        var winSize = winsize()
        let hasSize = ioctl(STDOUT_FILENO, TIOCGWINSZ, &winSize) == 0 && winSize.ws_col > 0 && winSize.ws_row > 0
        let cols = hasSize ? Int(winSize.ws_col) : 80
        let rows = hasSize ? Int(winSize.ws_row) : 24
        var pxW = hasSize ? Int(winSize.ws_xpixel) : 0
        var pxH = hasSize ? Int(winSize.ws_ypixel) : 0
        if pxW == 0 || pxH == 0, let queried = queriedPixelSize {
            pxW = queried.width
            pxH = queried.height
        }
        terminalGeom = TerminalGeometry(cols: cols, rows: rows, pixelWidth: pxW, pixelHeight: pxH)
    }

    func writeStdout(data: Data) {
        guard !data.isEmpty else { return }
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let written = Darwin.write(STDOUT_FILENO, base.advanced(by: offset), data.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0, errno == EINTR {
                    continue
                } else if written < 0, errno == EAGAIN {
                    var pfd = pollfd(fd: STDOUT_FILENO, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&pfd, 1, 250)
                } else {
                    break
                }
            }
        }
    }

    private func setupTerminal() {
        tcgetattr(STDIN_FILENO, &originalTermios)
        var raw = originalTermios
        cfmakeraw(&raw)
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        rawModeEnabled = true
        let seq = "\u{1B}[?1049h\u{1B}[?25l\u{1B}[2J\u{1B}[H\u{1B}[?1000h\u{1B}[?1002h\u{1B}[?1006h"
            + "\u{1B}]2;Sim: \(currentDeviceName)\u{07}"
            + "\u{1B}]7501;state=working;app=baguette;msg=Streaming \(currentDeviceName)\u{07}"
        writeStdout(data: Data(seq.utf8))
    }

    private func setupSignals() {
        let onExit: () -> Void = { [weak self] in self?.renderQueue.async { self?.cleanupAndExit(code: 0) } }
        let entries: [(Int32, () -> Void)] = [
            (SIGINT, onExit), (SIGTERM, onExit), (SIGHUP, onExit),
            (SIGWINCH, { [weak self] in self?.handleResize() }),
        ]
        signalSources = entries.map { sig, handler in
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: renderQueue)
            src.setEventHandler(handler: handler)
            src.resume()
            return src
        }
    }

    private func setupStdinReader() {
        originalStdinFlags = fcntl(STDIN_FILENO, F_GETFL, 0)
        _ = fcntl(STDIN_FILENO, F_SETFL, originalStdinFlags | O_NONBLOCK)
        let src = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: renderQueue)
        src.setEventHandler { [weak self] in self?.readStdin() }
        src.resume()
        stdinSource = src
    }
}

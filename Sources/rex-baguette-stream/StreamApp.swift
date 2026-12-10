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
    var bridgeGeneration: Int = 0

    let renderQueue = DispatchQueue(label: "rex.baguette.render")
    let frameLock = NSLock()
    var pendingJPEG: Data?
    var pendingGeneration = 0
    var lastRenderedJPEG: Data?
    var isRenderingFrame = false

    private var originalTermios = termios()
    private var originalStdinFlags: Int32 = -1
    private var rawModeEnabled = false
    private var cleanedUp = false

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
    var measuredFPS: Double = 0
    var frameTimestamps: [CFAbsoluteTime] = []

    var statusMessage: String?
    var statusClearWorkItem: DispatchWorkItem?
    var idleFPSWorkItem: DispatchWorkItem?
    var lastStatusBarUpdate: CFAbsoluteTime = 0

    var isTouchActive = false
    var lastTouchPoint: DevicePoint?
    var lastMoveTime: CFAbsoluteTime = 0

    var escapeTimer: DispatchWorkItem?
    private var sigwinchSource: DispatchSourceSignal?
    private var sigintSource: DispatchSourceSignal?
    private var sigtermSource: DispatchSourceSignal?
    private var sighupSource: DispatchSourceSignal?
    private var stdinSource: DispatchSourceRead?

    init(config: CLIConfig) {
        self.config = config
        currentUDID = config.udid
        currentDeviceName = config.deviceName
        currentFPS = config.fps
        currentDisplayScale = config.maxDisplayScale
        currentStreamScale = config.scale
        bridge = BaguetteBridge(
            baguettePath: config.baguettePath,
            udid: config.udid,
            deviceSet: config.deviceSet
        )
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
        configureMouseProbe()

        renderSplash(message: config
            .bootIfNeeded ? "Booting \(currentDeviceName)…" : "Connecting to \(currentDeviceName)…")

        if !config.sessionID.isEmpty {
            sessionStore.save(sessionID: config.sessionID, udid: currentUDID, name: currentDeviceName)
        }

        let gen = bridgeGeneration
        let activeBridge = bridge
        let boot = config.bootIfNeeded
        let name = currentDeviceName
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.bootstrapSimulator(activeBridge: activeBridge, generation: gen, deviceName: name, bootIfNeeded: boot)
        }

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

            var exitSeq = "\u{1B}_Ga=d,d=A,q=2\u{1B}\\"
            exitSeq += "\u{1B}[?1016l\u{1B}[?1006l\u{1B}[?1002l\u{1B}[?1000l"
            exitSeq += "\u{1B}[?25h"
            exitSeq += "\u{1B}]7501;state=idle\u{07}"
            exitSeq += "\u{1B}[?1049l"
            writeStdout(data: Data(exitSeq.utf8))

            if rawModeEnabled {
                tcsetattr(STDIN_FILENO, TCSAFLUSH, &originalTermios)
                rawModeEnabled = false
            }
            // O_NONBLOCK lives on the terminal's shared file description; hand it back as found.
            if originalStdinFlags >= 0 {
                _ = fcntl(STDIN_FILENO, F_SETFL, originalStdinFlags)
            }
        }
        exit(code)
    }

    func refreshTerminalGeometry() {
        var winSize = winsize()
        let cols: Int
        let rows: Int
        var pxW = 0
        var pxH = 0
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &winSize) == 0, winSize.ws_col > 0, winSize.ws_row > 0 {
            cols = Int(winSize.ws_col)
            rows = Int(winSize.ws_row)
            pxW = Int(winSize.ws_xpixel)
            pxH = Int(winSize.ws_ypixel)
        } else {
            cols = 80
            rows = 24
        }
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
            var remaining = data.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(STDOUT_FILENO, base.advanced(by: offset), remaining)
                if written > 0 {
                    offset += written
                    remaining -= written
                } else if written < 0, errno == EINTR {
                    continue
                } else if written < 0, errno == EAGAIN {
                    // stdout usually shares stdin's non-blocking file description: sleep until
                    // the terminal drains instead of spinning on EAGAIN.
                    var pollFD = pollfd(fd: STDOUT_FILENO, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&pollFD, 1, 250)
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

        var initSeq = "\u{1B}[?1049h\u{1B}[?25l\u{1B}[2J\u{1B}[H"
        initSeq += "\u{1B}[?1000h\u{1B}[?1002h\u{1B}[?1006h"
        initSeq += "\u{1B}]2;Sim: \(currentDeviceName)\u{07}"
        initSeq += "\u{1B}]7501;state=working;app=baguette;msg=Streaming \(currentDeviceName)\u{07}"
        writeStdout(data: Data(initSeq.utf8))
    }

    private func configureMouseProbe() {
        if config.mouseMode == "pixel" {
            enablePixelMouse()
        } else if config.mouseMode == "auto" {
            writeStdout(data: Data("\u{1B}[?1016$p\u{1B}[14t".utf8))
        } else {
            writeStdout(data: Data("\u{1B}[14t".utf8))
        }
    }

    private func setupSignals() {
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        signal(SIGWINCH, SIG_IGN)

        let handleExit: () -> Void = { [weak self] in
            self?.renderQueue.async {
                self?.cleanupAndExit(code: 0)
            }
        }

        sigintSource = makeSignalSource(sig: SIGINT, handler: handleExit)
        sigtermSource = makeSignalSource(sig: SIGTERM, handler: handleExit)
        sighupSource = makeSignalSource(sig: SIGHUP, handler: handleExit)
        sigwinchSource = makeSignalSource(sig: SIGWINCH) { [weak self] in
            self?.handleResize()
        }
    }

    private func makeSignalSource(sig: Int32, handler: @escaping () -> Void) -> DispatchSourceSignal {
        let source = DispatchSource.makeSignalSource(signal: sig, queue: renderQueue)
        source.setEventHandler(handler: handler)
        source.resume()
        return source
    }

    private func setupStdinReader() {
        let flags = fcntl(STDIN_FILENO, F_GETFL, 0)
        originalStdinFlags = flags
        _ = fcntl(STDIN_FILENO, F_SETFL, flags | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: renderQueue)
        source.setEventHandler { [weak self] in
            self?.readStdin()
        }
        source.resume()
        stdinSource = source
    }
}

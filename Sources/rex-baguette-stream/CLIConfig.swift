import Darwin
import Foundation
import RexBaguetteCore

struct CLIConfig {
    var udid = ""
    var deviceName = ""
    var sessionID = ProcessInfo.processInfo.environment["REX_SESSION"] ?? ""
    var baguettePath = ""
    var deviceSet: String?
    var fps = 30
    var quality = 0.85
    var scale = 2
    var maxDim = 1400
    var maxDisplayScale = 1.5
    var adaptive = true
    var bands = false
    var quantize = false
    var codec: KittyCodec = .zlib
    var mouseMode = "auto"
    var bootIfNeeded = false

    private static let valueOptions: [String: (String, inout Self) -> Bool] = [
        "--udid": { val, cfg in cfg.udid = val; return true },
        "--name": { val, cfg in cfg.deviceName = val; return true },
        "--session-id": { val, cfg in cfg.sessionID = val; return true },
        "--baguette": { val, cfg in cfg.baguettePath = (val as NSString).expandingTildeInPath; return true },
        "--device-set": { val, cfg in cfg.deviceSet = (val as NSString).expandingTildeInPath; return true },
        "--mouse": { val, cfg in
            let mode = val.lowercased()
            guard ["auto", "pixel", "cell"].contains(mode) else { return false }
            cfg.mouseMode = mode; return true
        },
        "--codec": { val, cfg in
            guard let parsed = KittyCodec(rawValue: val.lowercased()) else { return false }
            cfg.codec = parsed; return true
        },
        "--fps": { val, cfg in
            guard let parsed = integer(text: val, range: 1...120) else { return false }
            cfg.fps = parsed; return true
        },
        "--quality": { val, cfg in
            guard let parsed = Double(val), parsed > 0, parsed <= 1 else { return false }
            cfg.quality = parsed; return true
        },
        "--scale": { val, cfg in
            guard let parsed = integer(text: val, range: 1...4) else { return false }
            cfg.scale = parsed; return true
        },
        "--max-dim": { val, cfg in
            guard let parsed = integer(text: val, range: 240...2000) else { return false }
            cfg.maxDim = parsed; return true
        },
        "--max-scale": { val, cfg in
            guard let parsed = Double(val), parsed >= 0, parsed <= 10 else { return false }
            cfg.maxDisplayScale = parsed; return true
        },
    ]

    static func parse(args: [String]) -> Self? {
        var cfg = Self()
        var idx = 1
        while idx < args.count {
            idx = applyArg(args: args, index: idx, config: &cfg) + 1
        }
        guard !cfg.udid.isEmpty else {
            fputs("Error: --udid <UDID> is required.\n", stderr)
            printUsage(stream: stderr)
            return nil
        }
        if cfg.deviceName.isEmpty {
            cfg.deviceName = String(cfg.udid.prefix(8))
        }
        if cfg.baguettePath.isEmpty {
            cfg.baguettePath = resolveBaguetteBinary()
        }
        return cfg
    }

    static func resolveBaguetteBinary() -> String {
        let fileManager = FileManager.default
        let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
            .map { "\($0)/baguette" }
        let candidates = [
            "/opt/homebrew/bin/baguette", "/usr/local/bin/baguette", "\(NSHomeDirectory())/.local/bin/baguette",
        ] + pathDirs
        return candidates.first { fileManager.isExecutableFile(atPath: $0) } ?? "/opt/homebrew/bin/baguette"
    }

    static func printUsage(stream: UnsafeMutablePointer<FILE> = stderr) {
        let usage = """
        rex-baguette-stream — Live Baguette simulator streamer for Rex (Kitty graphics)
        USAGE: rex-baguette-stream --udid <UDID> [OPTIONS]
        OPTIONS:
          --udid <UDID>          Simulator UDID (required)
          --name <LABEL>         Device display name for the status bar
          --session-id <ID>      Rex session ID for per-session binding (default: $REX_SESSION)
          --baguette <PATH>      Path to baguette binary (auto-detected)
          --device-set <PATH>    Custom CoreSimulator device set path
          --fps <N>              Target FPS (1–120, default: 30)
          --quality <0.0-1.0>    JPEG quality (default: 0.85)
          --scale <1-4>          Baguette downscale divisor (default: 2)
          --max-scale <FLOAT>    Max display scale multiplier; 0 = fill pane (default: 1.5)
          --max-dim <PX>         Max render pixel dimension (240–2000, default: 1400)
          --no-adaptive          Keep FPS and resolution fixed under load
          --bands                Send only changed horizontal bands (raw/zlib)
          --quantize             Enable RGB565 LSB noise quantization for smaller zlib payloads
          --codec <MODE>         Kitty payload codec: zlib | raw | png (default: zlib)
          --mouse <MODE>         Mouse mode: auto | pixel | cell (default: auto)
          --boot                 Boot simulator headlessly before streaming
          -h, --help             Show this help
        """
        fputs(usage + "\n", stream)
    }

    private static func applyArg(args: [String], index: Int, config: inout Self) -> Int {
        let arg = args[index]
        if arg == "-h" || arg == "--help" {
            printUsage(stream: stdout); exit(0)
        }
        if arg == "--no-adaptive" {
            config.adaptive = false; return index
        }
        if arg == "--bands" {
            config.bands = true; return index
        }
        if arg == "--quantize" {
            config.quantize = true; return index
        }
        if arg == "--boot" {
            config.bootIfNeeded = true; return index
        }
        let option = TerminalText.singleLine(text: arg)
        if let handler = valueOptions[arg] {
            let next = index + 1
            if next >= args.count {
                fputs("rex-baguette-stream: warning: missing value for \(option)\n", stderr)
            } else if !handler(args[next], &config) {
                let value = TerminalText.singleLine(text: args[next])
                fputs(
                    "rex-baguette-stream: warning: ignoring invalid value '\(value)' for \(option)\n",
                    stderr
                )
            }
            return next
        }
        if !arg.hasPrefix("-"), config.udid.isEmpty {
            config.udid = arg
        } else {
            fputs(
                "rex-baguette-stream: warning: ignoring unrecognized argument '\(option)'\n",
                stderr
            )
        }
        return index
    }

    private static func integer(text: String, range: ClosedRange<Int>) -> Int? {
        guard let num = Double(text), num == num.rounded(), let val = Int(exactly: num), range.contains(val) else {
            return nil
        }
        return val
    }
}

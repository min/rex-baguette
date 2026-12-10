import Darwin
import Foundation
import RexBaguetteCore

struct CLIConfig {
    var udid: String = ""
    var deviceName: String = ""
    var sessionID: String = ProcessInfo.processInfo.environment["REX_SESSION"] ?? ""
    var baguettePath: String = ""
    var deviceSet: String?
    var fps: Int = 30
    var quality: Double = 0.85
    var scale: Int = 2
    var maxDim: Int = 1400
    var maxDisplayScale: Double = 1.5
    var quantize: Bool = false
    var codec: KittyCodec = .zlib
    var mouseMode: String = "auto"
    var bootIfNeeded: Bool = false

    /// Value-taking options. Each handler returns false when the value is not acceptable, in
    /// which case the default is kept and a warning is printed.
    private static let valueOptions: [String: (String, inout Self) -> Bool] = [
        "--udid": { value, cfg in
            cfg.udid = value
            return true
        },
        "--name": { value, cfg in
            cfg.deviceName = value
            return true
        },
        "--session-id": { value, cfg in
            cfg.sessionID = value
            return true
        },
        "--baguette": { value, cfg in
            cfg.baguettePath = expandTilde(path: value)
            return true
        },
        "--device-set": { value, cfg in
            cfg.deviceSet = expandTilde(path: value)
            return true
        },
        "--mouse": { value, cfg in
            let mode = value.lowercased()
            guard ["auto", "pixel", "cell"].contains(mode) else { return false }
            cfg.mouseMode = mode
            return true
        },
        "--codec": { value, cfg in
            guard let parsed = KittyCodec(rawValue: value.lowercased()) else { return false }
            cfg.codec = parsed
            return true
        },
        "--fps": { value, cfg in
            guard let parsed = integer(text: value, range: 1...120) else { return false }
            cfg.fps = parsed
            return true
        },
        "--quality": { value, cfg in
            guard let parsed = Double(value), parsed > 0.0, parsed <= 1.0 else { return false }
            cfg.quality = parsed
            return true
        },
        "--scale": { value, cfg in
            guard let parsed = integer(text: value, range: 1...4) else { return false }
            cfg.scale = parsed
            return true
        },
        "--max-dim": { value, cfg in
            guard let parsed = integer(text: value, range: 240...2000) else { return false }
            cfg.maxDim = parsed
            return true
        },
        "--max-scale": { value, cfg in
            guard let parsed = Double(value), parsed >= 0.0, parsed <= 10.0 else { return false }
            cfg.maxDisplayScale = parsed
            return true
        },
    ]

    static func parse(args: [String]) -> Self? {
        var cfg = Self()
        var index = 1
        while index < args.count {
            index = applyOption(arg: args[index], args: args, index: index, config: &cfg)
            index += 1
        }

        if cfg.udid.isEmpty {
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
        let fixedCandidates = [
            "/opt/homebrew/bin/baguette",
            "/usr/local/bin/baguette",
            "\(NSHomeDirectory())/.local/bin/baguette",
        ]
        for path in fixedCandidates where fileManager.isExecutableFile(atPath: path) {
            return path
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = "\(dir)/baguette"
                if fileManager.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return "/opt/homebrew/bin/baguette"
    }

    static func printUsage(stream: UnsafeMutablePointer<FILE> = stderr) {
        let usage = """
        rex-baguette-stream — Live Baguette simulator streamer for Rex (Kitty graphics)

        USAGE:
          rex-baguette-stream --udid <UDID> [OPTIONS]

        OPTIONS:
          --udid <UDID>          Simulator UDID (required)
          --name <LABEL>         Device display name for the status bar
          --session-id <ID>      Rex session ID for per-session binding (defaults to $REX_SESSION)
          --baguette <PATH>      Path to baguette binary (auto-detected)
          --device-set <PATH>    Custom CoreSimulator device set path
          --fps <N>              Target FPS (1–120, default: 30)
          --quality <0.0-1.0>    JPEG quality (default: 0.85)
          --scale <1-4>          Baguette downscale divisor (default: 2)
          --max-scale <FLOAT>    Max display size multiplier of logical points; 0 = fill pane (default: 1.5)
          --max-dim <PX>         Max render pixel dimension (240–2000, default: 1400)
          --quantize             Enable RGB565 LSB noise quantization for smaller zlib payloads
          --codec <MODE>         Kitty payload codec: zlib | raw | png (default: zlib)
          --mouse <MODE>         Mouse mode: auto | pixel | cell (default: auto)
          --boot                 Boot simulator headlessly before streaming
          -h, --help             Show this help
        """
        fputs(usage + "\n", stream)
    }

    /// Parses a whole number within `range`. Accepts "30.0" as well as "30", since Lua hosts may
    /// format whole floats either way.
    private static func integer(text: String, range: ClosedRange<Int>) -> Int? {
        guard let number = Double(text), number == number.rounded(), let value = Int(exactly: number),
              range.contains(value) else {
            return nil
        }
        return value
    }

    /// Expands a leading `~`, which reaches us unexpanded when Rex starts the streamer without a shell.
    private static func expandTilde(path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    private static func warn(message: String) {
        fputs("rex-baguette-stream: warning: \(message)\n", stderr)
    }

    private static func applyOption(arg: String, args: [String], index: Int, config: inout Self) -> Int {
        switch arg {
        case "-h", "--help":
            printUsage(stream: stdout)
            exit(0)
        case "--quantize":
            config.quantize = true
            return index
        case "--boot":
            config.bootIfNeeded = true
            return index
        default:
            if let handler = valueOptions[arg] {
                let nextIndex = index + 1
                guard nextIndex < args.count else {
                    warn(message: "missing value for \(arg)")
                    return nextIndex
                }
                if !handler(args[nextIndex], &config) {
                    warn(message: "ignoring invalid value '\(args[nextIndex])' for \(arg)")
                }
                return nextIndex
            }
            if !arg.hasPrefix("-"), config.udid.isEmpty {
                config.udid = arg
            } else {
                warn(message: "ignoring unrecognized argument '\(arg)'")
            }
            return index
        }
    }
}

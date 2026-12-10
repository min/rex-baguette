import Foundation

public struct SimulatorInfo: Equatable {
    public let udid: String
    public let name: String
    public let runtime: String
    public let state: String
    public let isBooted: Bool

    public init(udid: String, name: String, runtime: String, state: String, isBooted: Bool) {
        self.udid = udid
        self.name = name
        self.runtime = runtime
        self.state = state
        self.isBooted = isBooted
    }
}

public struct SessionBinding: Equatable, Codable {
    public let udid: String
    public let name: String

    public init(udid: String, name: String) {
        self.udid = udid
        self.name = name
    }
}

/// Persists per-Rex-session simulator selections at `~/.cache/rex-baguette/sessions.json`
/// so both the Swift streamer (on hot-swap) and the Lua plugin stay in sync.
public final class SessionStore {
    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let cacheHome = ProcessInfo.processInfo.environment["XDG_CACHE_HOME"]
                .flatMap { $0.isEmpty ? nil : $0 }
                ?? "\(NSHomeDirectory())/.cache"
            self.fileURL = URL(fileURLWithPath: "\(cacheHome)/rex-baguette/sessions.json")
        }
    }

    public func loadAll() -> [String: SessionBinding] {
        guard let data = try? Data(contentsOf: fileURL),
              let map = try? JSONDecoder().decode([String: SessionBinding].self, from: data) else {
            return [:]
        }
        return map
    }

    public func binding(sessionID: String) -> SessionBinding? {
        guard !sessionID.isEmpty else { return nil }
        return loadAll()[sessionID]
    }

    public func save(sessionID: String, udid: String, name: String) {
        guard !sessionID.isEmpty, !udid.isEmpty else { return }
        var map = loadAll()
        map[sessionID] = SessionBinding(udid: udid, name: name)
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(map) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    /// Parses `baguette list --json` output into deduplicated simulators (booted first).
    public static func parseSimulatorListJSON(data: Data) -> [SimulatorInfo] {
        let rawStr = String(data: data, encoding: .utf8) ?? ""
        guard let start = rawStr.firstIndex(of: "{"),
              let end = rawStr.lastIndex(of: "}"),
              start <= end,
              let jsonData = String(rawStr[start...end]).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return []
        }

        var result: [SimulatorInfo] = []
        var seen = Set<String>()

        func appendList(items: [[String: Any]]?, bootedDefault: Bool) {
            guard let items else { return }
            for item in items {
                guard let udid = item["udid"] as? String, !udid.isEmpty, !seen.contains(udid) else {
                    continue
                }
                seen.insert(udid)
                let name = (item["name"] as? String) ?? String(udid.prefix(8))
                let runtime = (item["runtime"] as? String) ?? "iOS"
                let state = (item["state"] as? String) ?? (bootedDefault ? "Booted" : "Shutdown")
                let booted = bootedDefault || state.lowercased() == "booted"
                result.append(SimulatorInfo(
                    udid: udid,
                    name: name,
                    runtime: runtime,
                    state: state,
                    isBooted: booted
                ))
            }
        }

        appendList(items: obj["running"] as? [[String: Any]], bootedDefault: true)
        appendList(items: obj["available"] as? [[String: Any]], bootedDefault: false)
        return result
    }
}

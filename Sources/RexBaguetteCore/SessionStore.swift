import Foundation

public struct SimulatorInfo: Equatable {
    public let udid: String
    public let name: String
    public let runtime: String
    public let state: String
    public let isBooted: Bool
}

public struct SessionBinding: Equatable, Codable {
    public let udid: String
    public let name: String
}

/// Persists per-Rex-session simulator selections at `~/.cache/rex-baguette/sessions.json`.
public final class SessionStore {
    private struct RawSim: Decodable {
        let udid: String?
        let name: String?
        let runtime: String?
        let state: String?
    }

    private struct RawList: Decodable {
        let running: [RawSim]?
        let available: [RawSim]?
    }

    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let xdg = ProcessInfo.processInfo.environment["XDG_CACHE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            self.fileURL = URL(fileURLWithPath: "\(xdg ?? "\(NSHomeDirectory())/.cache")/rex-baguette/sessions.json")
        }
    }

    public func loadAll() -> [String: SessionBinding] {
        guard let data = try? Data(contentsOf: fileURL),
              let map = try? JSONDecoder().decode([String: SessionBinding].self, from: data) else { return [:] }
        return map
    }

    public func binding(sessionID: String) -> SessionBinding? {
        sessionID.isEmpty ? nil : loadAll()[sessionID]
    }

    public func save(sessionID: String, udid: String, name: String) {
        guard !sessionID.isEmpty, !udid.isEmpty else { return }
        var map = loadAll()
        map[sessionID] = SessionBinding(udid: udid, name: name)
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(map) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    /// Parses `baguette list --json` output into deduplicated simulators (booted first).
    public static func parseSimulatorListJSON(data: Data) -> [SimulatorInfo] {
        let rawStr = String(data: data, encoding: .utf8) ?? ""
        guard let start = rawStr.firstIndex(of: "{"), let end = rawStr.lastIndex(of: "}"), start <= end,
              let jsonData = String(rawStr[start...end]).data(using: .utf8),
              let list = try? JSONDecoder().decode(RawList.self, from: jsonData) else { return [] }

        var result: [SimulatorInfo] = []
        var seen = Set<String>()
        for (items, bootedDefault) in [(list.running ?? [], true), (list.available ?? [], false)] {
            for item in items {
                guard let udid = item.udid, !udid.isEmpty, seen.insert(udid).inserted else { continue }
                let state = item.state ?? (bootedDefault ? "Booted" : "Shutdown")
                result.append(SimulatorInfo(
                    udid: udid,
                    name: item.name ?? String(udid.prefix(8)),
                    runtime: item.runtime ?? "iOS",
                    state: state,
                    isBooted: bootedDefault || state.lowercased() == "booted"
                ))
            }
        }
        return result
    }
}

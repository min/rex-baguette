import Foundation

/// One-shot `baguette` queries: simulator list, boot, and logical screen dimensions.
public extension BaguetteBridge {
    /// Synchronously lists all running and available simulators via `baguette list --json`.
    func listSimulatorsSync() -> [SimulatorInfo] {
        var args = ["list", "--json"]
        if let deviceSet, !deviceSet.isEmpty {
            args.append(contentsOf: ["--device-set", deviceSet])
        }
        let res = runCommandSyncBinary(args: args, timeout: 15)
        guard res.exitCode == 0 else { return [] }
        return SessionStore.parseSimulatorListJSON(data: res.stdout)
    }

    /// Synchronously boots the simulator headlessly via `baguette boot`.
    func bootSync() -> (ok: Bool, error: String?) {
        let result = runCommandSync(args: baseArgs(subcommand: "boot"), timeout: 120)
        if result.exitCode == 0 {
            return (true, nil)
        }
        let msg = result.stderr.isEmpty ? result.stdout : result.stderr
        return (false, msg.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Queries logical screen dimensions in device points.
    /// Priority: `describe-ui` (`screen` then `frame`), then `chrome layout` (`screen`).
    func queryScreenDimensions() -> SimulatorDimensions? {
        if let dims = queryDescribeUIDimensions() {
            return dims
        }
        return queryChromeLayoutDimensions()
    }
}

private extension BaguetteBridge {
    func queryDescribeUIDimensions() -> SimulatorDimensions? {
        let uiRes = runCommandSync(args: baseArgs(subcommand: "describe-ui"), timeout: 10)
        guard uiRes.exitCode == 0,
              let data = uiRes.stdout.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let screen = obj["screen"] as? [String: Any], let dims = extractDims(dict: screen) {
            return dims
        }
        if let frame = obj["frame"] as? [String: Any], let dims = extractDims(dict: frame) {
            return dims
        }
        return nil
    }

    func queryChromeLayoutDimensions() -> SimulatorDimensions? {
        var chromeArgs = ["chrome", "layout", "--udid", udid]
        if let deviceSet, !deviceSet.isEmpty {
            chromeArgs.append(contentsOf: ["--device-set", deviceSet])
        }
        let chromeRes = runCommandSync(args: chromeArgs, timeout: 10)
        guard chromeRes.exitCode == 0,
              let data = chromeRes.stdout.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let screen = obj["screen"] as? [String: Any] else {
            return nil
        }
        return extractDims(dict: screen)
    }

    func extractDims(dict: [String: Any]) -> SimulatorDimensions? {
        guard let width = numberValue(any: dict["width"]),
              let height = numberValue(any: dict["height"]),
              width > 0, height > 0 else {
            return nil
        }
        return SimulatorDimensions(width: width, height: height)
    }

    func numberValue(any: Any?) -> Double? {
        if let value = any as? Double {
            return value
        }
        if let value = any as? Int {
            return Double(value)
        }
        if let value = any as? NSNumber {
            return value.doubleValue
        }
        return nil
    }
}

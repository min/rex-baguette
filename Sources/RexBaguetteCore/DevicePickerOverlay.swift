import Foundation

/// Interactive in-pane TUI device switcher overlay (supports keyboard filter/arrows and touch/mouse tap).
public final class DevicePickerOverlay {
    public private(set) var isOpen = false
    public private(set) var allDevices: [SimulatorInfo] = []
    public private(set) var filter = ""
    public private(set) var selectedIndex = 0
    public private(set) var scrollOffset = 0
    public private(set) var activeUDID = ""
    public private(set) var isLoading = false

    private var rowToDevice: [Int: SimulatorInfo] = [:]

    public init() {}

    public var filteredDevices: [SimulatorInfo] {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return allDevices }
        return allDevices.filter { sim in
            sim.name.lowercased().contains(query) || sim.runtime.lowercased().contains(query) || sim.udid.lowercased()
                .contains(query)
        }
    }

    public func open(currentUDID: String) {
        isOpen = true
        isLoading = true
        activeUDID = currentUDID
        filter = ""
        selectedIndex = 0
        scrollOffset = 0
        rowToDevice.removeAll()
    }

    public func setDevices(devices: [SimulatorInfo]) {
        allDevices = devices
        isLoading = false
        clampSelection()
        if let idx = filteredDevices.firstIndex(where: { $0.udid == activeUDID }) {
            selectedIndex = idx
        }
    }

    public func close() {
        isOpen = false
        isLoading = false
        filter = ""
        rowToDevice.removeAll()
    }

    public func moveSelection(delta: Int) {
        let count = filteredDevices.count
        selectedIndex = count > 0 ? (selectedIndex + delta + count) % count : 0
    }

    public func appendFilter(text: String) {
        filter += text
        selectedIndex = 0
        scrollOffset = 0
    }

    public func backspaceFilter() {
        guard !filter.isEmpty else { return }
        filter.removeLast()
        selectedIndex = 0
        scrollOffset = 0
    }

    public func selectedDevice() -> SimulatorInfo? {
        let list = filteredDevices
        return list.indices.contains(selectedIndex) ? list[selectedIndex] : nil
    }

    public func device(row: Int) -> SimulatorInfo? {
        rowToDevice[row]
    }

    public func render(cols: Int, rows: Int) -> Data {
        rowToDevice.removeAll(keepingCapacity: true)
        let boxWidth = min(max(36, cols - 4), 76)
        let startCol = max(1, (cols - boxWidth) / 2 + 1)
        let reset = "\u{1B}[0m"
        let title = pad(text: " Switch Simulator  (↑/↓ or tap · Enter select · Esc cancel)", width: boxWidth)
        let query = TerminalText.singleLine(text: filter)
        let prompt = filter.isEmpty ? " Filter: (type to search by name or iOS version…)" : " Filter: \(query)_"

        var out = "\u{1B}[?2026h\u{1B}_Ga=d,d=A,q=2\u{1B}\\\u{1B}[2J"
            + "\u{1B}[2;\(startCol)H\u{1B}[1;38;5;255;48;5;237m\(title)\(reset)"
            + "\u{1B}[3;\(startCol)H\u{1B}[38;5;222;48;5;235m\(pad(text: prompt, width: boxWidth))\(reset)"

        let listStartRow = 5
        let visibleCount = max(1, max(4, rows - 1) - listStartRow)
        let rowBg = "\u{1B}[38;5;252;48;5;234m"
        let dim = "\u{1B}[38;5;244;48;5;234m"

        if isLoading {
            out += "\u{1B}[\(listStartRow);\(startCol)H\(rowBg)\(pad(text: " Loading simulators via baguette list…", width: boxWidth))\(reset)"
        } else {
            let list = filteredDevices
            clampSelection()
            if list.isEmpty {
                out += "\u{1B}[\(listStartRow);\(startCol)H\(dim)\(pad(text: " No matching simulators.", width: boxWidth))\(reset)"
            } else {
                if selectedIndex < scrollOffset {
                    scrollOffset = selectedIndex
                }
                if selectedIndex >= scrollOffset + visibleCount {
                    scrollOffset = selectedIndex - visibleCount + 1
                }
                scrollOffset = max(0, min(scrollOffset, max(0, list.count - visibleCount)))
                for idx in scrollOffset..<min(list.count, scrollOffset + visibleCount) {
                    let sim = list[idx]
                    let row = listStartRow + (idx - scrollOffset)
                    rowToDevice[row] = sim
                    let style = idx == selectedIndex ? "\u{1B}[1;38;5;232;48;5;43m" : (sim.isBooted ? rowBg : dim)
                    out += "\u{1B}[\(row);\(startCol)H\(style)\(formatRow(sim: sim, boxWidth: boxWidth))\(reset)"
                }
            }
        }
        return Data((out + "\u{1B}[?2026l").utf8)
    }

    private func formatRow(sim: SimulatorInfo, boxWidth: Int) -> String {
        let marker = sim.isBooted ? "●" : "○"
        let name = TerminalText.singleLine(text: sim.name)
        let runtime = TerminalText.singleLine(text: sim.runtime)
        let left = " \(marker) \(name)\(sim.udid == activeUDID ? " [current]" : "")  (\(runtime))"
        let right = sim.isBooted ? "Booted" : TerminalText.singleLine(text: sim.state)
        guard left.count + right.count + 2 <= boxWidth else { return pad(text: left, width: boxWidth) }
        return left + String(repeating: " ", count: max(1, boxWidth - left.count - right.count - 1)) + right + " "
    }

    private func clampSelection() {
        let count = filteredDevices.count
        selectedIndex = count == 0 ? 0 : min(max(0, selectedIndex), count - 1)
        if count == 0 {
            scrollOffset = 0
        }
    }

    private func pad(text: String, width: Int) -> String {
        if text.count >= width {
            return String(text.prefix(max(0, width - 1))) + (width > 1 ? "…" : "")
        }
        return text + String(repeating: " ", count: width - text.count)
    }
}

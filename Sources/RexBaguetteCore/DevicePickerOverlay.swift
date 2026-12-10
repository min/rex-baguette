import Foundation

/// Interactive in-pane TUI device switcher overlay (supports both keyboard filter/arrows and touch/mouse tap).
public final class DevicePickerOverlay {
    public private(set) var isOpen: Bool = false
    public private(set) var allDevices: [SimulatorInfo] = []
    public private(set) var filter: String = ""
    public private(set) var selectedIndex: Int = 0
    public private(set) var scrollOffset: Int = 0
    public private(set) var activeUDID: String = ""
    public private(set) var isLoading: Bool = false

    private var rowToDevice: [Int: SimulatorInfo] = [:] // 1-based terminal row -> SimulatorInfo

    public init() {}

    public var filteredDevices: [SimulatorInfo] {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return allDevices }
        return allDevices.filter { sim in
            sim.name.lowercased().contains(query)
                || sim.runtime.lowercased().contains(query)
                || sim.udid.lowercased().contains(query)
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
        guard count > 0 else {
            selectedIndex = 0
            return
        }
        selectedIndex = (selectedIndex + delta + count) % count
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
        guard selectedIndex >= 0, selectedIndex < list.count else { return nil }
        return list[selectedIndex]
    }

    public func device(row: Int) -> SimulatorInfo? {
        rowToDevice[row]
    }

    public func render(cols: Int, rows: Int) -> Data {
        rowToDevice.removeAll(keepingCapacity: true)
        let usableRows = max(4, rows - 1)
        let boxWidth = min(max(36, cols - 4), 76)
        let startCol = max(1, (cols - boxWidth) / 2 + 1)

        var out = "\u{1B}[?2026h\u{1B}_Ga=d,d=A,q=2\u{1B}\\\u{1B}[2J"
        out += renderHeader(startCol: startCol, boxWidth: boxWidth)

        let listStartRow = 5
        let visibleCount = max(1, usableRows - listStartRow)
        out += renderBody(
            startCol: startCol,
            boxWidth: boxWidth,
            listStartRow: listStartRow,
            visibleCount: visibleCount
        )
        out += "\u{1B}[?2026l"
        return Data(out.utf8)
    }

    private func renderHeader(startCol: Int, boxWidth: Int) -> String {
        let headerBg = "\u{1B}[1;38;5;255;48;5;237m"
        let reset = "\u{1B}[0m"
        let title = pad(text: " Switch Simulator  (↑/↓ or tap · Enter select · Esc cancel)", width: boxWidth)
        let filterPrompt = filter.isEmpty
            ? " Filter: (type to search by name or iOS version…)"
            : " Filter: \(filter)_"
        return "\u{1B}[2;\(startCol)H\(headerBg)\(title)\(reset)"
            + "\u{1B}[3;\(startCol)H\u{1B}[38;5;222;48;5;235m\(pad(text: filterPrompt, width: boxWidth))\(reset)"
    }

    private func renderBody(startCol: Int, boxWidth: Int, listStartRow: Int, visibleCount: Int) -> String {
        let rowBg = "\u{1B}[38;5;252;48;5;234m"
        let selBg = "\u{1B}[1;38;5;232;48;5;43m"
        let dim = "\u{1B}[38;5;244;48;5;234m"
        let reset = "\u{1B}[0m"

        if isLoading {
            return "\u{1B}[\(listStartRow);\(startCol)H\(rowBg)\(pad(text: " Loading simulators via baguette list…", width: boxWidth))\(reset)"
        }

        let list = filteredDevices
        clampSelection()
        if list.isEmpty {
            return "\u{1B}[\(listStartRow);\(startCol)H\(dim)\(pad(text: " No matching simulators.", width: boxWidth))\(reset)"
        }

        adjustScrollOffset(listCount: list.count, visibleCount: visibleCount)

        var out = ""
        let endIdx = min(list.count, scrollOffset + visibleCount)
        for index in scrollOffset..<endIdx {
            let sim = list[index]
            let row = listStartRow + (index - scrollOffset)
            rowToDevice[row] = sim
            let line = formatRow(sim: sim, boxWidth: boxWidth)
            let style = index == selectedIndex ? selBg : (sim.isBooted ? rowBg : dim)
            out += "\u{1B}[\(row);\(startCol)H\(style)\(line)\(reset)"
        }
        return out
    }

    private func formatRow(sim: SimulatorInfo, boxWidth: Int) -> String {
        let marker = sim.isBooted ? "●" : "○"
        let currentTag = sim.udid == activeUDID ? " [current]" : ""
        let rightTag = sim.isBooted ? "Booted" : sim.state
        let leftText = " \(marker) \(sim.name)\(currentTag)  (\(sim.runtime))"
        if leftText.count + rightTag.count + 2 <= boxWidth {
            let gap = max(1, boxWidth - leftText.count - rightTag.count - 1)
            return leftText + String(repeating: " ", count: gap) + rightTag + " "
        }
        return pad(text: leftText, width: boxWidth)
    }

    private func adjustScrollOffset(listCount: Int, visibleCount: Int) {
        if selectedIndex < scrollOffset {
            scrollOffset = selectedIndex
        } else if selectedIndex >= scrollOffset + visibleCount {
            scrollOffset = selectedIndex - visibleCount + 1
        }
        scrollOffset = max(0, min(scrollOffset, max(0, listCount - visibleCount)))
    }

    private func clampSelection() {
        let count = filteredDevices.count
        if count == 0 {
            selectedIndex = 0
            scrollOffset = 0
        } else {
            selectedIndex = min(max(0, selectedIndex), count - 1)
        }
    }

    private func pad(text: String, width: Int) -> String {
        if text.count >= width {
            return String(text.prefix(max(0, width - 1))) + (width > 1 ? "…" : "")
        }
        return text + String(repeating: " ", count: width - text.count)
    }
}

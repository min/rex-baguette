import Foundation

public enum InputMode: Equatable {
    case touch, type
}

public enum ToolbarAction: Equatable {
    case pickDevice, home, appSwitcher, lock, rotate, toggleType, paste, zoomOut, zoomIn, zoomReset, quit
}

public struct ToolbarHitRegion: Equatable {
    public let startCol: Int // 1-based inclusive
    public let endCol: Int // 1-based inclusive
    public let action: ToolbarAction
}

public struct StatusBarState {
    public let cols: Int
    public let row: Int
    public let deviceName: String
    public let mode: InputMode
    public let fps: Double
    public let targetFPS: Int
    public let displayScale: Double
    public let statusMessage: String?
    public let showHelp: Bool

    public init(
        cols: Int,
        row: Int,
        deviceName: String,
        mode: InputMode,
        fps: Double,
        targetFPS: Int,
        displayScale: Double = 1.5,
        statusMessage: String? = nil,
        showHelp: Bool = false
    ) {
        self.cols = cols
        self.row = row
        self.deviceName = TerminalText.singleLine(text: deviceName)
        self.mode = mode
        self.fps = fps
        self.targetFPS = targetFPS
        self.displayScale = displayScale
        self.statusMessage = statusMessage.map(TerminalText.singleLine)
        self.showHelp = showHelp
    }
}

/// Renders a single-line HUD bar at the bottom of the Rex pane with live status and clickable buttons.
public final class StatusBarRenderer {
    public private(set) var hitRegions: [ToolbarHitRegion] = []

    private let barBg = "\u{1B}[48;5;235m"
    private let reset = "\u{1B}[0m"
    private let dim = "\u{1B}[38;5;245m"
    private let bright = "\u{1B}[1;38;5;255m"

    public init() {}

    public static func scaleText(scale: Double) -> String {
        scale > 0 ? String(format: "%gx", (scale * 100).rounded() / 100) : "Fit"
    }

    public func action(column: Int) -> ToolbarAction? {
        hitRegions.first { column >= $0.startCol && column <= $0.endCol }?.action
    }

    public func render(state: StatusBarState) -> Data {
        hitRegions.removeAll(keepingCapacity: true)
        guard state.cols >= 8 else { return Data() }
        if state.showHelp {
            let text = " Keys: d/^P=Device [/]=Zoom 0=Fit h=Home s=App l=Lock r=Rotate i=Type p=Paste f=FPS q=Quit (? close)"
            let clipped = String(text.prefix(state.cols))
            let pad = String(repeating: " ", count: max(0, state.cols - clipped.count))
            return Data("\u{1B}[\(state.row);1H\(barBg)\(bright)\(clipped)\(pad)\(reset)".utf8)
        }

        let buttons = buildButtons(cols: state.cols, mode: state.mode, displayScale: state.displayScale)
        var rightLen = 0
        var rightStyled = ""
        var relativeRegions: [ToolbarHitRegion] = []
        for (idx, btn) in buttons.enumerated() {
            if idx > 0 {
                rightLen += 1; rightStyled += " "
            }
            relativeRegions.append(ToolbarHitRegion(
                startCol: rightLen, endCol: rightLen + btn.label.count - 1, action: btn.action
            ))
            rightLen += btn.label.count
            rightStyled += "\u{1B}[38;5;252;48;5;238m\(btn.label)\(barBg)"
        }
        if !buttons.isEmpty {
            rightLen += 1; rightStyled += " "
        }

        let left = buildLeftSection(state: state, maxChars: max(0, state.cols - rightLen))
        let gap = max(0, state.cols - left.visibleCount - rightLen)
        let rightStart = left.visibleCount + gap + 1
        for region in relativeRegions {
            hitRegions.append(ToolbarHitRegion(
                startCol: rightStart + region.startCol, endCol: rightStart + region.endCol, action: region.action
            ))
        }
        let seq = "\u{1B}[\(state.row);1H\(barBg)\(left.styled)\(String(repeating: " ", count: gap))\(rightStyled)\(reset)"
        return Data(seq.utf8)
    }

    private func buildButtons(
        cols: Int,
        mode: InputMode,
        displayScale: Double
    ) -> [(label: String, action: ToolbarAction)] {
        if mode == .type {
            return [("[Esc:Touch]", .toggleType), ("[Paste]", .paste), ("[Home]", .home)]
        }
        guard cols >= 42 else { return [] }
        let zoom: [(String, ToolbarAction)] = [
            ("[-]", .zoomOut), ("[\(Self.scaleText(scale: displayScale))]", .zoomReset), ("[+]", .zoomIn),
        ]
        if cols >= 96 {
            return zoom + [
                ("[h:Home]", .home), ("[s:App]", .appSwitcher), ("[l:Lock]", .lock),
                ("[r:Rot]", .rotate), ("[i:Type]", .toggleType), ("[p:Paste]", .paste),
            ]
        }
        if cols >= 64 {
            return zoom + [("[Home]", .home), ("[App]", .appSwitcher), ("[Rot]", .rotate), ("[Type]", .toggleType)]
        }
        return zoom + [("[Home]", .home)]
    }

    private func buildLeftSection(state: StatusBarState, maxChars: Int) -> (visibleCount: Int, styled: String) {
        let badgePlain = state.mode == .touch ? " TOUCH " : " TYPE "
        let badgeColor = state.mode == .touch ? "43" : "214"
        guard maxChars >= badgePlain.count else {
            let clipped = String(badgePlain.prefix(maxChars))
            return (clipped.count, clipped)
        }
        var styled = "\u{1B}[1;38;5;232;48;5;\(badgeColor)m\(badgePlain)\(barBg)"
        let count = badgePlain.count
        let remaining = maxChars - count
        guard remaining > 0 else { return (count, styled) }

        let fpsText = state.fps > 0 ? String(format: "%.0ffps", state.fps) : "idle (\(state.targetFPS)fps)"
        let tail = state.statusMessage.flatMap { $0.isEmpty ? nil : " \($0)" } ?? " \(state.deviceName) ▾ · \(fpsText)"
        let clipped = tail.count <= remaining
            ? tail
            : (remaining > 1 ? String(tail.prefix(remaining - 1)) + "…" : String(tail.prefix(remaining)))

        if state.statusMessage == nil {
            let endCol = min(count + clipped.count, count + state.deviceName.count + 3)
            if endCol >= count + 1 {
                hitRegions.append(ToolbarHitRegion(startCol: count + 1, endCol: endCol, action: .pickDevice))
            }
            styled += "\(bright)\(clipped)\(dim)"
        } else {
            styled += "\u{1B}[38;5;222m\(clipped)\(barBg)"
        }
        return (count + clipped.count, styled)
    }
}

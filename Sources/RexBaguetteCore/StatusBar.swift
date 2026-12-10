import Foundation

public enum InputMode: Equatable {
    case touch
    case type
}

public enum ToolbarAction: Equatable {
    case pickDevice
    case home
    case appSwitcher
    case lock
    case rotate
    case toggleType
    case paste
    case zoomOut
    case zoomIn
    case zoomReset
    case quit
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
        self.deviceName = deviceName
        self.mode = mode
        self.fps = fps
        self.targetFPS = targetFPS
        self.displayScale = displayScale
        self.statusMessage = statusMessage
        self.showHelp = showHelp
    }
}

private struct ToolbarButton {
    let label: String
    let action: ToolbarAction
}

private struct ButtonSpan {
    let offsetFromRightStart: Int
    let length: Int
    let action: ToolbarAction
}

private struct RightToolbar {
    let plainLength: Int
    let styled: String
    let spans: [ButtonSpan]
}

/// Renders a single-line HUD bar at the bottom of the Rex pane with live status,
/// mode indicator, clickable device switcher, zoom controls, and hardware buttons.
public final class StatusBarRenderer {
    public private(set) var hitRegions: [ToolbarHitRegion] = []

    private let barBackground = "\u{1B}[48;5;235m"
    private let resetStyle = "\u{1B}[0m"
    private let dimStyle = "\u{1B}[38;5;245m"
    private let brightStyle = "\u{1B}[1;38;5;255m"

    public init() {}

    /// Label for a display scale: "Fit" for 0, otherwise the multiplier with at most two decimals
    /// and no trailing zeros ("1.25x", "1.5x", "2x").
    public static func scaleText(scale: Double) -> String {
        guard scale > 0 else { return "Fit" }
        var text = String(format: "%.2f", scale)
        while text.hasSuffix("0") {
            text.removeLast()
        }
        if text.hasSuffix(".") {
            text.removeLast()
        }
        return text + "x"
    }

    public func action(column: Int) -> ToolbarAction? {
        hitRegions.first { column >= $0.startCol && column <= $0.endCol }?.action
    }

    public func render(state: StatusBarState) -> Data {
        hitRegions.removeAll(keepingCapacity: true)
        guard state.cols >= 8 else { return Data() }

        if state.showHelp {
            return renderHelpLine(cols: state.cols, row: state.row)
        }

        let buttons = buildButtons(cols: state.cols, mode: state.mode, displayScale: state.displayScale)
        let rightBar = buildRightToolbar(buttons: buttons)
        let maxLeftChars = max(0, state.cols - rightBar.plainLength)
        let leftBar = buildLeftSection(state: state, maxChars: maxLeftChars)

        let gap = max(0, state.cols - leftBar.visibleCount - rightBar.plainLength)
        let rightStartCol = leftBar.visibleCount + gap + 1

        for span in rightBar.spans {
            let startCol = rightStartCol + span.offsetFromRightStart
            let endCol = startCol + span.length - 1
            hitRegions.append(ToolbarHitRegion(startCol: startCol, endCol: endCol, action: span.action))
        }

        let seq = "\u{1B}[\(state.row);1H\(barBackground)\(leftBar.styled)"
            + "\(String(repeating: " ", count: gap))\(rightBar.styled)\(resetStyle)"
        return Data(seq.utf8)
    }

    private func renderHelpLine(cols: Int, row: Int) -> Data {
        let helpText = " Keys: d/^P=Device [/]=Zoom 0=Fit h=Home s=App l=Lock r=Rotate i=Type p=Paste f=FPS q=Quit (? close)"
        let clipped = String(helpText.prefix(cols))
        let pad = String(repeating: " ", count: max(0, cols - clipped.count))
        let seq = "\u{1B}[\(row);1H\(barBackground)\(brightStyle)\(clipped)\(pad)\(resetStyle)"
        return Data(seq.utf8)
    }

    private func buildButtons(cols: Int, mode: InputMode, displayScale: Double) -> [ToolbarButton] {
        let scaleLabel = "[\(Self.scaleText(scale: displayScale))]"

        if mode == .type {
            return [
                ToolbarButton(label: "[Esc:Touch]", action: .toggleType),
                ToolbarButton(label: "[Paste]", action: .paste),
                ToolbarButton(label: "[Home]", action: .home),
            ]
        }
        if cols >= 96 {
            return [
                ToolbarButton(label: "[-]", action: .zoomOut),
                ToolbarButton(label: scaleLabel, action: .zoomReset),
                ToolbarButton(label: "[+]", action: .zoomIn),
                ToolbarButton(label: "[h:Home]", action: .home),
                ToolbarButton(label: "[s:App]", action: .appSwitcher),
                ToolbarButton(label: "[l:Lock]", action: .lock),
                ToolbarButton(label: "[r:Rot]", action: .rotate),
                ToolbarButton(label: "[i:Type]", action: .toggleType),
                ToolbarButton(label: "[p:Paste]", action: .paste),
            ]
        }
        if cols >= 64 {
            return [
                ToolbarButton(label: "[-]", action: .zoomOut),
                ToolbarButton(label: scaleLabel, action: .zoomReset),
                ToolbarButton(label: "[+]", action: .zoomIn),
                ToolbarButton(label: "[Home]", action: .home),
                ToolbarButton(label: "[App]", action: .appSwitcher),
                ToolbarButton(label: "[Rot]", action: .rotate),
                ToolbarButton(label: "[Type]", action: .toggleType),
            ]
        }
        if cols >= 42 {
            return [
                ToolbarButton(label: "[-]", action: .zoomOut),
                ToolbarButton(label: scaleLabel, action: .zoomReset),
                ToolbarButton(label: "[+]", action: .zoomIn),
                ToolbarButton(label: "[Home]", action: .home),
            ]
        }
        return []
    }

    private func buildRightToolbar(buttons: [ToolbarButton]) -> RightToolbar {
        guard !buttons.isEmpty else { return RightToolbar(plainLength: 0, styled: "", spans: []) }

        var plainLength = 0
        var styled = ""
        var spans: [ButtonSpan] = []

        for (index, button) in buttons.enumerated() {
            if index > 0 {
                plainLength += 1
                styled += " "
            }
            let startOffset = plainLength
            plainLength += button.label.count
            styled += "\u{1B}[38;5;252;48;5;238m\(button.label)\(barBackground)"
            spans.append(ButtonSpan(
                offsetFromRightStart: startOffset,
                length: button.label.count,
                action: button.action
            ))
        }

        plainLength += 1
        styled += " "
        return RightToolbar(plainLength: plainLength, styled: styled, spans: spans)
    }

    private func buildLeftSection(state: StatusBarState, maxChars: Int) -> (visibleCount: Int, styled: String) {
        let modeBadgePlain = state.mode == .touch ? " TOUCH " : " TYPE "
        let modeBadgeStyled = state.mode == .touch
            ? "\u{1B}[1;38;5;232;48;5;43m TOUCH \(barBackground)"
            : "\u{1B}[1;38;5;232;48;5;214m TYPE \(barBackground)"

        guard maxChars >= modeBadgePlain.count else {
            let clipped = String(modeBadgePlain.prefix(maxChars))
            return (clipped.count, clipped)
        }

        var styled = modeBadgeStyled
        var visibleCount = modeBadgePlain.count
        let remaining = maxChars - visibleCount
        guard remaining > 0 else { return (visibleCount, styled) }

        let fpsText = state.fps > 0 ? String(format: "%.0ffps", state.fps) : "idle (\(state.targetFPS)fps)"
        let infoTail = if let msg = state.statusMessage, !msg.isEmpty {
            " \(msg)"
        } else {
            " \(state.deviceName) ▾ · \(fpsText)"
        }

        let truncated = truncate(text: infoTail, maxLength: remaining)
        if state.statusMessage == nil {
            let deviceStartCol = visibleCount + 1
            let deviceEndCol = min(visibleCount + truncated.count, visibleCount + state.deviceName.count + 3)
            if deviceEndCol >= deviceStartCol {
                hitRegions.append(ToolbarHitRegion(startCol: deviceStartCol, endCol: deviceEndCol, action: .pickDevice))
            }
            styled += "\(brightStyle)\(truncated)\(dimStyle)"
        } else {
            styled += "\u{1B}[38;5;222m\(truncated)\(barBackground)"
        }
        visibleCount += truncated.count
        return (visibleCount, styled)
    }

    private func truncate(text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        guard maxLength > 1 else { return String(text.prefix(maxLength)) }
        return String(text.prefix(maxLength - 1)) + "…"
    }
}

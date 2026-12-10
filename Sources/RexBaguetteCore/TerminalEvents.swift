import Foundation

public struct KeyModifiers: OptionSet, Equatable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let shift = Self(rawValue: 1 << 0)
    public static let control = Self(rawValue: 1 << 1)
    public static let option = Self(rawValue: 1 << 2)
    public static let command = Self(rawValue: 1 << 3)

    public var baguetteNames: [String] {
        var names: [String] = []
        if contains(.shift) {
            names.append("shift")
        }
        if contains(.control) {
            names.append("control")
        }
        if contains(.option) {
            names.append("option")
        }
        if contains(.command) {
            names.append("command")
        }
        return names
    }
}

public enum MouseButton: Equatable {
    case left
    case middle
    case right
    case wheelUp
    case wheelDown
    case wheelLeft
    case wheelRight
    case none
}

public enum MousePhase: Equatable {
    case down
    case drag
    case released
    case scroll
}

public struct MouseEvent: Equatable {
    public let button: MouseButton
    public let phase: MousePhase
    public let x: Int
    public let y: Int
    public let modifiers: KeyModifiers

    public init(button: MouseButton, phase: MousePhase, x: Int, y: Int, modifiers: KeyModifiers) {
        self.button = button
        self.phase = phase
        self.x = x
        self.y = y
        self.modifiers = modifiers
    }
}

public enum TerminalKey: Equatable {
    case character(String)
    case ctrl(Character)
    case enter
    case backspace
    case tab
    case backtab
    case escape
    case delete
    case arrowUp
    case arrowDown
    case arrowLeft
    case arrowRight
    case home
    case end
    case pageUp
    case pageDown
}

public enum TerminalEvent: Equatable {
    case mouse(MouseEvent)
    case key(TerminalKey)
    case decrqmResponse(mode: Int, status: Int)
    case pixelSizeResponse(height: Int, width: Int)
}

public enum BaguetteKeyCommand: Equatable {
    case key(code: String, modifiers: [String])
    case type(text: String)
    case paste(text: String)
}

public enum BaguetteKeyMapper {
    private static let keyCodes: [TerminalKey: (code: String, modifiers: [String])] = [
        .enter: ("Enter", []),
        .backspace: ("Backspace", []),
        .tab: ("Tab", []),
        .backtab: ("Tab", ["shift"]),
        .escape: ("Escape", []),
        .delete: ("Delete", []),
        .arrowUp: ("ArrowUp", []),
        .arrowDown: ("ArrowDown", []),
        .arrowLeft: ("ArrowLeft", []),
        .arrowRight: ("ArrowRight", []),
        .home: ("Home", []),
        .end: ("End", []),
        .pageUp: ("PageUp", []),
        .pageDown: ("PageDown", []),
    ]

    /// Maps a TerminalKey into a Baguette wire command when in Type Mode.
    public static func command(key: TerminalKey) -> BaguetteKeyCommand? {
        if let mapped = keyCodes[key] {
            return .key(code: mapped.code, modifiers: mapped.modifiers)
        }
        switch key {
        case .ctrl(let char):
            let lower = String(char).lowercased()
            if let scalar = lower.unicodeScalars.first, scalar.value >= 97, scalar.value <= 122 {
                return .key(code: "Key" + lower.uppercased(), modifiers: ["command"])
            }
            return nil
        case .character(let text):
            let isPrintableASCII = text.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value <= 0x7E }
            return isPrintableASCII ? .type(text: text) : .paste(text: text)
        default:
            return nil
        }
    }
}

extension TerminalKey: Hashable {}

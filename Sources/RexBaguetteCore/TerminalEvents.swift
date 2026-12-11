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
}

public enum MouseButton: Equatable {
    case left, middle, right, wheelUp, wheelDown, wheelLeft, wheelRight, none
}

public enum MousePhase: Equatable {
    case down, drag, released, scroll
}

public struct MouseEvent: Equatable {
    public let button: MouseButton
    public let phase: MousePhase
    public let x: Int
    public let y: Int
    public let modifiers: KeyModifiers
}

public enum TerminalKey: Equatable, Hashable {
    case character(String), ctrl(Character)
    case enter, backspace, tab, backtab, escape, delete
    case arrowUp, arrowDown, arrowLeft, arrowRight, home, end, pageUp, pageDown
}

public enum TerminalEvent: Equatable {
    case mouse(MouseEvent)
    case key(TerminalKey)
    case paste(String)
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
        .enter: ("Enter", []), .backspace: ("Backspace", []), .tab: ("Tab", []), .backtab: ("Tab", ["shift"]),
        .escape: ("Escape", []), .delete: ("Delete", []), .arrowUp: ("ArrowUp", []), .arrowDown: ("ArrowDown", []),
        .arrowLeft: ("ArrowLeft", []), .arrowRight: ("ArrowRight", []),
        .home: ("Home", []), .end: ("End", []), .pageUp: ("PageUp", []), .pageDown: ("PageDown", []),
    ]

    public static func command(key: TerminalKey) -> BaguetteKeyCommand? {
        if let mapped = keyCodes[key] {
            return .key(code: mapped.code, modifiers: mapped.modifiers)
        }
        switch key {
        case .ctrl(let char):
            let lower = String(char).lowercased()
            guard let scalar = lower.unicodeScalars.first, (97...122).contains(scalar.value) else { return nil }
            return .key(code: "Key" + lower.uppercased(), modifiers: ["command"])
        case .character(let text):
            return text.unicodeScalars
                .allSatisfy { (0x20...0x7E).contains($0.value) } ? .type(text: text) : .paste(text: text)
        default: return nil
        }
    }
}

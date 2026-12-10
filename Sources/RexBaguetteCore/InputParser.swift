import Foundation

/// Stateful parser for raw terminal input bytes (UTF-8 keys, CSI/SS3 escapes, SGR mouse, DECRQM, CSI 14t).
public final class TerminalInputParser {
    private enum ParseStep {
        case needMore
        case parsed(TerminalEvent?)
    }

    private enum CSIResult {
        case incomplete
        case parsed(consumed: Int, event: TerminalEvent?)
    }

    private static let ss3Map: [UInt8: TerminalKey] = [
        0x41: .arrowUp,
        0x42: .arrowDown,
        0x43: .arrowRight,
        0x44: .arrowLeft,
        0x48: .home,
        0x46: .end,
    ]

    private static let csiFinalKeyMap: [UInt8: TerminalKey] = [
        0x41: .arrowUp,
        0x42: .arrowDown,
        0x43: .arrowRight,
        0x44: .arrowLeft,
        0x48: .home,
        0x46: .end,
        0x5A: .backtab,
    ]

    private static let tildeKeyMap: [Int: TerminalKey] = [
        1: .home,
        3: .delete,
        4: .end,
        5: .pageUp,
        6: .pageDown,
        7: .home,
        8: .end,
    ]

    /// Longest unterminated APC string that is buffered before it is thrown away.
    private static let maxStringSequenceLength = 4096

    private var buffer: [UInt8] = []

    public init() {}

    /// True when parsing is stalled on an escape that may never complete: a lone `ESC`, or an
    /// `ESC _` (APC) still waiting for its `ESC \` terminator.
    public var hasPendingEscape: Bool {
        guard buffer.first == 0x1B else { return false }
        return buffer.count == 1 || buffer[1] == 0x5F
    }

    public func feed(data: Data) -> [TerminalEvent] {
        buffer.append(contentsOf: data)
        return drain(flushBareEscape: false)
    }

    /// Call after a short timeout (~25ms) if `hasPendingEscape` is true. A lone `ESC` becomes an
    /// Escape keypress. An unterminated APC (e.g. Alt+`_` typed by hand) is discarded whole, so it
    /// can neither block later input nor be misread as keystrokes.
    public func flushPendingEscape() -> [TerminalEvent] {
        guard hasPendingEscape else { return [] }
        if buffer.count > 1 {
            buffer.removeAll(keepingCapacity: true)
            return []
        }
        return drain(flushBareEscape: true)
    }

    private func drain(flushBareEscape: Bool) -> [TerminalEvent] {
        var events: [TerminalEvent] = []

        while !buffer.isEmpty {
            let step = consumeNext(flushBareEscape: flushBareEscape)
            switch step {
            case .needMore:
                return events
            case .parsed(let event):
                if let event {
                    events.append(event)
                }
            }
        }

        return events
    }

    private func consumeNext(flushBareEscape: Bool) -> ParseStep {
        let lead = buffer[0]
        if lead == 0x1B {
            return consumeEscape(flushBareEscape: flushBareEscape)
        }
        if let controlKey = decodeControlByte(byte: lead) {
            buffer.removeFirst()
            return .parsed(.key(controlKey))
        }
        return consumeUTF8(lead: lead)
    }

    private func consumeEscape(flushBareEscape: Bool) -> ParseStep {
        if buffer.count == 1 {
            if flushBareEscape {
                buffer.removeFirst()
                return .parsed(.key(.escape))
            }
            return .needMore
        }

        let second = buffer[1]
        if second == 0x5B { // CSI: ESC [
            switch parseCSI() {
            case .incomplete:
                return .needMore
            case .parsed(let consumed, let event):
                buffer.removeFirst(consumed)
                return .parsed(event)
            }
        }
        if second == 0x4F { // SS3: ESC O
            guard buffer.count >= 3 else { return .needMore }
            let code = buffer[2]
            buffer.removeFirst(3)
            return .parsed(Self.ss3Map[code].map { .key($0) })
        }
        if second == 0x5F { // APC: ESC _ ... ESC \
            return consumeAPC()
        }
        if second == 0x1B {
            buffer.removeFirst()
            return .parsed(.key(.escape))
        }
        buffer.removeFirst(2)
        return .parsed(nil)
    }

    /// Skips an APC string. One that never terminates is dropped once it outgrows the limit
    /// (or when `flushPendingEscape` times it out) so it cannot swallow all later input.
    private func consumeAPC() -> ParseStep {
        guard let endIdx = findStringTerminator(start: 2) else {
            if buffer.count > Self.maxStringSequenceLength {
                buffer.removeAll(keepingCapacity: true)
                return .parsed(nil)
            }
            return .needMore
        }
        buffer.removeFirst(endIdx)
        return .parsed(nil)
    }

    private func decodeControlByte(byte: UInt8) -> TerminalKey? {
        if byte == 0x0D || byte == 0x0A {
            return .enter
        }
        if byte == 0x7F || byte == 0x08 {
            return .backspace
        }
        if byte == 0x09 {
            return .tab
        }
        if byte == 0x1D {
            return .ctrl("]")
        }
        if byte >= 0x01, byte <= 0x1A, let scalar = UnicodeScalar(UInt32(byte) + 96) {
            return .ctrl(Character(scalar))
        }
        return nil
    }

    private func consumeUTF8(lead: UInt8) -> ParseStep {
        let expectedLen = utf8ByteLength(lead: lead)
        guard buffer.count >= expectedLen else { return .needMore }
        let slice = Array(buffer[0..<expectedLen])
        buffer.removeFirst(expectedLen)
        if let str = String(bytes: slice, encoding: .utf8), !str.isEmpty {
            return .parsed(.key(.character(str)))
        }
        return .parsed(nil)
    }

    private func parseCSI() -> CSIResult {
        var index = 2
        while index < buffer.count {
            let byte = buffer[index]
            if byte >= 0x40, byte <= 0x7E {
                let paramStr = String(bytes: Array(buffer[2..<index]), encoding: .ascii) ?? ""
                return .parsed(consumed: index + 1, event: interpretCSI(params: paramStr, finalByte: byte))
            }
            index += 1
            if index > 64 {
                return .parsed(consumed: index, event: nil)
            }
        }
        return .incomplete
    }

    private func interpretCSI(params: String, finalByte: UInt8) -> TerminalEvent? {
        if params.hasPrefix("<"), finalByte == 0x4D || finalByte == 0x6D {
            return parseSGRMouse(params: params, isRelease: finalByte == 0x6D)
        }
        if params.hasPrefix("?"), params.hasSuffix("$"), finalByte == 0x79 {
            return parseDECRQM(params: params)
        }
        if finalByte == 0x74 {
            return parsePixelSize(params: params)
        }
        if let key = Self.csiFinalKeyMap[finalByte] {
            return .key(key)
        }
        if finalByte == 0x7E,
           let firstNum = params.split(separator: ";").first.flatMap({ Int($0) }),
           let key = Self.tildeKeyMap[firstNum] {
            return .key(key)
        }
        return nil
    }

    private func findStringTerminator(start: Int) -> Int? {
        var index = start
        while index + 1 < buffer.count {
            if buffer[index] == 0x1B, buffer[index + 1] == 0x5C {
                return index + 2
            }
            index += 1
        }
        return nil
    }

    private func utf8ByteLength(lead: UInt8) -> Int {
        if lead < 0x80 {
            return 1
        }
        if (lead & 0xE0) == 0xC0 {
            return 2
        }
        if (lead & 0xF0) == 0xE0 {
            return 3
        }
        if (lead & 0xF8) == 0xF0 {
            return 4
        }
        return 1
    }
}

// MARK: - CSI payload decoding

private extension TerminalInputParser {
    func parseSGRMouse(params: String, isRelease: Bool) -> TerminalEvent? {
        let parts = params.dropFirst().split(separator: ";")
        guard parts.count == 3,
              let code = Int(parts[0]),
              let coordX = Int(parts[1]),
              let coordY = Int(parts[2]) else {
            return nil
        }
        return .mouse(decodeSGRMouse(code: code, x: coordX, y: coordY, isRelease: isRelease))
    }

    func parseDECRQM(params: String) -> TerminalEvent? {
        let inner = params.dropFirst().dropLast()
        let parts = inner.split(separator: ";")
        guard parts.count == 2, let mode = Int(parts[0]), let status = Int(parts[1]) else {
            return nil
        }
        return .decrqmResponse(mode: mode, status: status)
    }

    func parsePixelSize(params: String) -> TerminalEvent? {
        let parts = params.split(separator: ";")
        guard parts.count == 3, parts[0] == "4",
              let height = Int(parts[1]),
              let width = Int(parts[2]) else {
            return nil
        }
        return .pixelSizeResponse(height: height, width: width)
    }

    func decodeSGRMouse(code: Int, x: Int, y: Int, isRelease: Bool) -> MouseEvent {
        var mods: KeyModifiers = []
        if (code & 4) != 0 {
            mods.insert(.shift)
        }
        if (code & 8) != 0 {
            mods.insert(.option)
        }
        if (code & 16) != 0 {
            mods.insert(.control)
        }

        let low = code & 3
        if (code & 64) != 0 {
            let wheelButtons: [MouseButton] = [.wheelUp, .wheelDown, .wheelLeft, .wheelRight]
            return MouseEvent(button: wheelButtons[low], phase: .scroll, x: x, y: y, modifiers: mods)
        }

        let buttons: [MouseButton] = [.left, .middle, .right, .none]
        let phase: MousePhase = isRelease ? .released : ((code & 32) != 0 ? .drag : .down)
        return MouseEvent(button: buttons[low], phase: phase, x: x, y: y, modifiers: mods)
    }
}

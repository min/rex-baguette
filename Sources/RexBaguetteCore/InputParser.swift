import Foundation

/// Stateful parser for raw terminal input bytes (UTF-8 keys, CSI/SS3 escapes, SGR mouse, DECRQM, CSI 14t).
public final class TerminalInputParser {
    private enum ParseStep { case needMore, parsed(TerminalEvent?) }

    private static let ss3Map: [UInt8: TerminalKey] = [
        0x41: .arrowUp, 0x42: .arrowDown, 0x43: .arrowRight, 0x44: .arrowLeft, 0x48: .home, 0x46: .end,
    ]
    private static let csiFinalKeyMap: [UInt8: TerminalKey] = [
        0x41: .arrowUp, 0x42: .arrowDown, 0x43: .arrowRight, 0x44: .arrowLeft, 0x48: .home, 0x46: .end, 0x5A: .backtab,
    ]
    private static let tildeKeyMap: [Int: TerminalKey] = [
        1: .home, 3: .delete, 4: .end, 5: .pageUp, 6: .pageDown, 7: .home, 8: .end,
    ]
    private static let maxStringSequenceLength = 4096

    private static let pasteEnd = Data("\u{1B}[201~".utf8)
    private static let pasteLimit = 1024 * 1024
    private var inPaste = false
    private var paste = Data()
    private var buffer: [UInt8] = []

    public init() {}

    public var hasPendingEscape: Bool {
        !inPaste && buffer.first == 0x1B && (buffer.count == 1 || buffer[1] == 0x5F)
    }

    public func feed(data: Data) -> [TerminalEvent] {
        buffer.append(contentsOf: data)
        return drain(flushBareEscape: false)
    }

    public func flushPendingEscape() -> [TerminalEvent] {
        guard hasPendingEscape else { return [] }
        if buffer.count > 1 {
            buffer.removeAll(keepingCapacity: true); return []
        }
        return drain(flushBareEscape: true)
    }

    private func drain(flushBareEscape: Bool) -> [TerminalEvent] {
        var events: [TerminalEvent] = []
        while !buffer.isEmpty {
            switch consumeNext(flushBareEscape: flushBareEscape) {
            case .needMore: return events
            case .parsed(let event): if let event {
                    events.append(event)
                }
            }
        }
        return events
    }

    private func consumeNext(flushBareEscape: Bool) -> ParseStep {
        if inPaste { return consumePaste() }
        let lead = buffer[0]
        if lead == 0x1B {
            return consumeEscape(flushBareEscape: flushBareEscape)
        }
        if let control = decodeControlByte(byte: lead) {
            buffer.removeFirst(); return .parsed(.key(control))
        }
        let len = lead < 0x80 ? 1 :
            ((lead & 0xE0) == 0xC0 ? 2 : ((lead & 0xF0) == 0xE0 ? 3 : ((lead & 0xF8) == 0xF0 ? 4 : 1)))
        guard buffer.count >= len else { return .needMore }
        let slice = Array(buffer[0..<len])
        buffer.removeFirst(len)
        guard let str = String(bytes: slice, encoding: .utf8), !str.isEmpty else { return .parsed(nil) }
        return .parsed(.key(.character(str)))
    }

    private func consumeEscape(flushBareEscape: Bool) -> ParseStep {
        guard buffer.count > 1 else {
            if flushBareEscape {
                buffer.removeFirst(); return .parsed(.key(.escape))
            }
            return .needMore
        }
        switch buffer[1] {
        case 0x5B:
            guard let (consumed, event) = parseCSI() else { return .needMore }
            buffer.removeFirst(consumed)
            return .parsed(event)
        case 0x4F:
            guard buffer.count >= 3 else { return .needMore }
            let code = buffer[2]
            buffer.removeFirst(3)
            return .parsed(Self.ss3Map[code].map { .key($0) })
        case 0x5F:
            return consumeAPC()
        case 0x1B:
            buffer.removeFirst()
            return .parsed(.key(.escape))
        default:
            buffer.removeFirst(2)
            return .parsed(nil)
        }
    }

    private func consumePaste() -> ParseStep {
        let end = Data(buffer).range(of: Self.pasteEnd)
        // Keep a possible partial terminator across reads, even when discarding oversized pastes.
        let count = end?.lowerBound ?? max(0, buffer.count - Self.pasteEnd.count + 1)
        if paste.count <= Self.pasteLimit {
            paste.append(contentsOf: buffer.prefix(min(count, Self.pasteLimit + 1 - paste.count)))
        }
        buffer.removeFirst(end?.upperBound ?? count)
        guard end != nil else { return .needMore }
        inPaste = false
        defer { paste = Data() }
        guard !paste.isEmpty, paste.count <= Self.pasteLimit,
              let text = String(data: paste, encoding: .utf8) else { return .parsed(nil) }
        return .parsed(.paste(text))
    }

    private func consumeAPC() -> ParseStep {
        var idx = 2
        while idx + 1 < buffer.count {
            if buffer[idx] == 0x1B, buffer[idx + 1] == 0x5C {
                buffer.removeFirst(idx + 2); return .parsed(nil)
            }
            idx += 1
        }
        if buffer.count > Self.maxStringSequenceLength {
            buffer.removeAll(keepingCapacity: true); return .parsed(nil)
        }
        return .needMore
    }

    private func decodeControlByte(byte: UInt8) -> TerminalKey? {
        switch byte {
        case 0x0D, 0x0A: .enter
        case 0x7F, 0x08: .backspace
        case 0x09: .tab
        case 0x1D: .ctrl("]")
        case 0x01...0x1A: UnicodeScalar(UInt32(byte) + 96).map { .ctrl(Character($0)) }
        default: nil
        }
    }

    private func parseCSI() -> (Int, TerminalEvent?)? {
        var idx = 2
        while idx < buffer.count {
            let byte = buffer[idx]
            if (0x40...0x7E).contains(byte) {
                let params = String(bytes: Array(buffer[2..<idx]), encoding: .ascii) ?? ""
                return (idx + 1, interpretCSI(params: params, finalByte: byte))
            }
            idx += 1
            if idx > 64 {
                return (idx, nil)
            }
        }
        return nil
    }

    private func interpretCSI(params: String, finalByte: UInt8) -> TerminalEvent? {
        if params == "200", finalByte == 0x7E {
            inPaste = true
            return nil
        }
        if params.hasPrefix("<"), finalByte == 0x4D || finalByte == 0x6D {
            return parseSGRMouse(params: params, isRelease: finalByte == 0x6D)
        }
        if params.hasPrefix("?"), params.hasSuffix("$"), finalByte == 0x79 {
            let parts = params.dropFirst().dropLast().split(separator: ";")
            guard parts.count == 2, let mode = Int(parts[0]), let status = Int(parts[1]) else { return nil }
            return .decrqmResponse(mode: mode, status: status)
        }
        if finalByte == 0x74 {
            let parts = params.split(separator: ";")
            guard parts.count == 3, parts[0] == "4", let height = Int(parts[1]),
                  let width = Int(parts[2]) else { return nil }
            return .pixelSizeResponse(height: height, width: width)
        }
        if let key = Self.csiFinalKeyMap[finalByte] {
            return .key(key)
        }
        if finalByte == 0x7E, let num = params.split(separator: ";").first.flatMap({ Int($0) }),
           let key = Self.tildeKeyMap[num] {
            return .key(key)
        }
        return nil
    }

    private func parseSGRMouse(params: String, isRelease: Bool) -> TerminalEvent? {
        let parts = params.dropFirst().split(separator: ";")
        guard parts.count == 3, let code = Int(parts[0]), let x = Int(parts[1]),
              let y = Int(parts[2]) else { return nil }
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
            let wheels: [MouseButton] = [.wheelUp, .wheelDown, .wheelLeft, .wheelRight]
            return .mouse(MouseEvent(button: wheels[low], phase: .scroll, x: x, y: y, modifiers: mods))
        }
        let buttons: [MouseButton] = [.left, .middle, .right, .none]
        let phase: MousePhase = isRelease ? .released : ((code & 32) != 0 ? .drag : .down)
        return .mouse(MouseEvent(button: buttons[low], phase: phase, x: x, y: y, modifiers: mods))
    }
}

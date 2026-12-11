import Foundation

/// Incremental parser for `baguette stream --format mjpeg` multipart/x-mixed-replace output.
public final class MJPEGParser {
    private var buffer = Data()
    private let boundary = Data("--frame".utf8)
    private let crlf2 = Data("\r\n\r\n".utf8)
    private let lf2 = Data("\n\n".utf8)
    private let soi = Data([0xFF, 0xD8])
    private let eoi = Data([0xFF, 0xD9])

    public init() {}

    public func append(chunk: Data) -> [Data] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        var frames: [Data] = []
        while let frame = extractNextFrame() {
            frames.append(frame)
        }
        if buffer.count > 16 * 1024 * 1024 {
            if let last = buffer.range(of: boundary, options: .backwards) {
                buffer.removeSubrange(buffer.startIndex..<last.lowerBound)
            } else {
                buffer.removeAll(keepingCapacity: true)
            }
        }
        return frames
    }

    private func extractNextFrame() -> Data? {
        guard let boundaryRange = buffer.range(of: boundary) else { return nil }
        if boundaryRange.lowerBound > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<boundaryRange.lowerBound)
        }
        let searchStart = buffer.index(buffer.startIndex, offsetBy: boundary.count)
        guard searchStart < buffer.endIndex,
              let headerEnd = buffer.range(of: crlf2, in: searchStart..<buffer.endIndex)
              ?? buffer.range(of: lf2, in: searchStart..<buffer.endIndex) else { return nil }

        let payloadStart = headerEnd.upperBound
        if let length = parseContentLength(headerData: buffer[searchStart..<headerEnd.lowerBound]) {
            guard length > 0 else { buffer.removeSubrange(buffer.startIndex..<payloadStart); return nil }
            guard buffer.distance(from: payloadStart, to: buffer.endIndex) >= length else { return nil }
            let end = buffer.index(payloadStart, offsetBy: length)
            let frame = Data(buffer[payloadStart..<end])
            buffer.removeSubrange(buffer.startIndex..<end)
            return frame
        }
        if let next = buffer.range(of: boundary, in: payloadStart..<buffer.endIndex) {
            var end = next.lowerBound
            if end >= buffer.index(payloadStart, offsetBy: 2) {
                let prev2 = buffer.index(end, offsetBy: -2)
                if buffer[prev2] == 0x0D, buffer[buffer.index(after: prev2)] == 0x0A {
                    end = prev2
                }
            }
            let frame = Data(buffer[payloadStart..<end])
            buffer.removeSubrange(buffer.startIndex..<next.lowerBound)
            return frame.starts(with: soi) ? frame : nil
        }
        if let start = buffer.range(of: soi, in: payloadStart..<buffer.endIndex),
           let end = buffer.range(of: eoi, in: start.upperBound..<buffer.endIndex) {
            let frame = Data(buffer[start.lowerBound..<end.upperBound])
            buffer.removeSubrange(buffer.startIndex..<end.upperBound)
            return frame
        }
        return nil
    }

    private func parseContentLength(headerData: Data) -> Int? {
        guard let text = String(data: headerData, encoding: .utf8) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("content-length:"),
               let val = Int(trimmed.dropFirst(15).trimmingCharacters(in: .whitespaces)), val >= 0 {
                return val
            }
        }
        return nil
    }
}

import Foundation

/// Incremental parser for `baguette stream --format mjpeg` multipart/x-mixed-replace output.
public final class MJPEGParser {
    private var buffer = Data()
    private let boundaryMarker = Data("--frame".utf8)
    private let headerEndCRLF = Data("\r\n\r\n".utf8)
    private let headerEndLF = Data("\n\n".utf8)
    private let jpegSOI = Data([0xFF, 0xD8])
    private let jpegEOI = Data([0xFF, 0xD9])

    public init() {}

    /// Appends raw bytes from `baguette stream` stdout and returns every complete JPEG frame found.
    public func append(chunk: Data) -> [Data] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)

        var frames: [Data] = []
        while let frame = extractNextFrame() {
            frames.append(frame)
        }

        // Prevent unbounded growth if garbage/corrupt stream data arrives.
        if buffer.count > 16 * 1024 * 1024 {
            if let lastBoundary = buffer.range(of: boundaryMarker, options: .backwards) {
                buffer.removeSubrange(buffer.startIndex..<lastBoundary.lowerBound)
            } else {
                buffer.removeAll(keepingCapacity: true)
            }
        }

        return frames
    }

    private func extractNextFrame() -> Data? {
        guard let boundaryRange = buffer.range(of: boundaryMarker) else {
            return nil
        }

        if boundaryRange.lowerBound > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<boundaryRange.lowerBound)
        }

        let searchStart = buffer.index(buffer.startIndex, offsetBy: boundaryMarker.count)
        guard searchStart < buffer.endIndex else { return nil }

        guard let headerEndRange = findHeaderEnd(searchStart: searchStart) else {
            return nil
        }

        let headerData = buffer[searchStart..<headerEndRange.lowerBound]
        let payloadStart = headerEndRange.upperBound

        if let contentLength = parseContentLength(headerData: headerData) {
            return extractFixedLengthFrame(payloadStart: payloadStart, contentLength: contentLength)
        }

        return extractDelimitedFrame(payloadStart: payloadStart)
    }

    private func findHeaderEnd(searchStart: Data.Index) -> Range<Data.Index>? {
        if let crlfRange = buffer.range(of: headerEndCRLF, in: searchStart..<buffer.endIndex) {
            return crlfRange
        }
        return buffer.range(of: headerEndLF, in: searchStart..<buffer.endIndex)
    }

    private func extractFixedLengthFrame(payloadStart: Data.Index, contentLength: Int) -> Data? {
        guard contentLength > 0 else {
            buffer.removeSubrange(buffer.startIndex..<payloadStart)
            return nil
        }
        let available = buffer.distance(from: payloadStart, to: buffer.endIndex)
        guard available >= contentLength else {
            return nil
        }
        let payloadEnd = buffer.index(payloadStart, offsetBy: contentLength)
        let frame = Data(buffer[payloadStart..<payloadEnd])
        buffer.removeSubrange(buffer.startIndex..<payloadEnd)
        return frame
    }

    private func extractDelimitedFrame(payloadStart: Data.Index) -> Data? {
        if let nextBoundary = buffer.range(of: boundaryMarker, in: payloadStart..<buffer.endIndex) {
            var payloadEnd = nextBoundary.lowerBound
            if payloadEnd >= buffer.index(payloadStart, offsetBy: 2) {
                let prev2 = buffer.index(payloadEnd, offsetBy: -2)
                if buffer[prev2] == 0x0D, buffer[buffer.index(after: prev2)] == 0x0A {
                    payloadEnd = prev2
                }
            }
            let frame = Data(buffer[payloadStart..<payloadEnd])
            buffer.removeSubrange(buffer.startIndex..<nextBoundary.lowerBound)
            return frame.starts(with: jpegSOI) ? frame : nil
        }

        if let soi = buffer.range(of: jpegSOI, in: payloadStart..<buffer.endIndex),
           let eoi = buffer.range(of: jpegEOI, in: soi.upperBound..<buffer.endIndex) {
            let frame = Data(buffer[soi.lowerBound..<eoi.upperBound])
            buffer.removeSubrange(buffer.startIndex..<eoi.upperBound)
            return frame
        }

        return nil
    }

    private func parseContentLength(headerData: Data) -> Int? {
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        for line in headerText.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("content-length:") {
                let valuePart = trimmed.dropFirst("content-length:".count)
                    .trimmingCharacters(in: .whitespaces)
                if let value = Int(valuePart), value >= 0 {
                    return value
                }
            }
        }
        return nil
    }
}

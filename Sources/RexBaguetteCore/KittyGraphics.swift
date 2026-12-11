import CoreGraphics
import Foundation
import ImageIO
import zlib

public enum KittyCodec: String {
    case zlib, raw, png
}

public struct DecodedFrameInfo {
    public let width: Int
    public let height: Int
    public let image: CGImage
}

/// Decodes JPEG frames from Baguette and encodes flicker-free Kitty Graphics Protocol sequences.
public final class KittyGraphicsEncoder {
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private var rgbaScratch: [UInt8] = []
    private var rgbScratch: [UInt8] = []
    private var zlibScratch: [UInt8] = []

    public init() {}

    public func decodeJPEG(data: Data) -> DecodedFrameInfo? {
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false, kCGImageSourceShouldAllowFloat: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, opts as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, opts as CFDictionary) else { return nil }
        return DecodedFrameInfo(width: image.width, height: image.height, image: image)
    }

    public func encodeFrame(
        image: CGImage,
        layout: ViewportLayout,
        codec: KittyCodec = .zlib,
        quantize: Bool = false,
        imageID: UInt32 = 1
    ) -> Data? {
        guard let (payload, formatParam) = buildPayload(
            image: image, width: layout.renderPixelWidth, height: layout.renderPixelHeight,
            codec: codec, quantize: quantize
        ) else { return nil }
        let b64 = payload.base64EncodedData()
        let total = b64.count
        var out = Data()
        out.reserveCapacity(total + (total / 4096 + 2) * 32 + 128)
        out.append(contentsOf: "\u{1B}[?2026h\u{1B}[\(layout.originRow);\(layout.originCol)H".utf8)
        var offset = 0
        var isFirst = true
        while offset < total || isFirst {
            let end = min(offset + 4096, total)
            let more = end < total ? 1 : 0
            let header = isFirst
                ? "\u{1B}_Ga=T,\(formatParam),c=\(layout.cellCols),r=\(layout.cellRows),i=\(imageID),p=1,C=1,q=2,m=\(more);"
                : "\u{1B}_Gm=\(more);"
            isFirst = false
            out.append(contentsOf: header.utf8)
            if offset < end {
                out.append(b64[offset..<end])
            }
            out.append(contentsOf: "\u{1B}\\".utf8)
            offset = end
        }
        out.append(contentsOf: "\u{1B}[?2026l".utf8)
        return out
    }

    public func compressZlibRFC1950(input: Data) -> Data? {
        let srcLen = uLong(input.count)
        let bound = Int(compressBound(srcLen))
        if zlibScratch.count < bound {
            zlibScratch = [UInt8](repeating: 0, count: bound)
        }
        var destLen = uLongf(bound)
        let status: Int32 = input.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: Bytef.self).baseAddress else { return Z_BUF_ERROR }
            return zlibScratch.withUnsafeMutableBufferPointer { dstBuf in
                guard let dstBase = dstBuf.baseAddress else { return Z_BUF_ERROR }
                return compress2(dstBase, &destLen, srcBase, srcLen, Z_BEST_SPEED)
            }
        }
        return status == Z_OK ? Data(bytes: zlibScratch, count: Int(destLen)) : nil
    }

    private func buildPayload(
        image: CGImage,
        width: Int,
        height: Int,
        codec: KittyCodec,
        quantize: Bool
    ) -> (Data, String)? {
        if codec == .png {
            guard let ctx = makeContext(data: nil, width: width, height: height, quality: .medium) else { return nil }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let data = NSMutableData()
            guard let scaled = ctx.makeImage(),
                  let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(dest, scaled, nil)
            return CGImageDestinationFinalize(dest) ? (data as Data, "f=100") : nil
        }
        guard let rgb = renderRGB24(image: image, width: width, height: height, quantize: codec == .zlib && quantize) else {
            return nil
        }
        if codec == .zlib, let compressed = compressZlibRFC1950(input: rgb), compressed.count < rgb.count {
            return (compressed, "f=24,o=z,s=\(width),v=\(height)")
        }
        return (rgb, "f=24,s=\(width),v=\(height)")
    }

    private func makeContext(
        data: UnsafeMutableRawPointer?,
        width: Int,
        height: Int,
        quality: CGInterpolationQuality
    ) -> CGContext? {
        guard let ctx = CGContext(
            data: data, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: colorSpace, bitmapInfo: Self.bitmapInfo
        ) else { return nil }
        ctx.interpolationQuality = quality
        return ctx
    }

    private func renderRGB24(image: CGImage, width: Int, height: Int, quantize: Bool) -> Data? {
        let pixels = width * height
        if rgbaScratch.count < pixels * 4 {
            rgbaScratch = [UInt8](repeating: 0, count: pixels * 4)
        }
        let drawn = rgbaScratch.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let ctx = makeContext(data: rawBuf.baseAddress, width: width, height: height, quality: .high) else {
                return false
            }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        if rgbScratch.count < pixels * 3 {
            rgbScratch = [UInt8](repeating: 0, count: pixels * 3)
        }
        let rbMask: UInt8 = quantize ? 0xF8 : 0xFF
        let gMask: UInt8 = quantize ? 0xFC : 0xFF
        rgbaScratch.withUnsafeBufferPointer { src in
            rgbScratch.withUnsafeMutableBufferPointer { dst in
                var srcIdx = 0
                var dstIdx = 0
                for _ in 0..<pixels {
                    dst[dstIdx] = src[srcIdx] & rbMask
                    dst[dstIdx + 1] = src[srcIdx + 1] & gMask
                    dst[dstIdx + 2] = src[srcIdx + 2] & rbMask
                    srcIdx += 4
                    dstIdx += 3
                }
            }
        }
        return Data(bytes: rgbScratch, count: pixels * 3)
    }
}

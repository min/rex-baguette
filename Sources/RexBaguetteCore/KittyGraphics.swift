import Accelerate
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
    private var previousRGB: Data?
    private var scaledScratch: [UInt8] = []
    private var zlibScratch: [UInt8] = []

    public init() {}

    public func decodeJPEG(data: Data, pixelLimit: Int? = nil) -> DecodedFrameInfo? {
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false, kCGImageSourceShouldAllowFloat: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, opts as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, opts as CFDictionary) else { return nil }
        // Preserve original geometry for gesture mapping while letting ImageIO downsample large JPEGs.
        if let pixelLimit, pixelLimit > 0, max(image.width, image.height) / 2 >= pixelLimit {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: pixelLimit,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return DecodedFrameInfo(width: image.width, height: image.height, image: thumbnail)
            }
        }
        return DecodedFrameInfo(width: image.width, height: image.height, image: image)
    }

    /// Reuse is valid only when the previous result was presented at the same placement.
    public func encodeFrame(
        image: CGImage,
        layout: ViewportLayout,
        codec: KittyCodec = .zlib,
        quantize: Bool = false,
        imageID: UInt32 = 1,
        bands: Bool = false,
        reuse: Bool = false
    ) -> Data? {
        let width = layout.renderPixelWidth
        let height = layout.renderPixelHeight
        var result = Data("\u{1B}[?2026h".utf8)
        if codec == .png {
            previousRGB = nil
            guard let png = renderPNG(image: image, width: width, height: height) else { return nil }
            appendPacket(out: &result, payload: png, format: "f=100", layout: layout, imageID: imageID)
            result.append(contentsOf: "\u{1B}[?2026l".utf8)
            return result
        }
        guard let rgb = renderRGB24(image: image, width: width, height: height, quantize: codec == .zlib && quantize) else {
            return nil
        }
        let prior = reuse ? previousRGB : nil
        previousRGB = rgb
        if prior == rgb { return Data() }

        // Each image owns complete terminal rows. Replacing it never depends on animation support.
        let count = bands ? min(8, layout.cellRows, max(1, height / 2)) : 1
        for index in 0..<count {
            let row = index * layout.cellRows / count
            let next = (index + 1) * layout.cellRows / count
            let top = row * height / layout.cellRows
            let bottom = next * height / layout.cellRows
            let range = (top * width * 3)..<(bottom * width * 3)
            if count > 1, let prior, prior.count == rgb.count, prior[range] == rgb[range] { continue }
            let pixels = rgb[range]
            let dimensions = "s=\(width),v=\(bottom - top)"
            let payload: Data
            let format: String
            if codec == .zlib, let compressed = compressZlibRFC1950(input: pixels), compressed.count < pixels.count {
                payload = compressed
                format = "f=24,o=z," + dimensions
            } else {
                payload = pixels
                format = "f=24," + dimensions
            }
            appendPacket(
                out: &result,
                payload: payload,
                format: format,
                layout: layout,
                imageID: imageID &+ UInt32(index),
                row: row,
                rows: next - row
            )
        }
        result.append(contentsOf: "\u{1B}[?2026l".utf8)
        return result
    }

    private func appendPacket(
        out: inout Data,
        payload: Data, format: String, layout: ViewportLayout, imageID: UInt32, row: Int = 0, rows: Int? = nil
    ) {
        let b64 = payload.base64EncodedData()
        let total = b64.count
        out.reserveCapacity(out.count + total + (total / 4096 + 2) * 32 + 128)
        out.append(contentsOf: "\u{1B}[\(layout.originRow + row);\(layout.originCol)H".utf8)
        var offset = 0
        var isFirst = true
        while offset < total || isFirst {
            let end = min(offset + 4096, total)
            let more = end < total ? 1 : 0
            let header = isFirst
                ? "\u{1B}_Ga=T,\(format),c=\(layout.cellCols),r=\(rows ?? layout.cellRows),i=\(imageID),p=1,C=1,q=2,m=\(more);"
                : "\u{1B}_Gm=\(more);"
            isFirst = false
            out.append(contentsOf: header.utf8)
            if offset < end {
                out.append(b64[offset..<end])
            }
            out.append(contentsOf: "\u{1B}\\".utf8)
            offset = end
        }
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

    private func renderPNG(image: CGImage, width: Int, height: Int) -> Data? {
        guard let ctx = makeContext(data: nil, width: width, height: height, quality: .medium) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        guard let scaled = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, scaled, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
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
        let resize = (width != image.width || height != image.height) && image.width <= 4096 && image.height <= 4096
        let sourceWidth = resize ? image.width : width
        let sourceHeight = resize ? image.height : height
        let bytes = sourceWidth * sourceHeight * 4
        if rgbaScratch.count < bytes { rgbaScratch = [UInt8](repeating: 0, count: bytes) }
        var rgb = Data(count: width * height * 3)
        let success = rgbaScratch.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = makeContext(
                data: raw.baseAddress,
                width: sourceWidth,
                height: sourceHeight,
                quality: .high
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight))
            var source = vImage_Buffer(
                data: raw.baseAddress,
                height: UInt(sourceHeight),
                width: UInt(sourceWidth),
                rowBytes: sourceWidth * 4
            )
            return rgb.withUnsafeMutableBytes { buffer -> Bool in
                var dest = vImage_Buffer(
                    data: buffer.baseAddress,
                    height: UInt(height),
                    width: UInt(width),
                    rowBytes: width * 3
                )
                if !resize { return vImageConvert_RGBA8888toRGB888(&source, &dest, 0) == kvImageNoError }
                if scaledScratch.count < width * height * 4 {
                    scaledScratch = [UInt8](repeating: 0, count: width * height * 4)
                }
                return scaledScratch.withUnsafeMutableBytes { scaled -> Bool in
                    var temp = vImage_Buffer(
                        data: scaled.baseAddress,
                        height: UInt(height),
                        width: UInt(width),
                        rowBytes: width * 4
                    )
                    return vImageScale_ARGB8888(&source, &temp, nil, 0) == kvImageNoError &&
                        vImageConvert_RGBA8888toRGB888(&temp, &dest, 0) == kvImageNoError
                }
            }
        }
        guard success else { return nil }
        if quantize { quantizeRGB(data: &rgb) }
        return rgb
    }

    private func quantizeRGB(data: inout Data) {
        data.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for index in stride(from: 0, to: bytes.count, by: 3) {
                bytes[index] &= 0xF8
                bytes[index + 1] &= 0xFC
                bytes[index + 2] &= 0xF8
            }
        }
    }
}

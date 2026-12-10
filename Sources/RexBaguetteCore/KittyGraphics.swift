import CoreGraphics
import Foundation
import ImageIO
import zlib

public enum KittyCodec: String {
    case zlib
    case raw
    case png
}

public struct KittyFramePlacement {
    public let originRow: Int
    public let originCol: Int
    public let cellCols: Int
    public let cellRows: Int
    public let imageID: UInt32
    public let placementID: UInt32
    public let chunkSize: Int

    public init(
        originRow: Int,
        originCol: Int,
        cellCols: Int,
        cellRows: Int,
        imageID: UInt32 = 1,
        placementID: UInt32 = 1,
        chunkSize: Int = 4096
    ) {
        self.originRow = originRow
        self.originCol = originCol
        self.cellCols = cellCols
        self.cellRows = cellRows
        self.imageID = imageID
        self.placementID = placementID
        self.chunkSize = chunkSize
    }
}

public struct DecodedFrameInfo {
    public let width: Int
    public let height: Int
    public let image: CGImage
}

/// Decodes JPEG frames from Baguette and encodes them into flicker-free Kitty Graphics Protocol
/// escape sequences (supported natively by Rex / libghostty).
public final class KittyGraphicsEncoder {
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private var rgbaScratch: [UInt8] = []
    private var rgbScratch: [UInt8] = []
    private var zlibScratch: [UInt8] = []

    public init() {}

    /// Decodes a JPEG frame using ImageIO.
    public func decodeJPEG(data: Data) -> DecodedFrameInfo? {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldAllowFloat: false,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return DecodedFrameInfo(width: cgImage.width, height: cgImage.height, image: cgImage)
    }

    /// Encodes a decoded CGImage into a synchronized Kitty Graphics Protocol escape sequence
    /// that atomically replaces image ID / placement ID at `(originRow, originCol)`.
    public func encodeFrame(
        image: CGImage,
        layout: ViewportLayout,
        codec: KittyCodec = .zlib,
        quantize: Bool = false,
        imageID: UInt32 = 1
    ) -> Data? {
        let targetW = layout.renderPixelWidth
        let targetH = layout.renderPixelHeight

        guard let (payload, formatParam) = buildPayload(
            image: image,
            width: targetW,
            height: targetH,
            codec: codec,
            quantize: quantize
        ) else {
            return nil
        }

        let placement = KittyFramePlacement(
            originRow: layout.originRow,
            originCol: layout.originCol,
            cellCols: layout.cellCols,
            cellRows: layout.cellRows,
            imageID: imageID
        )
        return Self.buildKittySequence(payload: payload, formatParam: formatParam, placement: placement)
    }

    /// Builds a chunked Kitty Graphics APC sequence wrapped in Synchronized Output (DEC 2026).
    public static func buildKittySequence(
        payload: Data,
        formatParam: String,
        placement: KittyFramePlacement
    ) -> Data {
        let b64 = payload.base64EncodedData()
        let total = b64.count
        let chunkSize = max(1, placement.chunkSize)

        var out = Data()
        out.reserveCapacity(total + (total / chunkSize + 2) * 32 + 128)
        out.append(contentsOf: "\u{1B}[?2026h\u{1B}[\(placement.originRow);\(placement.originCol)H".utf8)

        var offset = 0
        var isFirst = true

        while offset < total || isFirst {
            let end = min(offset + chunkSize, total)
            let moreFlag = end < total ? 1 : 0

            if isFirst {
                let header = "\u{1B}_Ga=T,\(formatParam),c=\(placement.cellCols),r=\(placement.cellRows),"
                    + "i=\(placement.imageID),p=\(placement.placementID),C=1,q=2,m=\(moreFlag);"
                out.append(contentsOf: header.utf8)
                isFirst = false
            } else {
                out.append(contentsOf: "\u{1B}_Gm=\(moreFlag);".utf8)
            }

            if offset < end {
                out.append(b64[offset..<end])
            }
            out.append(contentsOf: "\u{1B}\\".utf8)
            offset = end
        }

        out.append(contentsOf: "\u{1B}[?2026l".utf8)
        return out
    }

    public static func deleteAllImagesSequence() -> Data {
        Data("\u{1B}_Ga=d,d=A,q=2\u{1B}\\".utf8)
    }

    /// Standard RFC 1950 zlib compression at level 1 (Z_BEST_SPEED) for Kitty `o=z`.
    public func compressZlibRFC1950(input: Data) -> Data? {
        let srcLen = uLong(input.count)
        let bound = Int(compressBound(srcLen))
        if zlibScratch.count < bound {
            zlibScratch = [UInt8](repeating: 0, count: bound)
        }
        var destLen = uLongf(bound)
        let status: Int32 = input.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: Bytef.self).baseAddress else {
                return Z_BUF_ERROR
            }
            return zlibScratch.withUnsafeMutableBufferPointer { dstBuf in
                guard let dstBase = dstBuf.baseAddress else { return Z_BUF_ERROR }
                return compress2(dstBase, &destLen, srcBase, srcLen, Z_BEST_SPEED)
            }
        }
        guard status == Z_OK else { return nil }
        return Data(bytes: zlibScratch, count: Int(destLen))
    }

    private func buildPayload(
        image: CGImage,
        width: Int,
        height: Int,
        codec: KittyCodec,
        quantize: Bool
    ) -> (Data, String)? {
        switch codec {
        case .png:
            guard let scaled = renderScaledImage(image: image, width: width, height: height),
                  let pngData = encodePNG(image: scaled) else {
                return nil
            }
            return (pngData, "f=100")

        case .raw:
            guard let rgbData = renderRGB24(image: image, width: width, height: height, quantize: false) else {
                return nil
            }
            return (rgbData, "f=24,s=\(width),v=\(height)")

        case .zlib:
            guard let rgbData = renderRGB24(image: image, width: width, height: height, quantize: quantize) else {
                return nil
            }
            if let compressed = compressZlibRFC1950(input: rgbData), compressed.count < rgbData.count {
                return (compressed, "f=24,o=z,s=\(width),v=\(height)")
            }
            return (rgbData, "f=24,s=\(width),v=\(height)")
        }
    }

    private func renderRGB24(image: CGImage, width: Int, height: Int, quantize: Bool) -> Data? {
        let rgbaCount = width * height * 4
        if rgbaScratch.count < rgbaCount {
            rgbaScratch = [UInt8](repeating: 0, count: rgbaCount)
        }

        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        let drawn: Bool = rgbaScratch.withUnsafeMutableBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: ptr,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        let rgbCount = width * height * 3
        if rgbScratch.count < rgbCount {
            rgbScratch = [UInt8](repeating: 0, count: rgbCount)
        }

        compactRGBABuffer(pixelCount: width * height, quantize: quantize)
        return Data(bytes: rgbScratch, count: rgbCount)
    }

    private func compactRGBABuffer(pixelCount: Int, quantize: Bool) {
        rgbaScratch.withUnsafeBufferPointer { src in
            rgbScratch.withUnsafeMutableBufferPointer { dst in
                var srcIndex = 0
                var dstIndex = 0
                if quantize {
                    for _ in 0..<pixelCount {
                        dst[dstIndex] = src[srcIndex] & 0xF8
                        dst[dstIndex + 1] = src[srcIndex + 1] & 0xFC
                        dst[dstIndex + 2] = src[srcIndex + 2] & 0xF8
                        srcIndex += 4
                        dstIndex += 3
                    }
                } else {
                    for _ in 0..<pixelCount {
                        dst[dstIndex] = src[srcIndex]
                        dst[dstIndex + 1] = src[srcIndex + 1]
                        dst[dstIndex + 2] = src[srcIndex + 2]
                        srcIndex += 4
                        dstIndex += 3
                    }
                }
            }
        }
    }

    private func renderScaledImage(image: CGImage, width: Int, height: Int) -> CGImage? {
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private func encodePNG(image: CGImage) -> Data? {
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            "public.png" as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }
}

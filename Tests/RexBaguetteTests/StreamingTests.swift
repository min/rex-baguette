import CoreGraphics
import ImageIO
@testable import rex_baguette_stream
@testable import RexBaguetteCore
import XCTest

final class StreamingTests: XCTestCase {
    private let input = ViewportComputeInput(
        terminal: TerminalGeometry(cols: 32, rows: 33, pixelWidth: 128, pixelHeight: 132),
        frameWidth: 128, frameHeight: 128, deviceWidth: 128, deviceHeight: 128
    )

    private func context() throws -> CGContext {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 512,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        return context
    }

    func testBandReuseAndForcedRedraw() throws {
        let ctx = try context()
        let encoder = KittyGraphicsEncoder()
        let layout = ViewportLayout.compute(input: input)
        func packets(reuse: Bool) throws -> String {
            let encoded = try XCTUnwrap(encoder.encodeFrame(
                image: XCTUnwrap(ctx.makeImage()), layout: layout, bands: true, reuse: reuse
            ))
            return try XCTUnwrap(String(data: encoded, encoding: .utf8))
        }
        let initial = try packets(reuse: false)
        XCTAssertEqual(initial.components(separatedBy: "_Ga=T").count, 9)
        XCTAssertTrue(try packets(reuse: true).isEmpty)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 3, y: 2, width: 5, height: 5))
        let change = try packets(reuse: true)
        XCTAssertEqual(change.components(separatedBy: "_Ga=T").count, 2)
        XCTAssertTrue(change.contains("i=8,p=1"))
        XCTAssertEqual(try packets(reuse: false).components(separatedBy: "_Ga=T").count, 9)
    }

    func testReducedResolutionPreservesPlacementAndRGB() throws {
        let normal = ViewportLayout.compute(input: input)
        let half = ViewportLayout.compute(input: input, resolution: 0.5)
        XCTAssertEqual(half.renderPixelWidth * 2, normal.renderPixelWidth)
        XCTAssertEqual(half.mapPixel(x: 56, y: 23), normal.mapPixel(x: 56, y: 23))
        let image = try XCTUnwrap(context().makeImage())
        let data = try XCTUnwrap(KittyGraphicsEncoder().encodeFrame(image: image, layout: half, codec: .raw))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("f=24,s=64,v=64"))
        XCTAssertTrue(text.contains(";/wAA"))
    }

    func testReducedJPEGKeepsNativeDimensions() throws {
        let jpeg = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil))
        try CGImageDestinationAddImage(dest, XCTUnwrap(context().makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let decoded = try XCTUnwrap(KittyGraphicsEncoder().decodeJPEG(data: jpeg as Data, pixelLimit: 32))
        XCTAssertEqual(decoded.width, 128)
        XCTAssertEqual(decoded.image.width, 32)
    }

    func testPacingUsesHysteresisAndRecovers() {
        var pacing = FramePacing()
        for _ in 0..<4 {
            XCTAssertFalse(pacing.observe(seconds: 0.15, target: 30))
        }
        XCTAssertEqual(pacing.fps(target: 30), 30)
        for _ in 0..<11 {
            _ = pacing.observe(seconds: 0.15, target: 30)
        }
        XCTAssertEqual(pacing.resolution, 0.5)
        XCTAssertEqual(pacing.fps(target: 1), 1)
        for _ in 0..<90 {
            _ = pacing.observe(seconds: 0.001, target: 30)
        }
        XCTAssertEqual(pacing.resolution, 1)
        XCTAssertEqual(pacing.fps(target: 30), 30)
    }

    func testFrameQueuePrefersNewestDeviceAndKeepsRedraw() {
        let app = StreamApp(config: CLIConfig())
        app.renderQueue.sync {
            app.enqueueFrame(jpeg: Data([1]), generation: 0)
            app.enqueueFrame(jpeg: Data([2]), generation: 1)
            app.enqueueFrame(jpeg: Data([3]), generation: 0)
            app.enqueueFrame(jpeg: Data([4]), generation: 1, redraw: true)
            XCTAssertEqual(app.pendingJPEG, Data([2]))
            XCTAssertEqual(app.pendingGeneration, 1)
        }
    }

    func testBlockedWriterCanShutDown() {
        let pipe = Pipe()
        let output = TerminalOutput(descriptor: pipe.fileHandleForWriting.fileDescriptor)
        output.start()
        let flags = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_GETFL)
        XCTAssertNotEqual(flags & O_NONBLOCK, 0)
        output.submit(data: Data(repeating: 1, count: 512 * 1024))
        var ready = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        XCTAssertEqual(poll(&ready, 1, 1000), 1)
        let finished = expectation(description: "writer exits under backpressure")
        DispatchQueue.global().async {
            output.finish(reset: Data())
            finished.fulfill()
        }
        wait(for: [finished], timeout: 2)
    }
}

import CoreGraphics
@testable import RexBaguetteCore
import XCTest

final class RexBaguetteTests: XCTestCase {
    // MARK: - MJPEGParser

    func testMJPEGParserExtractsFramesAcrossChunks() {
        let parser = MJPEGParser()
        let frame1 = Data([0xFF, 0xD8, 0x01, 0x02, 0x03, 0xFF, 0xD9])
        let frame2 = Data([0xFF, 0xD8, 0xAA, 0xBB, 0xCC, 0xDD, 0xFF, 0xD9])

        let preamble = "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=frame\r\n\r\n"
        func partHeader(length: Int) -> String {
            "--frame\r\nContent-Type: image/jpeg\r\nContent-Length: \(length)\r\n\r\n"
        }

        var stream = Data()
        stream.append(contentsOf: preamble.utf8)
        stream.append(contentsOf: partHeader(length: frame1.count).utf8)
        stream.append(frame1)
        stream.append(contentsOf: "\r\n".utf8)
        stream.append(contentsOf: partHeader(length: frame2.count).utf8)
        stream.append(frame2)
        stream.append(contentsOf: "\r\n".utf8)

        var collected: [Data] = []
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 11, stream.count)
            collected.append(contentsOf: parser.append(chunk: stream[offset..<end]))
            offset = end
        }

        XCTAssertEqual(collected.count, 2)
        XCTAssertEqual(collected[0], frame1)
        XCTAssertEqual(collected[1], frame2)
    }

    // MARK: - ViewportLayout

    func testViewportLayoutPortraitCenteringAndMapping() throws {
        let term = TerminalGeometry(cols: 100, rows: 40, pixelWidth: 900, pixelHeight: 720)
        let layout = ViewportLayout.compute(input: ViewportComputeInput(
            terminal: term,
            frameWidth: 603,
            frameHeight: 1311,
            deviceWidth: 402,
            deviceHeight: 874
        ))

        XCTAssertEqual(layout.cellRows, 39)
        XCTAssertTrue(layout.cellCols >= 34 && layout.cellCols <= 38)
        XCTAssertTrue(layout.originCol > 1)
        XCTAssertEqual(layout.originRow, 1)

        let midCol = layout.originCol + layout.cellCols / 2
        let midRow = layout.originRow + layout.cellRows / 2
        let point = try XCTUnwrap(layout.mapCell(col: midCol, row: midRow))
        XCTAssertEqual(point.width, 402)
        XCTAssertEqual(point.height, 874)
        XCTAssertEqual(point.x, 201, accuracy: 15)
        XCTAssertEqual(point.y, 437, accuracy: 20)
        XCTAssertNil(point.edge)

        XCTAssertNil(layout.mapCell(col: 1, row: 1, clampToImage: false))
        let clamped = try XCTUnwrap(layout.mapCell(col: 1, row: 1, clampToImage: true))
        XCTAssertEqual(clamped.x, 0)

        let bottom = layout.mapCell(col: midCol, row: layout.originRow + layout.cellRows - 1)
        XCTAssertEqual(bottom?.edge, "bottom")
    }

    func testViewportLayoutPixelMappingAndLandscapeFlip() throws {
        let term = TerminalGeometry(cols: 100, rows: 40, pixelWidth: 1000, pixelHeight: 800)
        let layout = ViewportLayout.compute(input: ViewportComputeInput(
            terminal: term,
            frameWidth: 1311,
            frameHeight: 603,
            deviceWidth: 402,
            deviceHeight: 874
        ))

        XCTAssertEqual(layout.deviceWidth, 874)
        XCTAssertEqual(layout.deviceHeight, 402)

        let centerPxX = Int((layout.imagePixelX + layout.imagePixelWidth / 2.0).rounded()) + 1
        let centerPxY = Int((layout.imagePixelY + layout.imagePixelHeight / 2.0).rounded()) + 1
        let point = try XCTUnwrap(layout.mapPixel(x: centerPxX, y: centerPxY))
        XCTAssertEqual(point.x, 437, accuracy: 5)
        XCTAssertEqual(point.y, 201, accuracy: 5)
    }

    func testViewportLayoutCapsDisplaySizeAt1Point5x() {
        let term = TerminalGeometry(cols: 210, rows: 105, pixelWidth: 2940, pixelHeight: 2940)
        let layout = ViewportLayout.compute(input: ViewportComputeInput(
            terminal: term,
            frameWidth: 604,
            frameHeight: 1312,
            deviceWidth: 402,
            deviceHeight: 874,
            maxRenderDimension: 720,
            maxDisplayScale: 1.5
        ))

        XCTAssertEqual(layout.cellCols, 43)
        XCTAssertEqual(layout.cellRows, 47)
        XCTAssertTrue(layout.originCol > 70)
        XCTAssertTrue(layout.originRow > 20)
    }

    // MARK: - KittyGraphicsEncoder

    func testKittyGraphicsZlibCompressionAndChunking() throws {
        let encoder = KittyGraphicsEncoder()
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: 16,
            height: 16,
            bitsPerComponent: 8,
            bytesPerRow: 16 * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let cgImage = try XCTUnwrap(ctx.makeImage())

        let term = TerminalGeometry(cols: 40, rows: 20, pixelWidth: 400, pixelHeight: 400)
        let layout = ViewportLayout.compute(input: ViewportComputeInput(
            terminal: term,
            frameWidth: 16,
            frameHeight: 16,
            deviceWidth: 400,
            deviceHeight: 400
        ))

        let encoded = try XCTUnwrap(encoder.encodeFrame(image: cgImage, layout: layout, codec: .zlib))
        let str = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertTrue(str.hasPrefix("\u{1B}[?2026h"))
        XCTAssertTrue(str.contains("\u{1B}_Ga=T,f=24,o=z,s=16,v=16,"))
        XCTAssertTrue(str.contains("i=1,p=1,C=1,q=2,m=0;"))
        XCTAssertTrue(str.hasSuffix("\u{1B}[?2026l"))
    }

    // MARK: - TerminalInputParser

    func testInputParserSGRMouseAndDECRQM() {
        let parser = TerminalInputParser()
        let seq = "\u{1B}[<0;25;10M\u{1B}[<32;26;12M\u{1B}[<0;26;12m\u{1B}[<65;26;12M\u{1B}[?1016;2$y"
        let events = parser.feed(data: Data(seq.utf8))

        XCTAssertEqual(events.count, 5)
        XCTAssertEqual(events[0], .mouse(MouseEvent(button: .left, phase: .down, x: 25, y: 10, modifiers: [])))
        XCTAssertEqual(events[1], .mouse(MouseEvent(button: .left, phase: .drag, x: 26, y: 12, modifiers: [])))
        XCTAssertEqual(events[2], .mouse(MouseEvent(button: .left, phase: .released, x: 26, y: 12, modifiers: [])))
        XCTAssertEqual(events[3], .mouse(MouseEvent(button: .wheelDown, phase: .scroll, x: 26, y: 12, modifiers: [])))
        XCTAssertEqual(events[4], .decrqmResponse(mode: 1016, status: 2))
    }

    func testInputParserKeysAndBaguetteMapping() {
        let parser = TerminalInputParser()
        let seq = "a\u{1B}[A\r\u{7F}é"
        let events = parser.feed(data: Data(seq.utf8))

        XCTAssertEqual(events, [
            .key(.character("a")),
            .key(.arrowUp),
            .key(.enter),
            .key(.backspace),
            .key(.character("é")),
        ])

        XCTAssertEqual(BaguetteKeyMapper.command(key: .character("a")), .type(text: "a"))
        XCTAssertEqual(BaguetteKeyMapper.command(key: .arrowUp), .key(code: "ArrowUp", modifiers: []))
        XCTAssertEqual(BaguetteKeyMapper.command(key: .enter), .key(code: "Enter", modifiers: []))
        XCTAssertEqual(BaguetteKeyMapper.command(key: .character("é")), .paste(text: "é"))
    }

    // MARK: - StatusBarRenderer

    func testStatusBarHitTesting() throws {
        let bar = StatusBarRenderer()
        _ = bar.render(state: StatusBarState(
            cols: 110,
            row: 30,
            deviceName: "iPhone 17 Pro",
            mode: .touch,
            fps: 30,
            targetFPS: 30,
            displayScale: 1.5
        ))

        XCTAssertFalse(bar.hitRegions.isEmpty)
        let homeRegion = try XCTUnwrap(bar.hitRegions.first { $0.action == .home })
        XCTAssertEqual(bar.action(column: homeRegion.startCol), .home)
        XCTAssertNotNil(bar.hitRegions.first { $0.action == .pickDevice })
        XCTAssertNotNil(bar.hitRegions.first { $0.action == .zoomOut })
        XCTAssertNotNil(bar.hitRegions.first { $0.action == .zoomReset })
        XCTAssertNotNil(bar.hitRegions.first { $0.action == .zoomIn })
        XCTAssertNil(bar.action(column: 1))
    }

    // MARK: - SessionStore & DevicePickerOverlay

    func testSessionStorePersistenceAndJSONParsing() {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("rex-baguette-test-\(UUID().uuidString)/sessions.json")
        defer { try? FileManager.default.removeItem(at: tmp.deletingLastPathComponent()) }

        let store = SessionStore(fileURL: tmp)
        XCTAssertNil(store.binding(sessionID: "session:abc"))

        store.save(sessionID: "session:abc", udid: "UDID-1", name: "my-ios-app")
        let loaded = store.binding(sessionID: "session:abc")
        XCTAssertEqual(loaded, SessionBinding(udid: "UDID-1", name: "my-ios-app"))

        let json = """
        [baguette] stray warning line
        {"running":[{"udid":"U1","name":"iPhone 17 Pro","runtime":"iOS 26.5","state":"Booted"}],
         "available":[{"udid":"U2","name":"my-ios-app","runtime":"iOS 26.5","state":"Shutdown"},
                      {"udid":"U1","name":"iPhone 17 Pro","runtime":"iOS 26.5","state":"Booted"}]}
        """
        let list = SessionStore.parseSimulatorListJSON(data: Data(json.utf8))
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].udid, "U1")
        XCTAssertTrue(list[0].isBooted)
        XCTAssertEqual(list[1].udid, "U2")
        XCTAssertFalse(list[1].isBooted)
    }

    func testDevicePickerFilteringAndHitTesting() {
        let picker = DevicePickerOverlay()
        picker.open(currentUDID: "U1")
        picker.setDevices(devices: [
            SimulatorInfo(udid: "U1", name: "iPhone 17 Pro", runtime: "iOS 26.5", state: "Booted", isBooted: true),
            SimulatorInfo(udid: "U2", name: "my-ios-app", runtime: "iOS 26.5", state: "Shutdown", isBooted: false),
            SimulatorInfo(
                udid: "U3",
                name: "feature-checkout",
                runtime: "iOS 27.0",
                state: "Shutdown",
                isBooted: false
            ),
        ])

        _ = picker.render(cols: 90, rows: 30)
        XCTAssertEqual(picker.device(row: 5)?.udid, "U1")
        XCTAssertEqual(picker.device(row: 6)?.udid, "U2")

        picker.appendFilter(text: "checkout")
        XCTAssertEqual(picker.filteredDevices.count, 1)
        XCTAssertEqual(picker.selectedDevice()?.udid, "U3")

        _ = picker.render(cols: 90, rows: 30)
        XCTAssertEqual(picker.device(row: 5)?.udid, "U3")
    }
}

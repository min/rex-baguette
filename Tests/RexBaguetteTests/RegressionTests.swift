@testable import RexBaguetteCore
import XCTest

final class RegressionTests: XCTestCase {
    // MARK: - TerminalInputParser

    func testInputParserConsumesTerminatedAPC() {
        let parser = TerminalInputParser()
        let events = parser.feed(data: Data("\u{1B}_Gi=1;OK\u{1B}\\a".utf8))
        XCTAssertEqual(events, [.key(.character("a"))])
        XCTAssertFalse(parser.hasPendingEscape)
    }

    func testInputParserUnterminatedAPCIsFlushedInsteadOfBlockingInput() {
        let parser = TerminalInputParser()
        // Alt+`_` arrives as a bare APC introducer with no terminator.
        XCTAssertEqual(parser.feed(data: Data("\u{1B}_".utf8)), [])
        XCTAssertTrue(parser.hasPendingEscape)
        XCTAssertEqual(parser.flushPendingEscape(), [])
        XCTAssertFalse(parser.hasPendingEscape)
        XCTAssertEqual(parser.feed(data: Data("q".utf8)), [.key(.character("q"))])
    }

    func testInputParserDropsOversizedUnterminatedAPC() {
        let parser = TerminalInputParser()
        var junk = Data("\u{1B}_".utf8)
        junk.append(Data(repeating: 0x78, count: 5000))
        XCTAssertEqual(parser.feed(data: junk), [])
        XCTAssertFalse(parser.hasPendingEscape)
        XCTAssertEqual(parser.feed(data: Data("q".utf8)), [.key(.character("q"))])
    }

    func testInputParserStillFlushesBareEscape() {
        let parser = TerminalInputParser()
        XCTAssertEqual(parser.feed(data: Data([0x1B])), [])
        XCTAssertTrue(parser.hasPendingEscape)
        XCTAssertEqual(parser.flushPendingEscape(), [.key(.escape)])
    }

    // MARK: - StatusBarRenderer

    func testScaleTextKeepsQuarterSteps() {
        XCTAssertEqual(StatusBarRenderer.scaleText(scale: 0), "Fit")
        XCTAssertEqual(StatusBarRenderer.scaleText(scale: 0.5), "0.5x")
        XCTAssertEqual(StatusBarRenderer.scaleText(scale: 1.0), "1x")
        XCTAssertEqual(StatusBarRenderer.scaleText(scale: 1.25), "1.25x")
        XCTAssertEqual(StatusBarRenderer.scaleText(scale: 1.5), "1.5x")
        XCTAssertEqual(StatusBarRenderer.scaleText(scale: 1.75), "1.75x")
        XCTAssertEqual(StatusBarRenderer.scaleText(scale: 3.0), "3x")
    }

    // MARK: - SimulatorDimensions

    func testEstimatedDimensionsDistinguishPhonesFromTablets() {
        // iPhone 17 Pro: 1206x2622 native at 3x, streamed at half size.
        XCTAssertEqual(
            SimulatorDimensions.estimated(frameWidth: 603, frameHeight: 1311, streamScale: 2),
            SimulatorDimensions(width: 402, height: 874)
        )
        // Same device streamed at native size after zooming past 1.5x.
        XCTAssertEqual(
            SimulatorDimensions.estimated(frameWidth: 1206, frameHeight: 2622, streamScale: 1),
            SimulatorDimensions(width: 402, height: 874)
        )
        // iPad Pro 13": 2048x2732 native at 2x, despite the long side exceeding 1800 px.
        XCTAssertEqual(
            SimulatorDimensions.estimated(frameWidth: 1024, frameHeight: 1366, streamScale: 2),
            SimulatorDimensions(width: 1024, height: 1366)
        )
        // iPhone SE: 750x1334 native at 2x, in landscape.
        XCTAssertEqual(
            SimulatorDimensions.estimated(frameWidth: 667, frameHeight: 375, streamScale: 2),
            SimulatorDimensions(width: 667, height: 375)
        )
    }

    // MARK: - BaguetteBridge

    func testStdinPipeReportsBrokenPipeInsteadOfRaisingSIGPIPE() throws {
        let pipe = BaguetteBridge.makeStdinPipe()
        try pipe.fileHandleForReading.close()
        // Without F_SETNOSIGPIPE this write would kill the test process with SIGPIPE.
        XCTAssertThrowsError(try pipe.fileHandleForWriting.write(contentsOf: Data("{}\n".utf8)))
    }

    func testStoppedBridgeNeverSpawnsStream() throws {
        let bridge = BaguetteBridge(baguettePath: "/bin/sleep", udid: "30")
        bridge.stop()
        XCTAssertTrue(bridge.isStopped)
        try bridge.startStream(fps: 30, quality: 0.85, scale: 2)
        XCTAssertNil(bridge.streamProcess)
        XCTAssertNil(bridge.streamStdin)
    }

    func testStreamCommandsAreSkippedOnceStreamProcessHasExited() throws {
        // `/usr/bin/true` stands in for a `baguette stream` that exits straight away.
        let bridge = BaguetteBridge(baguettePath: "/usr/bin/true", udid: "TEST")
        defer { bridge.stop() }
        try bridge.startStream(fps: 30, quality: 0.85, scale: 2)

        let deadline = Date().addingTimeInterval(5)
        while bridge.streamProcess?.isRunning == true, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertEqual(bridge.streamProcess?.isRunning, false)

        bridge.setFPS(fps: 60)
        bridge.setScale(scale: 1)
        bridge.requestSnapshot()
        bridge.streamQueue.sync {}
    }

    func testSyncCommandTimesOutInsteadOfHanging() {
        let bridge = BaguetteBridge(baguettePath: "/bin/sleep", udid: "TEST")
        let started = Date()
        let result = bridge.runCommandSyncBinary(args: ["30"], timeout: 0.3)
        XCTAssertEqual(result.exitCode, -1)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(String(bytes: result.stderr, encoding: .utf8)?.contains("timed out"), true)
    }

    func testSyncCommandCollectsOutput() {
        let bridge = BaguetteBridge(baguettePath: "/bin/echo", udid: "TEST")
        let result = bridge.runCommandSync(args: ["hello"], timeout: 5)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout, "hello\n")
    }
}

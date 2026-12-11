@testable import rex_baguette_stream
@testable import RexBaguetteCore
import XCTest

final class TerminalSafetyTests: XCTestCase {
    func testBracketedPasteAcrossEverySplit() {
        let text = "pqi🥖\n\u{03}\u{1B}[A"
        let bytes = Data("\u{1B}[200~\(text)\u{1B}[201~h".utf8)
        for split in 0...bytes.count {
            let parser = TerminalInputParser()
            let first = parser.feed(data: bytes.prefix(split))
            let second = parser.feed(data: bytes.suffix(bytes.count - split))
            XCTAssertEqual(first + second, [.paste(text), .key(.character("h"))])
        }
    }

    func testOversizedPasteStaysInPasteModeUntilTerminator() {
        let parser = TerminalInputParser()
        XCTAssertTrue(parser.feed(data: Data("\u{1B}[200~".utf8)).isEmpty)
        XCTAssertTrue(parser.feed(data: Data(repeating: 112, count: 1024 * 1024 + 1)).isEmpty)
        XCTAssertTrue(parser.feed(data: Data("qpi\u{1B}".utf8)).isEmpty)
        XCTAssertFalse(parser.hasPendingEscape)
        XCTAssertEqual(parser.feed(data: Data("[201~h".utf8)), [.key(.character("h"))])
    }

    func testPasteCannotTriggerShortcutsInTouchMode() {
        let app = StreamApp(config: CLIConfig())
        app.handleEvent(event: .paste("ip"))
        XCTAssertEqual(app.inputMode, .touch)
        XCTAssertNil(app.statusMessage)
    }

    func testClipboardResultAfterSwitchIsDropped() {
        let app = StreamApp(config: CLIConfig())
        app.bridgeGeneration += 1
        app.completeClipboardPaste(text: "private", generation: 0)
        app.renderQueue.sync {
            XCTAssertNil(app.statusMessage)
            XCTAssertNil(app.bridge.inputProcess)
        }
    }

    func testTerminalTextPreservesUnicodeAndIsolatesTitleFields() {
        let name = "🥖\u{07}\u{1B}\u{9B}\r\n;state=idle"
        let title = TerminalText.streamingTitle(name: name)
        XCTAssertEqual(title.filter { $0 == "\u{1B}" }.count, 2)
        XCTAssertEqual(title.filter { $0 == "\u{07}" }.count, 2)
        XCTAssertTrue(title.hasSuffix("🥖     ；state=idle\u{07}"))
    }

    func testPickerAndStatusStripControlCharacters() throws {
        let unsafe = "a\u{07}\u{1B}[2J"
        let picker = DevicePickerOverlay()
        picker.open(currentUDID: "id")
        picker.setDevices(devices: [
            SimulatorInfo(udid: "id", name: unsafe, runtime: unsafe, state: unsafe, isBooted: false),
        ])
        let output = try XCTUnwrap(String(data: picker.render(cols: 100, rows: 30), encoding: .utf8))
        XCTAssertFalse(output.contains("\u{07}"))
        XCTAssertTrue(output.contains("a  [2J"))
        let state = StatusBarState(
            cols: 100, row: 30, deviceName: unsafe, mode: .touch, fps: 30, targetFPS: 30, statusMessage: unsafe
        )
        XCTAssertEqual(state.deviceName, "a  [2J")
        XCTAssertEqual(state.statusMessage, "a  [2J")
    }
}

import AppKit
import XCTest
@testable import ChromecastRemoteBridge

final class VoiceOverlayTests: XCTestCase {
    @MainActor func testIndicatorStaysVisibleFromPreparationThroughDeliveryWithoutTakingFocus() throws {
        let app = NSApplication.shared
        let existing = Set(app.windows.map(ObjectIdentifier.init))
        var screen = NSRect(x: -90_000, y: 0, width: 1280, height: 800)
        let overlay = RemoteVoiceOverlayController { screen }
        defer { overlay.hideImmediately() }
        overlay.showPreparing()
        let panel = try XCTUnwrap(app.windows.compactMap { $0 as? NSPanel }.first { !existing.contains(ObjectIdentifier($0)) })
        XCTAssertEqual(panel.frame.midX, screen.midX, accuracy: 1)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllApplications))
        XCTAssertEqual(overlay.model.state.progressLabel, "准备听写")

        overlay.showRecording()
        XCTAssertFalse(overlay.model.showsPreview)
        overlay.updateLevels(Array(repeating: 0.2, count: 960))
        XCTAssertGreaterThan(try XCTUnwrap(overlay.model.levels.last), 0)
        overlay.updateTranscript("今天", stablePrefix: "")
        XCTAssertTrue(overlay.model.showsPreview)
        screen.origin.x -= screen.width
        overlay.updateTranscript("今天下雨", stablePrefix: "今天")
        XCTAssertEqual(panel.frame.midX, screen.midX, accuracy: 1)
        overlay.showFinalizing()
        XCTAssertEqual(overlay.model.state.progressLabel, "正在识别")
        XCTAssertEqual(overlay.model.transcript, "今天下雨")
        overlay.showWriting("今天下雨。")
        overlay.updateTranscript("过期预览", stablePrefix: "")
        XCTAssertEqual(overlay.model.state.progressLabel, "正在输入")
        XCTAssertEqual(overlay.model.stablePrefix, "今天下雨。")
        XCTAssertEqual(overlay.model.transcript, "今天下雨。")
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
        overlay.showCompleted("今天下雨。")
        XCTAssertEqual(overlay.model.state, .completed("今天下雨。"))
    }

    @MainActor func testShortUtteranceAndNewRecordingDoNotLoseTheirIndicator() async throws {
        _ = NSApplication.shared
        let overlay = RemoteVoiceOverlayController { NSRect(x: -95_000, y: 0, width: 1000, height: 800) }
        defer { overlay.hideImmediately() }
        overlay.showRecording()
        overlay.showFinalizing()
        overlay.showWriting("好")
        XCTAssertTrue(overlay.model.showsPreview)
        overlay.showCompleted("好")
        overlay.showPreparing()
        overlay.showRecording()
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(overlay.model.state, .recording)
        XCTAssertFalse(overlay.model.showsPreview)
        overlay.hideImmediately()
        overlay.updateTranscript("已取消的一句", stablePrefix: "")
        XCTAssertEqual(overlay.model.state, .hidden)
        XCTAssertTrue(overlay.model.transcript.isEmpty)
    }
}

import AppKit
import Carbon
import IOKit.hid
import XCTest
@testable import ChromecastRemoteBridge

final class BridgeInputTests: XCTestCase {
    func testOnlySupportedBluetoothHardwareMatches() {
        let matches = ChromecastRemote.hidMatches
        XCTAssertEqual(Set(matches.compactMap { $0[kIOHIDTransportKey] as? String }), ["Bluetooth", "BluetoothLowEnergy"])
        for match in matches {
            XCTAssertEqual(match[kIOHIDVendorIDKey] as? Int, 0x18D1)
            XCTAssertEqual(match[kIOHIDProductIDKey] as? Int, 0x9450)
        }
        XCTAssertTrue(ChromecastRemote.matchesPnP(Data([2, 0xD1, 0x18, 0x50, 0x94, 0, 1])))
        XCTAssertFalse(ChromecastRemote.matchesPnP(Data([2, 0xD1, 0x18, 0x51, 0x94, 0, 1])))
        XCTAssertFalse(ChromecastRemote.matchesPnP(Data([0, 0xD1, 0x18, 0x50, 0x94, 0, 1])))
        XCTAssertFalse(ChromecastRemote.matchesPnP(Data()))
        XCTAssertTrue(ChromecastRemote.matchesName(" Chromecast Remote "))
        XCTAssertFalse(ChromecastRemote.matchesName("Other Remote"))
    }

    func testDisconnectedAndForeignReportsCannotStartOrReleaseAKey() {
        let monitor = RemoteKeyMonitor()
        var presses: [UInt16] = [], releases: [UInt16] = []
        monitor.onUsageReceived = { code, _ in presses.append(code) }
        monitor.onUsageReleased = { releases.append($0) }
        let down = Data([0x42, 0]), up = Data([0, 0])
        XCTAssertEqual(monitor.state, .disconnected)
        monitor.deviceAdded(1, result: kIOReturnSuccess)
        monitor.receive(down, reportID: 2, from: 2)
        monitor.receive(down, reportID: 1, from: 1)
        monitor.receive(Data([3]) + down, reportID: 2, from: 1)
        XCTAssertTrue(presses.isEmpty)
        monitor.receive(Data([2]) + down, reportID: 2, from: 1)
        monitor.deviceAdded(2, result: kIOReturnSuccess)
        monitor.receive(up, reportID: 2, from: 2)
        XCTAssertTrue(releases.isEmpty)
        monitor.deviceRemoved(1)
        XCTAssertEqual(releases, [0x42])
        monitor.receive(down, reportID: 2, from: 1)
        monitor.receive(down, reportID: 2, from: 2)
        monitor.receive(up, reportID: 2, from: 2)
        monitor.deviceRemoved(2)
        XCTAssertEqual(presses, [0x42, 0x42])
        XCTAssertEqual(releases, [0x42, 0x42])
        XCTAssertEqual(monitor.state, .disconnected)
    }

    func testPermissionFailureAndVoiceOnlyAreNotFullConnection() {
        let monitor = RemoteKeyMonitor()
        let model = BridgeViewModel()
        monitor.onStatusChanged = { model.keyState = $0 }
        XCTAssertEqual(model.connectionText, "遥控器未连接")
        monitor.deviceAdded(1, result: kIOReturnNotPermitted)
        XCTAssertEqual(monitor.state, .needsPermission)
        monitor.deviceRemoved(1)
        model.voiceConnected = true
        XCTAssertEqual(model.connectionText, "语音已连接")
        monitor.deviceAdded(2, result: kIOReturnSuccess)
        XCTAssertEqual(model.connectionText, "遥控器已连接")
        model.voiceConnected = false
        XCTAssertEqual(model.connectionText, "按键已连接")
    }

    func testReplacementUsesLiveCandidatesAndSkipsFailedAttempts() {
        let previous = UUID(), replacement = UUID()
        let live = [(previous, "Chromecast Remote"), (replacement, "Chromecast Voice Remote")]
        XCTAssertEqual(ChromecastRemote.nextCandidate([live[1]], excluding: []), replacement)
        XCTAssertEqual(ChromecastRemote.nextCandidate(live, excluding: [previous]), replacement)
        XCTAssertNil(ChromecastRemote.nextCandidate([], excluding: [previous]))
    }

    func testMissingAccessibilityFieldStillAllowsPasteOnlyWhileTargetIsCurrent() throws {
        try XCTSkipIf(IsSecureEventInputEnabled(), "Secure input disables dictation")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["10"]
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }

        var frontmost: pid_t? = process.processIdentifier
        let target = try XCTUnwrap(DictationTarget.capture { frontmost })
        XCTAssertNil(target.focusedField())
        XCTAssertTrue(target.acceptsKeyboardInput)
        frontmost = nil
        XCTAssertFalse(target.acceptsKeyboardInput)
    }

    func testUnicodeInputPreservesLongTextAndSurrogatePairs() throws {
        let input = String(repeating: "语", count: 19) + "🎙️中文 👩🏽‍💻\n第二行" + String(repeating: "字", count: 42)
        let events = try XCTUnwrap(SystemEventPoster.unicodeEvents(for: input))
        var result = ""
        for (index, event) in events.enumerated() {
            XCTAssertEqual(event.type, index.isMultiple(of: 2) ? .keyDown : .keyUp)
            var units = [UniChar](repeating: 0, count: 20), length = 0
            event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
            let part = String(decoding: units.prefix(length), as: UTF16.self)
            XCTAssertFalse(part.contains("�"))
            if index.isMultiple(of: 2) { result += part }
        }
        XCTAssertEqual(result, input)
    }

    func testRecognitionRequestRequiresLocalAudioProcessing() {
        XCTAssertTrue(RemoteVoiceDictationManager.makeOnDeviceRequest().requiresOnDeviceRecognition)
        XCTAssertEqual(RemoteVoiceDictationManager.makeOnDeviceRequest().contextualStrings, [])
        let request = RemoteVoiceDictationManager.makeOnDeviceRequest(terms: ["飞书", "Visual Studio Code"])
        XCTAssertTrue(request.requiresOnDeviceRecognition)
        XCTAssertEqual(request.contextualStrings, ["飞书", "Visual Studio Code"])
    }

    func testIgnoredOrPartialWritesCannotReportSuccess() {
        let before = DictationTarget.Position(location: 0, length: 0, count: 0)
        XCTAssertFalse(DictationTarget.confirms("听写", before: before, after: before) { _ in
            XCTFail("The control did not change"); return "听写"
        })
        let partial = DictationTarget.Position(location: 1, length: 0, count: 1)
        XCTAssertFalse(DictationTarget.confirms("听写", before: before, after: partial) { _ in "听" })
        let full = DictationTarget.Position(location: 2, length: 0, count: 2)
        XCTAssertFalse(DictationTarget.confirms("听写", before: before, after: full) { _ in "同音" })
        XCTAssertFalse(DictationTarget.confirms("听写", before: before, after: full) { _ in nil })
    }

    func testWebPlaceholderAndSelectionCheckOnlyTheInsertedRange() {
        let text = "听写🎙️", size = text.utf16.count
        let placeholder = DictationTarget.Position(location: 1, length: 0, count: 1, emptyParagraph: true)
        let end = DictationTarget.Position(location: size, length: 0, count: size)
        XCTAssertTrue(DictationTarget.confirms(text, before: placeholder, after: end) { range in
            XCTAssertEqual(range.location, 0); XCTAssertEqual(range.length, size); return text
        })
        let selection = DictationTarget.Position(location: 3, length: size, count: size + 7)
        let replaced = DictationTarget.Position(location: 3 + size, length: 0, count: size + 7)
        XCTAssertTrue(DictationTarget.confirms(text, before: selection, after: replaced) { range in
            XCTAssertEqual(range.location, 3); XCTAssertEqual(range.length, size); return text
        })
        let one = DictationTarget.Position(location: 1, length: 0, count: 1)
        XCTAssertTrue(DictationTarget.confirms("好", before: placeholder, after: one) { _ in "好" })
        XCTAssertFalse(DictationTarget.confirms("好", before: one, after: one) { _ in "好" })
        let hintLength = "和 Codex 一起工作".utf16.count
        let hint = DictationTarget.Position(location: hintLength, length: 0, count: hintLength, emptyParagraph: true)
        XCTAssertTrue(DictationTarget.confirms(text, before: hint, after: end) { range in
            XCTAssertEqual(range.location, 0); XCTAssertEqual(range.length, size); return text
        })
        let sameSize = String(repeating: "字", count: hintLength)
        XCTAssertTrue(DictationTarget.confirms(sameSize, before: hint, after: hint, changedDuringInput: true) { _ in sameSize })
    }

    func testMovingTheCaretOverExistingIdenticalTextCannotConfirmDelivery() {
        let before = DictationTarget.Position(location: 0, length: 0, count: 2)
        let moved = DictationTarget.Position(location: 2, length: 0, count: 2)
        XCTAssertFalse(DictationTarget.confirms("听写", before: before, after: moved) { _ in "听写" })
    }

    func testEditorRollbackResetsTheConfirmationInterval() {
        var confirmation = DictationTarget.Confirmation()
        let start = ContinuousClock.now
        XCTAssertFalse(confirmation.observe(true, at: start))
        XCTAssertFalse(confirmation.observe(false, at: start + .milliseconds(145)))
        XCTAssertFalse(confirmation.observe(true, at: start + .milliseconds(180)))
        XCTAssertFalse(confirmation.observe(true, at: start + .milliseconds(300)))
        XCTAssertTrue(confirmation.observe(true, at: start + .milliseconds(410)))
    }
}

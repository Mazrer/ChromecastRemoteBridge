import AppKit
import XCTest
@testable import ChromecastRemoteBridge

final class DictationPasteboardTests: XCTestCase {
    private var board: NSPasteboard!

    override func setUp() {
        super.setUp()
        board = NSPasteboard.withUniqueName()
        board.clearContents()
    }

    override func tearDown() {
        board.releaseGlobally()
        super.tearDown()
    }

    func testRestoresEveryRepresentationOfEveryItem() throws {
        let binary = NSPasteboard.PasteboardType("org.example.fixture.bytes")
        let first = NSPasteboardItem(), second = NSPasteboardItem()
        first.setString("原文字", forType: .string)
        first.setData(Data([0, 255, 23]), forType: binary)
        second.setString("file:///fixture.txt", forType: .fileURL)
        XCTAssertTrue(board.writeObjects([first, second]))
        let transfer = try XCTUnwrap(DictationPasteboard.prepare("甲🎙️\n乙", on: board))
        XCTAssertTrue(transfer.ownsContents)
        XCTAssertFalse(transfer.wasRead)
        XCTAssertEqual(board.string(forType: .string), "甲🎙️\n乙")
        XCTAssertTrue(transfer.wasRead)
        transfer.restore()
        let restored = try XCTUnwrap(board.pasteboardItems)
        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(restored[0].string(forType: .string), "原文字")
        XCTAssertEqual(restored[0].data(forType: binary), Data([0, 255, 23]))
        XCTAssertEqual(restored[1].string(forType: .fileURL), "file:///fixture.txt")
    }

    func testNewCopyWinsEvenWhenItHasTheSameText() throws {
        let transfer = try XCTUnwrap(DictationPasteboard.prepare("同文", on: board))
        board.clearContents()
        board.setString("同文", forType: .string)
        let userCopy = board.changeCount
        transfer.restore()
        XCTAssertFalse(transfer.ownsContents)
        XCTAssertEqual(board.changeCount, userCopy)
        XCTAssertEqual(board.string(forType: .string), "同文")
    }

    func testEmptyClipboardIsRestoredAndProtectedTypesAreNeverReplaced() throws {
        let transfer = try XCTUnwrap(DictationPasteboard.prepare("测试", on: board))
        transfer.restore()
        XCTAssertEqual(board.pasteboardItems?.count, 0)
        for name in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.apple.pasteboard.promised-file-url"] {
            board.clearContents()
            board.setData(Data(), forType: .init(name))
            let generation = board.changeCount
            XCTAssertNil(DictationPasteboard.prepare("测试", on: board))
            XCTAssertEqual(board.changeCount, generation)
        }
    }
}

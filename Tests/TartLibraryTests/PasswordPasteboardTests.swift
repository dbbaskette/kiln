import AppKit
import XCTest
@testable import TartLibrary

final class PasswordPasteboardTests: XCTestCase {
    private var board: NSPasteboard!

    override func setUp() { board = NSPasteboard(name: NSPasteboard.Name("tart-library-test-\(UUID().uuidString)")) }
    override func tearDown() { board.releaseGlobally() }

    func testCopiedPasswordIsConcealedFromClipboardHistoryAndClearsLater() {
        var delay: TimeInterval?
        var clear: (() -> Void)?
        PasswordPasteboard.copy("fixture pass", to: board) { delay = $0; clear = $1 }

        XCTAssertEqual(board.string(forType: .string), "fixture pass")
        XCTAssertTrue(board.types?.contains(PasswordPasteboard.concealedType) == true)
        XCTAssertTrue(board.types?.contains(PasswordPasteboard.transientType) == true)
        XCTAssertEqual(delay, PasswordPasteboard.clearAfter)

        clear?()
        XCTAssertNil(board.string(forType: .string))
    }

    func testClearingLeavesAnythingCopiedAfterThePasswordAlone() {
        var clear: (() -> Void)?
        PasswordPasteboard.copy("fixture pass", to: board) { clear = $1 }
        board.clearContents()
        board.setString("something the user copied next", forType: .string)

        clear?()
        XCTAssertEqual(board.string(forType: .string), "something the user copied next")
    }
}

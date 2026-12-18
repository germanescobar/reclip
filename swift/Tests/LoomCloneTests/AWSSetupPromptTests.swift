import AppKit
import XCTest
@testable import LoomClone

final class AWSSetupPromptTests: XCTestCase {
    @MainActor
    func testRepeatedCopiesReplaceClipboardWithOnlyTheStaticPrompt() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        for _ in 0..<2 {
            board.clearContents()
            XCTAssertTrue(board.setString("previous contents", forType: .html))
            XCTAssertTrue(AWSSetupPrompt.copy(to: board))
            XCTAssertEqual(board.pasteboardItems?.count, 1)
            XCTAssertEqual(board.pasteboardItems?.first?.types, [.string])
            XCTAssertEqual(board.string(forType: .string), AWSSetupPrompt.text)
        }
    }

    func testPromptDescribesUploaderScopeAndCredentialBoundaries() {
        let prompt = AWSSetupPrompt.text
        XCTAssertTrue(prompt.contains("s3:PutObject on arn:aws:s3:::<bucket>/recordings/*"))
        XCTAssertTrue(prompt.contains("Never ask me to share credentials in chat"))
        XCTAssertTrue(prompt.contains("enter credentials only in Reclip"))
        XCTAssertTrue(prompt.contains("Public Base URL (optional, Settings only)"))
        XCTAssertTrue(prompt.contains("/recordings/<filename>"))
    }
}

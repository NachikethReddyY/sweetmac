import AppKit
import XCTest
@testable import Sweetmac

final class InteractionTests: XCTestCase {
  func testPrivatePreviews() {
    for text in ["sk-proj-example123456789", "API_KEY=example", "4111 1111 1111 1111",
                 "+91 98765 43210", "(415) 555-0123", "ABCD-EFGH-IJKL-MNOP", "A1B2C3D4E5F6",
                 "Code 472821", "let API_KEY = \"sk-proj-example123456789\"", "Your OTP is 673520", "012345", "https://example.org/?token=secret",
                 "GitHub ghp_123456789abcdef", "4242-4242-4242-4242"] {
      XCTAssertEqual(PreviewPrivacy.classify(text), .hidden, text)
    }
    for text in ["Meet me at 4:30 PM", "https://sweetmac.vercel.app/", "Dinner tonight",
                 "Code Snippets", "Code review", "Code Snippets\nClipboard", "code-for-sample",
                 "func refreshClipboardHistoryIfNeeded() {}", "Review the pull request", "Project notes and links"] {
      XCTAssertEqual(PreviewPrivacy.classify(text), .visible, text)
    }
  }

  func testImagePreviewWaitsForOCR() {
    var clip = Clip(payload: .image(Data()), source: "Test", icon: nil)
    XCTAssertEqual(PreviewPrivacy.classify(clip), .checking)
    clip.index = ImageIndex(text: "Card 4111 1111 1111 1111")
    XCTAssertEqual(PreviewPrivacy.classify(clip), .hidden)
    clip.index = ImageIndex(ocrFailed: true)
    XCTAssertEqual(PreviewPrivacy.classify(clip), .hidden)
    clip.index = ImageIndex(text: "Hello")
    XCTAssertEqual(PreviewPrivacy.classify(clip), .visible)
  }

  @MainActor func testFileDragAndFrame() {
    let files = ["one file.txt", "two.png"].map { URL(fileURLWithPath: "/tmp/" + $0) }
    let drag = FileDrag(urls: files, id: UUID(), dragType: "test.clip", select: {}, copy: {})
    XCTAssertEqual(drag.writers().compactMap { $0.string(forType: .fileURL) }, files.map(\.absoluteString))
    let screen = NSRect(x: -1440, y: -200, width: 1440, height: 900)
    let frame = Panel.shelfFrame(on: screen)
    XCTAssertEqual(frame.minY - screen.minY, 10)
    XCTAssertEqual(frame.minX - screen.minX, frame.minY - screen.minY)
    XCTAssertEqual(screen.maxX - frame.maxX, frame.minY - screen.minY)
    XCTAssertEqual(frame.midX, screen.midX)
    XCTAssertTrue(Payload.text("https://example.org").dragProvider().hasItemConformingToTypeIdentifier("public.url"))
  }
}

import AppKit
import XCTest
@testable import Sweetmac

final class RenderTests: XCTestCase {
  @MainActor func testMarkdownLayoutPreservesSource() async throws {
    _ = NSApplication.shared
    let editor = NoteEditorTextView.make()
    let source = "## Heading\n**Bold** and [Link](https://example.org)\n- [ ] Item\n> Quote\n---\n## "
    editor.string = source
    let manager = try XCTUnwrap(editor.layoutManager)
    manager.ensureLayout(for: try XCTUnwrap(editor.textContainer))
    let text = source as NSString
    for token in ["## ", "**", "[Link", "https://", "- [ ]", "> ", "---"] {
      let glyph = manager.glyphIndexForCharacter(at: text.range(of: token).location)
      XCTAssertTrue(manager.propertyForGlyph(at: glyph).contains(.controlCharacter), token)
    }
    let checkbox = manager.glyphIndexForCharacter(at: text.range(of: "- [ ]").location)
    let item = manager.glyphIndexForCharacter(at: text.range(of: "Item").location)
    XCTAssertEqual(manager.lineFragmentRect(forGlyphAt: checkbox, effectiveRange: nil),
      manager.lineFragmentRect(forGlyphAt: item, effectiveRange: nil))
    XCTAssertEqual(manager.location(forGlyphAt: checkbox).x, manager.location(forGlyphAt: item).x, accuracy: 0.5)
    let heading = manager.glyphIndexForCharacter(at: 3)
    XCTAssertEqual(manager.location(forGlyphAt: heading).x, 0, accuracy: 0.5)
    XCTAssertGreaterThan(manager.lineFragmentRect(forGlyphAt: manager.numberOfGlyphs - 1, effectiveRange: nil).height, 10)
    XCTAssertEqual(editor.string, source)
    XCTAssertEqual(editor.insertionPointColor, .systemRed)
    editor.placeCaretAtEnd()
    editor.insertText("Title", replacementRange: editor.selectedRange())
    XCTAssertEqual(editor.string, source + "Title")
    editor.setSelectedRange(text.range(of: "Item"))
    editor.toggleMarkdownCheckbox(nil)
    XCTAssertTrue(editor.string.contains("- [x] Item"))
  }

  @MainActor func testClickAndRemoveChecklist() async throws {
    _ = NSApplication.shared
    let editor = NoteEditorTextView.make()
    let window = NSWindow(contentRect: editor.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = editor
    editor.string = "Previous\n- [ ] Item"
    let manager = try XCTUnwrap(editor.layoutManager)
    manager.ensureLayout(for: try XCTUnwrap(editor.textContainer))
    let glyph = manager.glyphIndexForCharacter(at: (editor.string as NSString).range(of: "Item").location)
    let row = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    let point = NSPoint(x: editor.textContainerOrigin.x + 7, y: editor.textContainerOrigin.y + row.midY)
    let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: editor.convert(point, to: nil),
      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
      eventNumber: 1, clickCount: 1, pressure: 1))
    editor.mouseDown(with: event)
    XCTAssertEqual(editor.string, "Previous\n- [x] Item")
    editor.setSelectedRange(NSRange(location: "Previous\n- [x] ".utf16.count, length: 0))
    editor.deleteBackward(nil)
    XCTAssertEqual(editor.string, "Previous\nItem")
  }
}

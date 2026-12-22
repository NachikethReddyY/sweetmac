import SwiftUI
import XCTest

@testable import Sweetmac

@MainActor final class NotebookTests: XCTestCase {
  func testRestartAndSearch() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let model = Notebook(directory: dir)
    let id = model.current.id
    model.edit(id) {
      $0.text = "# January\n\nincome = 10k\nexpenses = 3.5k\nprofit = income - expenses"
      $0.pinned = true
    }
    model.add(text: "Café 🗒️\n10 USD to EUR", name: "Travel")
    let second = model.current.id
    model.edit(second) { $0.snippet = true }
    model.flush()
    XCTAssertNil(model.saveError)
    let copy = Notebook(directory: dir)
    XCTAssertEqual(copy.notes.count, 2)
    XCTAssertEqual(copy.current.id, second)
    XCTAssertEqual(copy.matches("café", snippetsOnly: true).first?.title, "Travel")
    XCTAssertEqual(copy.matches("PROFIT").first?.title, "January")
    XCTAssertTrue(copy.matches("").first?.pinned == true)
    copy.move(-1)
    XCTAssertEqual(copy.current.id, id)
    copy.removeCurrent()
    XCTAssertEqual(copy.notes.count, 1)
    copy.undoDelete()
    XCTAssertEqual(copy.current.id, id)
    XCTAssertEqual(Notebook(directory: dir).current.id, id)
    XCTAssertEqual(
      try FileManager.default.attributesOfItem(
        atPath: dir.appendingPathComponent("notes.sqlite").path)[.posixPermissions] as? Int, 0o600)
  }

  func testCachedReferenceRates() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let model = Notebook(directory: dir)
    XCTAssertNotNil(model.table.rates["EUR"])
    try model.cacheRates(
      Data(#"{"date":"2026-12-20","base":"USD","rates":{"EUR":0.88,"INR":85}}"#.utf8))
    XCTAssertThrowsError(
      try model.cacheRates(Data(#"{"date":"2026-12-21","base":"USD","rates":{"EUR":-5}}"#.utf8)))
    XCTAssertThrowsError(
      try model.cacheRates(Data(#"{"date":"2023-01-01","base":"USD","rates":{"EUR":1}}"#.utf8)))
    let offline = Notebook(directory: dir)
    XCTAssertEqual(NoteMath.results(for: "10 USD to EUR", rates: offline.table.rates), ["8.8 EUR"])
  }

  func testMarkdownFormatting() async throws {
    _ = NSApplication.shared
    let host = NoteEditorHostView(frame: NSRect(x:0,y:0,width:600,height:400))
    let view = host.textView
    view.string = "Sample"
    view.setSelectedRange(NSRange(location: 0, length: 6))
    view.toggleMarkdownBold(nil)
    XCTAssertEqual(view.string, "**Sample**")
    view.toggleMarkdownBold(nil)
    XCTAssertEqual(view.string, "Sample")
    view.toggleMarkdownChecklist(nil)
    XCTAssertTrue(view.string.contains("[ ]"))
    view.toggleMarkdownCheckbox(nil)
    XCTAssertTrue(view.string.contains("[x]"))
  }
}

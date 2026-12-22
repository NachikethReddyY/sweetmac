import AppKit
import PDFKit
import XCTest
@testable import Sweetmac

final class NoteExportTests: XCTestCase {
  @MainActor func testExport() async throws {
    _ = NSApplication.shared
    let source = "# Budget\n- [x] **Travel**\n10k - 3.5k"
    let answers: [String?] = [nil, nil, "6,500"]
    XCTAssertEqual(try NoteExport.markdown.data(source, answers: answers), Data(source.utf8))
    let plain = try NoteExport.text.data(source, answers: answers)
    XCTAssertEqual(String(decoding: plain, as: UTF8.self), "Budget\n☑ Travel\n10k - 3.5k    6,500")
    let data = try NoteExport.pdf.data(source + String(repeating: "\nLong note", count: 120) + "\nFinish", answers: answers)
    let pdf = try XCTUnwrap(PDFDocument(data: data))
    XCTAssertGreaterThan(pdf.pageCount, 1)
    XCTAssertTrue(pdf.string?.contains("6,500") == true)
    XCTAssertTrue(pdf.string?.contains("Finish") == true)
  }
}

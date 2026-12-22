import AppKit
import CoreText
import UniformTypeIdentifiers

enum NoteExport: String, CaseIterable {
  case markdown = "Markdown", text = "Plain Text", pdf = "PDF"

  private var suffix: String {
    switch self {
    case .markdown: return "md"
    case .text: return "txt"
    case .pdf: return "pdf"
    }
  }

  @MainActor func save(_ note: SmartNote, answers: [String?], in window: NSWindow) {
    let panel = NSSavePanel()
    panel.title = "Export Note"
    panel.nameFieldStringValue = note.title.prefix(80).replacingOccurrences(of: "/", with: "-") + "." + suffix
    if let type = UTType(filenameExtension: suffix) { panel.allowedContentTypes = [type] }
    panel.beginSheetModal(for: window) { response in
      guard response == .OK, let url = panel.url else { return }
      do {
        try self.data(note.text, answers: answers).write(to: url, options: .atomic)
      } catch { NSAlert(error: error).beginSheetModal(for: window) }
    }
  }

  @MainActor func data(_ source: String, answers: [String?]) throws -> Data {
    if self == .markdown { return Data(source.utf8) }
    let view = NoteEditorTextView.make()
    view.string = source
    let content = view.exportContent(answers: answers)
    if self == .text { return Data(content.string.utf8) }

    let output = NSMutableData()
    var page = CGRect(x: 0, y: 0, width: 612, height: 792)
    guard let consumer = CGDataConsumer(data: output),
      let pdf = CGContext(consumer: consumer, mediaBox: &page, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    let setter = CTFramesetterCreateWithAttributedString(content)
    let path = CGPath(rect: page.insetBy(dx: 48, dy: 48), transform: nil)
    var offset = 0
    repeat {
      pdf.beginPDFPage(nil)
      let frame = CTFramesetterCreateFrame(setter, CFRange(location: offset, length: 0), path, nil)
      CTFrameDraw(frame, pdf)
      pdf.endPDFPage()
      let length = CTFrameGetVisibleStringRange(frame).length
      guard length > 0 || content.length == 0 else { throw CocoaError(.fileWriteUnknown) }
      offset += length
    } while offset < content.length
    pdf.closePDF()
    return output as Data
  }
}

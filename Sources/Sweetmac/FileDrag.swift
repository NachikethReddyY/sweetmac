import SwiftUI

/// Finder and other destinations expect one pasteboard item per file.
struct FileDrag: NSViewRepresentable {
  let urls: [URL]
  let id: UUID
  let dragType: String
  let select: () -> Void
  let copy: () -> Void
  var batch: [Clip] = []

  func makeNSView(context: Context) -> Source { Source() }
  func updateNSView(_ view: Source, context: Context) { view.drag = self }

  func writers() -> [NSPasteboardItem] {
    if !batch.isEmpty {
      let items = batch.pasteboardItems()
      for item in items { item.setData(Data(id.uuidString.utf8), forType: .init(dragType)) }
      return items
    }
    return urls.map { url in
      let item = NSPasteboardItem()
      item.setString(url.absoluteString, forType: .fileURL)
      item.setData(Data(id.uuidString.utf8), forType: .init(dragType))
      return item
    }
  }

  final class Source: NSView, NSDraggingSource {
    var drag: FileDrag?
    private var start: NSPoint?

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard NSApp.currentEvent?.type != .rightMouseDown,
            NSApp.currentEvent?.modifierFlags.contains(.control) != true else { return nil }
      return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
      start = event.locationInWindow
      if event.clickCount == 2 { start = nil; drag?.copy() }
    }

    override func mouseUp(with event: NSEvent) {
      if start != nil { drag?.select() }
      start = nil
    }

    override func mouseDragged(with event: NSEvent) {
      guard let drag, let start, !drag.urls.isEmpty || !drag.batch.isEmpty,
            hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4 else { return }
      self.start = nil
      let point = convert(event.locationInWindow, from: nil)
      let items = drag.writers().map { writer in
        let item = NSDraggingItem(pasteboardWriter: writer)
        item.setDraggingFrame(NSRect(x: point.x - 24, y: point.y - 24, width: 48, height: 48),
                              contents: NSImage(systemSymbolName: "doc.fill", accessibilityDescription: "File"))
        return item
      }
      beginDraggingSession(with: items, event: event, source: self).draggingFormation = .pile
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
      -> NSDragOperation { .copy }
  }
}

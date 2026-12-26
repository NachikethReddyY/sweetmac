import SwiftUI

/// Finder and other destinations expect one pasteboard item per file.
struct FileDrag: NSViewRepresentable {
  var urls: [URL]
  let id: UUID
  let dragType: String?
  let select: () -> Void
  let copy: () -> Void
  var batch: [Clip] = []
  var currentBatch: (() -> [Clip])?
  /// For plain files: the selection when the drag starts, and the image under the pointer.
  var currentURLs: (() -> [URL])?
  var picture: (() -> NSImage)?
  /// A shelf that stays beside the Dock must not hide when something is dragged out of it.
  var keepsWindow = false
  /// Shown on a right-click, in place of any menu underneath.
  var menu: (() -> NSMenu)?
  /// The drag is over, wherever it went.
  var ended: (() -> Void)?

  /// Where the picture being dragged goes, given the pointer. A file's picture sits under it;
  /// the large card of a clip hangs to one side, so what is beneath stays visible.
  static func frame(at point: NSPoint, size: NSSize, centred: Bool) -> NSRect {
    NSRect(
      x: point.x - (centred ? size.width / 2 : 95), y: point.y - (centred ? size.height / 2 : size.height - 13),
      width: size.width, height: size.height)
  }

  func makeNSView(context: Context) -> Source { Source() }
  func updateNSView(_ view: Source, context: Context) { view.drag = self }

  func writers() -> [NSPasteboardItem] {
    if !batch.isEmpty {
      let items = batch.pasteboardItems()
      if let dragType {
        for item in items { item.setData(Data(id.uuidString.utf8), forType: .init(dragType)) }
      }
      return items
    }
    return urls.map { url in
      let item = NSPasteboardItem()
      item.setString(url.absoluteString, forType: .fileURL)
      if let dragType { item.setData(Data(id.uuidString.utf8), forType: .init(dragType)) }
      return item
    }
  }

  final class Source: NSView, NSDraggingSource {
    var drag: FileDrag?
    private var start: NSPoint?

    override func hitTest(_ point: NSPoint) -> NSView? {
      if drag?.menu == nil {
        guard NSApp.currentEvent?.type != .rightMouseDown,
              NSApp.currentEvent?.modifierFlags.contains(.control) != true else { return nil }
      }
      return super.hitTest(point)
    }

    private var collapseOnRelease = false
    private var dismissal: DispatchWorkItem?
    private var hiddenForDrag = false
    private var outside = false
    private var exports: [ImageExport] = []

    override func menu(for event: NSEvent) -> NSMenu? { drag?.menu?() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
      if drag?.menu != nil && event.modifierFlags.contains(.control) { return super.mouseDown(with: event) }
      start = event.locationInWindow
      if event.clickCount == 2 {
        start = nil
        drag?.copy()
        return
      }
      // Preserve a selected group until we know whether this press starts a drag.
      collapseOnRelease = max(drag?.batch.count ?? 0, drag?.urls.count ?? 0) > 1 &&
        event.modifierFlags.intersection([.command, .shift]).isEmpty
      if !collapseOnRelease { drag?.select() }
    }

    override func mouseUp(with event: NSEvent) {
      if start != nil && collapseOnRelease { drag?.select() }
      start = nil
    }

    override func mouseDragged(with event: NSEvent) {
      guard var drag, let start,
        hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 3 else { return }
      self.start = nil
      if let current = drag.currentBatch { drag.batch = current() }
      if let current = drag.currentURLs { drag.urls = current() }
      // Plain external drags use AppKit's native file URL writer. Other shelves
      // also write a local marker for their own drop destinations.
      let writers: [NSPasteboardWriting] = drag.dragType == nil && drag.batch.isEmpty
        ? drag.urls.map { $0 as NSURL } : drag.writers()
      guard !writers.isEmpty else { return }
      let image = drag.picture?() ?? drag.preview(count: writers.count)
      let point = convert(event.locationInWindow, from: nil)
      let items = writers.enumerated().map { index, writer in
        if let writer = writer as? NSPasteboardItem, writer.types.contains(.png) {
          let provider = ImageExport()
          exports.append(provider)
          writer.setDataProvider(provider, forTypes: [.fileURL])
        }
        let item = NSDraggingItem(pasteboardWriter: writer)
        let visual = index == 0 ? image : NSImage(size: NSSize(width: 1, height: 1))
        item.setDraggingFrame(FileDrag.frame(at: point, size: visual.size, centred: drag.picture != nil), contents: visual)
        return item
      }
      let session = beginDraggingSession(with: items, event: event, source: self)
      session.draggingFormation = .none
      session.animatesToStartingPositionsOnCancelOrFail = false
    }

    func draggingSession(_ session: NSDraggingSession, movedTo point: NSPoint) {
      guard let window, drag?.keepsWindow != true, !hiddenForDrag else { return }
      let beyondShelf = !window.frame.contains(point)
      // Leave the tab strip available, but expose targets behind the cards on a sustained drag.
      let overTabs = !beyondShelf && point.y >= window.frame.maxY - 64
      if overTabs || beyondShelf != outside {
        outside = beyondShelf
        dismissal?.cancel()
        dismissal = nil
      }
      if !overTabs && dismissal == nil {
        let work = DispatchWorkItem { [weak self, weak window] in
          guard let self, let window, window.isVisible else { return }
          hiddenForDrag = true
          window.orderOut(nil)
        }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (beyondShelf ? 0.14 : 0.7), execute: work)
      }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
      dismissal?.cancel()
      dismissal = nil
      if hiddenForDrag && operation.isEmpty { window?.makeKeyAndOrderFront(nil) }
      if !operation.isEmpty, drag?.keepsWindow != true, let window, !window.frame.contains(point) { window.orderOut(nil) }
      hiddenForDrag = false
      exports.forEach { $0.finish(cancelled: operation.isEmpty) }
      exports.removeAll()
      drag?.ended?()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
      -> NSDragOperation { .copy }
  }
}

/// Some destinations accept only file URLs. Materialize an image only if requested.
private final class ImageExport: NSObject, NSPasteboardItemDataProvider {
  private var directory: URL?
  func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                  provideDataForType type: NSPasteboard.PasteboardType) {
    guard type == .fileURL, let png = item.data(forType: .png) else { return }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let url = dir.appendingPathComponent("Screenshot-\(UUID().uuidString.prefix(8)).png")
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
      directory = dir
      try png.write(to: url, options: .atomic)
      item.setString(url.absoluteString, forType: type)
    } catch { finish(cancelled: true) }
  }

  func finish(cancelled: Bool) {
    guard let directory else { return }
    self.directory = nil
    // Receivers may read promised URLs asynchronously after accepting a drop.
    DispatchQueue.global().asyncAfter(deadline: .now() + (cancelled ? 0 : 600)) {
      try? FileManager.default.removeItem(at: directory)
    }
  }
}

extension FileDrag {
  func preview(count: Int) -> NSImage {
    var clips = Array(batch.prefix(4))
    if let front = batch.first(where: { $0.id == id }) {
      clips.removeAll { $0.id == id }
      clips.insert(front, at: 0)
      clips = Array(clips.prefix(4))
    }
    let depth = CGFloat(max(0, clips.count - 1))
    let size = NSSize(width: 150 + depth * 15, height: 142 + depth * 13)
    return NSImage(size: size, flipped: false) { _ in
      for (i, clip) in clips.enumerated().reversed() {
        let offset = CGFloat(i) * 15
        let rect = NSRect(x: 12 + offset, y: 14 + CGFloat(i) * 13, width: 118, height: 108)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 5
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.set()
        NSColor.controlBackgroundColor.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        if case .visible = PreviewPrivacy.classify(clip) {
          switch clip.payload {
          case .image(let data):
            if let image = clip.shelfThumbnail(data) {
              let scale = max(rect.width / image.size.width, rect.height / image.size.height)
              let w = image.size.width * scale, h = image.size.height * scale
              image.draw(in: NSRect(x: rect.midX-w/2, y: rect.midY-h/2, width: w, height: h))
            }
          case .files(let urls):
            if let url = urls.first {
              NSWorkspace.shared.icon(forFile: url.path).draw(in: rect.insetBy(dx: 24, dy: 19))
            }
          case .text(let value):
            String(value.prefix(160)).draw(in: rect.insetBy(dx: 9, dy: 10).insetBy(dx: 0, dy: 11).offsetBy(dx: 0, dy: -11),
              withAttributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.labelColor])
          }
        } else {
          NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)?.withSymbolConfiguration(.init(paletteColors: [.labelColor]))?.draw(in: rect.insetBy(dx: 42, dy: 38))
        }
        let palette = IconPalette(icon: clip.icon, fallback: clip.label == "Image" ? .red : .blue)
        NSColor(palette.fill).setFill()
        NSRect(x: rect.minX, y: rect.maxY - 23, width: rect.width, height: 23).fill()
        let label = NSMutableParagraphStyle()
        label.lineBreakMode = .byTruncatingTail
        clip.source.draw(in: NSRect(x: rect.minX + 7, y: rect.maxY - 18, width: 85, height: 14),
          withAttributes: [.foregroundColor: NSColor(palette.foreground), .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .paragraphStyle: label])
        clip.icon?.draw(in: NSRect(x: rect.maxX - 23, y: rect.maxY - 22, width: 21, height: 21))
        NSColor.white.withAlphaComponent(0.85).setStroke()
        shape.lineWidth = 2
        shape.stroke()
        NSGraphicsContext.restoreGraphicsState()
      }
      func badge(_ title: String, _ color: NSColor, x: CGFloat, y: CGFloat, size: CGFloat) {
        let label = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: NSColor.white])
        let r = NSRect(x: x, y: y, width: max(23, label.size().width + 10), height: 23)
        let path = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
        color.setFill()
        path.fill()
        NSColor.white.setStroke()
        path.lineWidth = 1.5
        path.stroke()
        label.draw(at: NSPoint(x: r.midX-label.size().width/2, y: r.midY-label.size().height/2))
      }
      // AppKit supplies the native red item count for multi-item drags.
      if count == 1 { badge("1", .systemRed, x: 110, y: 96, size: 13) }
      badge("+", .systemGreen, x: 2, y: size.height - 25, size: 18)
      return true
    }
  }
}

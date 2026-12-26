import AppKit
import SwiftUI

struct ShotCanvas: NSViewRepresentable {
  @ObservedObject var session: ShotSession

  func makeNSView(context: Context) -> ShotCanvasView { ShotCanvasView(session: session) }
  func updateNSView(_ view: ShotCanvasView, context: Context) { view.refresh() }
}

@MainActor
final class ShotCanvasView: NSView, NSTextFieldDelegate {
  private enum Drag {
    case draw(ShotMark)
    case place(ShotMark, from: CGPoint)
    case move(ShotMark, from: CGPoint, lensOnly: Bool)
    case handle(ShotMark, Int, from: CGPoint)
    case area(from: CGPoint)
    case cropNew(from: CGPoint, original: CGRect)
    case cropMove(CGRect, from: CGPoint)
    case cropEdge(CGRect, ShotEdge)
  }

  private let session: ShotSession
  private var drag: Drag?
  private var field: NSTextField?
  private struct PreviewKey: Equatable {
    var content: CGRect
    var backdrop: ShotBackdrop?
    var size: CGSize
  }
  private var scaled: (image: CGImage, key: PreviewKey)?
  /// Holding space pans, or moves the shape being drawn.
  private var space = false
  private var panFrom: CGPoint?
  private var lastPoint = CGPoint.zero
  /// The box being dragged by the text tool.
  private var area: CGRect?

  init(session: ShotSession) {
    self.session = session
    super.init(frame: .zero)
    clipsToBounds = true
    session.endTextEditing = { [weak self] in self?.endEditing(cancelled: false) }
    session.zoomCanvas = { [weak self] in self?.zoom(to: $0) }
    session.closeWindow = { [weak self] in self?.window?.close() }
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self))
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel("Screenshot")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }

  var viewport: ShotViewport {
    ShotViewport(
      visible: session.visible, in: bounds.size, pixelsPerPoint: session.pixelsPerPoint,
      zoom: session.zoom, center: session.center)
  }
  /// Eight view points, in source pixels, so targets feel the same at any zoom.
  private var tolerance: CGFloat { 8 / viewport.zoom }

  func refresh() {
    layoutField()
    needsDisplay = true
    window?.invalidateCursorRects(for: self)
    reportZoom()
  }

  override func layout() {
    super.layout()
    layoutField()
    reportZoom()
  }

  private func reportZoom() {
    guard bounds.width > 0 else { return }
    let percent = Int((viewport.zoom * session.pixelsPerPoint * 100).rounded())
    guard percent != session.percent else { return }
    // Publishing during a view update is not allowed.
    DispatchQueue.main.async { [session] in session.percent = percent }
  }

  override func resetCursorRects() {
    let target = viewport.toView(session.content).intersection(bounds)
    switch session.tool {
    case .select: addCursorRect(bounds, cursor: .arrow)
    case .text: addCursorRect(target, cursor: .iBeam)
    default: addCursorRect(target, cursor: .crosshair)
    }
  }

  // MARK: Zoom and pan

  /// Zooms, keeping the image point under `anchor` still. Nil fits the window.
  func zoom(to value: CGFloat?, at anchor: CGPoint? = nil) {
    guard let value else {
      session.zoom = nil
      refresh()
      return
    }
    let anchor = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
    let before = viewport
    let point = before.toImage(anchor)
    let fit = ShotViewport(
      visible: session.visible, in: bounds.size, pixelsPerPoint: session.pixelsPerPoint
    ).zoom
    let zoom = min(max(value, min(fit, 0.25 / session.pixelsPerPoint)), 32 / session.pixelsPerPoint)
    session.center = CGPoint(
      x: point.x + (bounds.midX - anchor.x) / zoom, y: point.y + (bounds.midY - anchor.y) / zoom)
    session.zoom = zoom
    refresh()
  }

  func pan(by delta: CGSize) {
    let current = viewport
    // Start from what is on screen, so a clamped edge doesn't have to be scrolled back through.
    let middle = current.toImage(CGPoint(x: bounds.midX, y: bounds.midY))
    session.zoom = current.zoom
    session.center = CGPoint(
      x: middle.x - delta.width / current.zoom, y: middle.y - delta.height / current.zoom)
    refresh()
  }

  override func scrollWheel(with event: NSEvent) {
    let at = convert(event.locationInWindow, from: nil)
    if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
      let step = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.12)
      zoom(to: viewport.zoom * exp(step), at: at)
    } else {
      pan(by: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
    }
    track(at)
  }

  override func magnify(with event: NSEvent) {
    zoom(to: viewport.zoom * (1 + event.magnification), at: convert(event.locationInWindow, from: nil))
  }

  override func smartMagnify(with event: NSEvent) {
    zoom(
      to: session.zoom == nil ? 2 / session.pixelsPerPoint : nil,
      at: convert(event.locationInWindow, from: nil))
  }

  override func rightMouseDown(with event: NSEvent) { panFrom = event.locationInWindow }
  override func rightMouseDragged(with event: NSEvent) { panDrag(event) }
  override func rightMouseUp(with event: NSEvent) { panFrom = nil }

  private func panDrag(_ event: NSEvent) {
    guard let from = panFrom else { return }
    let to = event.locationInWindow
    pan(by: CGSize(width: to.x - from.x, height: from.y - to.y))
    panFrom = to
  }

  // MARK: Pointer

  override func mouseMoved(with event: NSEvent) { track(convert(event.locationInWindow, from: nil)) }

  override func mouseExited(with event: NSEvent) {
    session.pointer.point = nil
    session.pointer.hex = nil
    if session.tool == .ruler { needsDisplay = true }
  }

  private func track(_ location: CGPoint) {
    let point = viewport.toImage(location)
    let inside = session.content.contains(point)
    session.pointer.point = inside ? CGPoint(x: floor(point.x), y: floor(point.y)) : nil
    session.pointer.hex = inside ? session.source.flatMap { ShotPixels.hex(at: point, in: $0) } : nil
    if session.tool == .ruler { needsDisplay = true }
  }

  // MARK: Drawing

  override func draw(_ dirtyRect: NSRect) {
    guard let source = session.source, let context = NSGraphicsContext.current?.cgContext else {
      return
    }
    NSColor.underPageBackgroundColor.setFill()
    bounds.fill()

    let viewport = viewport
    let layout = session.backdropLayout
    if layout == nil || session.document.backdrop.background != "clear" {
      context.saveGState()
      context.setShadow(
        offset: CGSize(width: 0, height: -2), blur: 12,
        color: NSColor.black.withAlphaComponent(0.3).cgColor)
      context.setFillColor(NSColor.white.cgColor)
      context.fill(viewport.frame)
      context.restoreGState()
    }

    if let preview = preview(of: source, viewport: viewport) {
      context.saveGState()
      // Zoomed past one source pixel per screen pixel, pixels stay square.
      if viewport.zoom * (window?.backingScaleFactor ?? 2) >= 1 { context.interpolationQuality = .none }
      ShotRenderer.drawImage(preview, in: viewport.frame, context: context)
      context.restoreGState()
    }
    context.saveGState()
    context.addPath(
      ShotRenderer.rounded(
        viewport.toView(session.content), (layout?.radius ?? 0) * viewport.zoom))
    context.clip()
    context.translateBy(x: viewport.frame.minX, y: viewport.frame.minY)
    context.scaleBy(x: viewport.zoom, y: viewport.zoom)
    context.translateBy(x: -viewport.visible.minX, y: -viewport.visible.minY)
    var marks = session.document.layered.filter { $0.id != session.editing?.id }
    // The ruler previews what an arrow key would put down.
    if session.tool == .ruler, drag == nil, let point = session.pointer.point {
      let middle = CGPoint(x: point.x + 0.5, y: point.y + 0.5)
      marks += [true, false].compactMap { horizontal in
        var preview = session.measurement(at: middle, horizontal: horizontal)
        // A guide, not yet part of the picture: the same size on screen at any zoom.
        preview?.width = 4 / viewport.zoom
        return preview
      }
    }
    ShotRenderer.draw(marks, source: source, in: context)
    context.restoreGState()

    if let crop = session.pendingCrop { drawCrop(viewport.toView(crop), viewport, context) }
    if let mark = session.selectedMark { drawSelection(mark, viewport, context) }
    if let area {
      context.setStrokeColor(NSColor.controlAccentColor.cgColor)
      context.setLineDash(phase: 0, lengths: [5, 3])
      context.stroke(viewport.toView(area), width: 1.5)
    }
  }

  /// The capture resampled once per layout, so dragging doesn't rescale a 5K image each frame.
  private func preview(of source: CGImage, viewport: ShotViewport) -> CGImage? {
    let backing = window?.backingScaleFactor ?? 2
    var size = CGSize(
      width: max((viewport.frame.width * backing).rounded(), 1),
      height: max((viewport.frame.height * backing).rounded(), 1))
    let layout = session.backdropLayout
    let backdrop = layout == nil ? nil : session.document.backdrop
    if let layout {
      // Zooming in never composes more pixels than the export has.
      size = CGSize(width: min(size.width, layout.size.width), height: min(size.height, layout.size.height))
    } else if session.zoom != nil {
      // The zoom changes every frame of a pinch, so the capture is drawn as it is.
      return session.content == session.bounds ? source : source.cropping(to: session.content)
    }
    let key = PreviewKey(content: session.content, backdrop: backdrop, size: size)
    if let scaled, scaled.key == key { return scaled.image }
    guard let cropped = source.cropping(to: session.content) else { return nil }
    if let layout, let backdrop {
      let image = ShotRenderer.compose(cropped, backdrop: backdrop, layout: layout.fitted(to: size))
      if let image { scaled = (image, key) }
      return image
    }
    if CGFloat(cropped.width) <= size.width {
      scaled = (cropped, key)
      return cropped
    }
    guard let image = ShotRenderer.resample(cropped, to: size) else { return cropped }
    scaled = (image, key)
    return image
  }

  private func drawCrop(_ crop: CGRect, _ viewport: ShotViewport, _ context: CGContext) {
    context.saveGState()
    defer { context.restoreGState() }
    context.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
    context.addRect(viewport.frame)
    context.addRect(crop)
    context.fillPath(using: .evenOdd)
    context.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
    context.setLineWidth(1)
    for third in [CGFloat(1) / 3, CGFloat(2) / 3] {
      context.move(to: CGPoint(x: crop.minX + crop.width * third, y: crop.minY))
      context.addLine(to: CGPoint(x: crop.minX + crop.width * third, y: crop.maxY))
      context.move(to: CGPoint(x: crop.minX, y: crop.minY + crop.height * third))
      context.addLine(to: CGPoint(x: crop.maxX, y: crop.minY + crop.height * third))
    }
    context.strokePath()
    context.setStrokeColor(NSColor.white.cgColor)
    context.stroke(crop, width: 1.5)
    for x in [crop.minX, crop.midX, crop.maxX] {
      for y in [crop.minY, crop.midY, crop.maxY] where x != crop.midX || y != crop.midY {
        drawHandle(at: CGPoint(x: x, y: y), context)
      }
    }
  }

  private func drawSelection(_ mark: ShotMark, _ viewport: ShotViewport, _ context: CGContext) {
    if mark.handles.isEmpty {
      context.setStrokeColor(NSColor.controlAccentColor.cgColor)
      context.stroke(viewport.toView(mark.frame).insetBy(dx: -4, dy: -2), width: 1.5)
    }
    mark.handles.forEach { drawHandle(at: viewport.toView($0), context) }
  }

  private func drawHandle(at point: CGPoint, _ context: CGContext) {
    let dot = CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9)
    context.setFillColor(NSColor.white.cgColor)
    context.fillEllipse(in: dot)
    context.setStrokeColor(NSColor.controlAccentColor.cgColor)
    context.setLineWidth(1.5)
    context.strokeEllipse(in: dot)
  }

  // MARK: Mouse

  override func mouseDown(with event: NSEvent) {
    if field != nil {
      // The click that ends typing shouldn't also start a new mark.
      endEditing(cancelled: false)
      return
    }
    window?.makeFirstResponder(self)
    if space {
      panFrom = event.locationInWindow
      return
    }
    session.notice = nil
    let raw = viewport.toImage(convert(event.locationInWindow, from: nil))
    let point = ShotGeometry.clamp(raw, to: session.content)
    let onImage = session.content.contains(raw)
    lastPoint = raw

    // The selected mark can be reshaped or moved without leaving the drawing tool.
    if session.tool != .crop, session.tool != .extract, let mark = session.selectedMark {
      if let index = mark.handles.firstIndex(where: { hypot($0.x - raw.x, $0.y - raw.y) <= tolerance }) {
        drag = .handle(mark, index, from: raw)
        return
      }
      if session.tool != .select, mark.contains(raw, tolerance: tolerance) {
        startMove(mark, at: raw, event)
        return
      }
    }

    switch session.tool {
    case .select:
      let hit = session.document.mark(at: raw, tolerance: tolerance)
      session.selection = hit?.id
      guard let hit else { return }
      if hit.kind == .text, event.clickCount == 2 {
        beginEditing(hit)
      } else {
        startMove(hit, at: raw, event)
      }
    case .step:
      session.selection = nil
      guard onImage, let mark = session.newMark(at: point) else { return }
      drag = .place(mark, from: point)
      place(mark)
    case .arrow, .line, .rectangle, .pen, .highlight, .spotlight, .magnify, .pixelate, .redact, .ruler:
      session.selection = nil
      guard onImage, let mark = session.newMark(at: point) else { return }
      drag = .draw(mark)
    case .extract:
      guard onImage else { return }
      drag = .area(from: point)
    case .text:
      session.selection = nil
      guard onImage else { return }
      if let hit = session.document.mark(at: raw, tolerance: 0), hit.kind == .text {
        beginEditing(hit)
      } else if var mark = session.newMark(at: point) {
        // Center the first line on the click.
        mark.start.y -= mark.fontSize * 0.6
        beginEditing(mark)
      }
    case .crop:
      guard let crop = session.pendingCrop else { return }
      if let edge = ShotGeometry.edge(at: raw, of: crop, tolerance: tolerance) {
        drag = .cropEdge(crop, edge)
      } else if crop.contains(raw), crop != session.bounds {
        drag = .cropMove(crop, from: raw)
      } else if onImage {
        drag = .cropNew(from: point, original: crop)
      }
    }
  }

  private func startMove(_ mark: ShotMark, at raw: CGPoint, _ event: NSEvent) {
    var mark = mark
    if event.modifierFlags.contains(.option) {
      session.duplicateSelection()
      if let copy = session.selectedMark { mark = copy }
    }
    // Dragging a lens repositions the callout; dragging its spot moves both.
    let lensOnly =
      mark.kind == .magnify && hypot(raw.x - mark.start.x, raw.y - mark.start.y) > mark.length
    drag = .move(mark, from: raw, lensOnly: lensOnly)
  }

  override func mouseDragged(with event: NSEvent) {
    if panFrom != nil { return panDrag(event) }
    guard var drag else { return }
    let location = convert(event.locationInWindow, from: nil)
    let raw = viewport.toImage(location)
    let point = ShotGeometry.clamp(raw, to: session.content)
    let shift = event.modifierFlags.contains(.shift)
    let isLongEnough = { (start: CGPoint) in
      hypot(point.x - start.x, point.y - start.y) * self.viewport.zoom >= 4
    }
    if space, case .draw(let mark) = drag {
      drag = .draw(mark.moved(by: CGSize(width: raw.x - lastPoint.x, height: raw.y - lastPoint.y)))
      self.drag = drag
    }
    lastPoint = raw
    track(location)

    switch drag {
    case .draw(var mark):
      if mark.kind == .pen {
        mark.points.append(point)
        mark.end = point
        self.drag = .draw(mark)
      } else {
        mark.end = point
      }
      if shift, mark.kind != .pen {
        mark.end =
          mark.isLinear || mark.kind == .ruler
          ? ShotGeometry.snapAngle(from: mark.start, to: point)
          : ShotGeometry.square(from: mark.start, to: point)
      } else if mark.kind == .line || mark.kind == .ruler,
        abs(point.y - mark.start.y) < abs(point.x - mark.start.x) * 0.04
      {
        // Almost level lines straighten, so striking through text takes one casual drag.
        mark.end.y = mark.start.y
      }
      var next = session.history.present
      let drawn =
        mark.kind == .pen
        ? mark.frame.width + mark.frame.height > 4 / viewport.zoom : isLongEnough(mark.start)
      if drawn { next.marks.append(session.fitted(mark)) }
      session.draft = next
    case .place(let mark, let from):
      place(mark.moved(by: CGSize(width: point.x - from.x, height: point.y - from.y)))
    case .move(let mark, let from, let lensOnly):
      // A click that wobbles doesn't nudge.
      guard hypot(raw.x - from.x, raw.y - from.y) * viewport.zoom >= 2 || session.draft != nil else {
        return
      }
      let delta = CGSize(width: raw.x - from.x, height: raw.y - from.y)
      if lensOnly {
        var moved = mark
        moved.lens.width += delta.width
        moved.lens.height += delta.height
        replace(moved)
      } else {
        replace(mark.moved(by: delta))
      }
    case .handle(var mark, let index, let from):
      guard hypot(raw.x - from.x, raw.y - from.y) * viewport.zoom >= 2 || session.draft != nil else {
        return
      }
      mark.moveHandle(index, to: point)
      replace(session.fitted(mark))
    case .area(let from):
      area = CGRect(
        x: min(from.x, point.x), y: min(from.y, point.y), width: abs(point.x - from.x),
        height: abs(point.y - from.y))
      needsDisplay = true
    case .cropNew(let from, let original):
      let ratio = session.cropRatio ?? (shift ? 1 : nil)
      let rect =
        ratio.map {
          ShotGeometry.resize(
            CGRect(origin: from, size: .zero), edge: ShotEdge(x: 1, y: 1), to: point, ratio: $0,
            in: session.bounds)
        }
        ?? CGRect(
          x: min(from.x, point.x), y: min(from.y, point.y), width: abs(point.x - from.x),
          height: abs(point.y - from.y))
      session.pendingCrop =
        isLongEnough(from)
        ? ShotGeometry.cropRect(rect, in: session.bounds) ?? original
        : original
    case .cropMove(let crop, let from):
      let delta = CGSize(
        width: (raw.x - from.x).rounded(), height: (raw.y - from.y).rounded())
      session.pendingCrop = ShotGeometry.move(crop, by: delta, in: session.bounds)
    case .cropEdge(let crop, let edge):
      let rect =
        session.cropRatio.map {
          ShotGeometry.resize(crop, edge: edge, to: point, ratio: $0, in: session.bounds)
        } ?? ShotGeometry.resize(crop, edge: edge, to: point)
      session.pendingCrop =
        ShotGeometry.cropRect(rect, in: session.bounds) ?? session.pendingCrop
    }
  }

  override func mouseUp(with event: NSEvent) {
    if panFrom != nil {
      panFrom = nil
      return
    }
    guard let finished = drag else { return }
    drag = nil
    if case .area = finished {
      // A click reads everything, a drag reads its box.
      session.readText(in: area.flatMap { $0.width >= 4 && $0.height >= 4 ? $0 : nil })
      area = nil
      needsDisplay = true
      return
    }
    let marks = session.history.present.marks.count
    session.commitDraft()
    // What was just drawn stays selected, ready to adjust.
    if case .draw(let mark) = finished, session.history.present.marks.count > marks, mark.kind != .pen {
      session.selection = mark.id
    }
    needsDisplay = true
  }

  private func place(_ mark: ShotMark) {
    var next = session.history.present
    next.marks.append(mark)
    session.draft = next
  }

  private func replace(_ mark: ShotMark) {
    var next = session.history.present
    guard let index = next.marks.firstIndex(where: { $0.id == mark.id }) else { return }
    next.marks[index] = mark
    session.draft = next
  }

  // MARK: Keyboard

  /// Zoom and duplicate, wherever the focus is in the window.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    guard session.editing == nil, flags == .command || flags == [.command, .shift] else {
      return super.performKeyEquivalent(with: event)
    }
    switch event.charactersIgnoringModifiers {
    case "=", "+": zoom(to: viewport.zoom * 1.5)
    case "-": zoom(to: viewport.zoom / 1.5)
    case "0": zoom(to: 1 / session.pixelsPerPoint)
    case "1": zoom(to: nil)
    case "d" where session.selection != nil: session.duplicateSelection()
    default: return super.performKeyEquivalent(with: event)
    }
    return true
  }

  override func keyUp(with event: NSEvent) {
    if event.keyCode == 49 { space = false } else { super.keyUp(with: event) }
  }

  override func keyDown(with event: NSEvent) {
    guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
      return super.keyDown(with: event)
    }
    let shift = event.modifierFlags.contains(.shift)
    switch event.keyCode {
    case 53: cancelOperation(nil)
    case 49: space = true
    case 48: session.copyColor()
    case 36, 76:
      guard drag == nil else { break }
      if session.tool == .crop { session.applyCrop() } else { session.finish() }
    case 51 where session.selection != nil, 117 where session.selection != nil:
      session.deleteSelection()
    case 123...126:
      // Left, right, down, up.
      let step: CGFloat = shift ? 10 : 1
      let horizontal = event.keyCode <= 124
      let sign: CGFloat = event.keyCode == 123 || event.keyCode == 126 ? -1 : 1
      if session.selection != nil {
        session.nudge(by: CGSize(width: horizontal ? sign * step : 0, height: horizontal ? 0 : sign * step))
      } else if session.tool == .ruler, let point = session.pointer.point {
        session.measure(at: CGPoint(x: point.x + 0.5, y: point.y + 0.5), horizontal: horizontal)
      }
    default:
      let key = event.charactersIgnoringModifiers?.lowercased()
      if drag == nil, let tool = ShotTool.allCases.first(where: { $0.key == key }) {
        session.setTool(tool)
      } else if drag == nil, key == "b" {
        session.toggleBackgrounds()
      } else if key == "[" || key == "]" {
        let all = ShotSize.allCases
        let index = all.firstIndex(of: session.size) ?? 1
        session.setSize(all[min(max(index + (key == "]" ? 1 : -1), 0), all.count - 1)])
      } else {
        super.keyDown(with: event)
      }
    }
  }

  override func cancelOperation(_ sender: Any?) {
    if case .cropNew(_, let original) = drag {
      session.pendingCrop = original
    } else if case .cropMove(let original, _) = drag {
      session.pendingCrop = original
    } else if case .cropEdge(let original, _) = drag {
      session.pendingCrop = original
    } else if drag != nil {
      session.draft = nil
      area = nil
      needsDisplay = true
    } else if session.tool == .crop {
      session.cancelCrop()
    } else if session.selection != nil {
      session.selection = nil
    } else {
      session.requestClose()
    }
    drag = nil
  }

  // MARK: Text

  private func beginEditing(_ mark: ShotMark) {
    session.selection = nil
    let field = NSTextField(string: mark.text)
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.delegate = self
    field.setAccessibilityLabel("Annotation text")
    self.field = field
    addSubview(field)
    session.editing = mark
    layoutField()
    window?.makeFirstResponder(field)
  }

  private func layoutField() {
    guard let field, var mark = session.editing else { return }
    let viewport = viewport
    field.font = .systemFont(ofSize: mark.fontSize * viewport.zoom, weight: .semibold)
    let ink = mark.filled ? mark.contrast : mark.color.nsColor
    field.textColor = ink
    field.drawsBackground = mark.filled
    field.backgroundColor = mark.color.nsColor
    (field.currentEditor() as? NSTextView)?.insertionPointColor = ink
    mark.text = field.stringValue + "  "
    let frame = viewport.toView(mark.frame)
    // NSTextFieldCell insets its text by two points.
    field.frame = CGRect(
      x: frame.minX - 2, y: frame.minY, width: max(frame.width + 8, 60), height: frame.height + 2)
  }

  private func endEditing(cancelled: Bool) {
    guard let field else { return }
    self.field = nil
    let text = field.stringValue
    field.delegate = nil
    window?.makeFirstResponder(self)
    field.removeFromSuperview()
    session.finishText(text, cancelled: cancelled)
  }

  func controlTextDidChange(_ notification: Notification) { layoutField() }
  func controlTextDidEndEditing(_ notification: Notification) { endEditing(cancelled: false) }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.insertNewline(_:)): endEditing(cancelled: false)
    case #selector(NSResponder.cancelOperation(_:)): endEditing(cancelled: true)
    default: return false
    }
    return true
  }
}

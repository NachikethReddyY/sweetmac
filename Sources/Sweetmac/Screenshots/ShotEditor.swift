import AppKit
import Combine
import SwiftUI
import Vision

// MARK: - Document

enum ShotTool: String, CaseIterable, Identifiable {
  case select, arrow, line, rectangle, highlight, spotlight, step, text, pixelate, redact, crop
  var id: String { rawValue }

  var title: String {
    switch self {
    case .select: return "Select"
    case .arrow: return "Arrow"
    case .line: return "Line or strikethrough"
    case .highlight: return "Highlight text"
    case .spotlight: return "Spotlight"
    case .step: return "Numbered step"
    case .pixelate: return "Pixelate"
    case .rectangle: return "Rectangle"
    case .redact: return "Redact"
    case .text: return "Text"
    case .crop: return "Crop"
    }
  }

  var symbol: String {
    switch self {
    case .select: return "cursorarrow"
    case .arrow: return "arrow.up.right"
    case .line: return "line.diagonal"
    case .highlight: return "highlighter"
    case .spotlight: return "flashlight.on.fill"
    case .step: return "1.circle"
    case .pixelate: return "checkerboard.rectangle"
    case .rectangle: return "rectangle"
    case .redact: return "rectangle.fill"
    case .text: return "textformat"
    case .crop: return "crop"
    }
  }

  /// Single-letter shortcut, active while the canvas has focus.
  var key: String {
    switch self {
    case .select: return "v"
    case .arrow: return "a"
    case .line: return "l"
    case .highlight: return "h"
    case .spotlight: return "s"
    case .step: return "n"
    case .pixelate: return "p"
    case .rectangle: return "r"
    case .redact: return "x"
    case .text: return "t"
    case .crop: return "c"
    }
  }
}

extension ShotTool {
  var help: String {
    self == .pixelate
      ? "Pixelate (P). Use Redact for passwords and other secrets."
      : "\(title) (\(key.uppercased()))"
  }
}

enum ShotColor: String, CaseIterable, Identifiable {
  case red, yellow, green, blue, black, white
  var id: String { rawValue }

  var nsColor: NSColor {
    switch self {
    case .red: return NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)
    case .yellow: return NSColor(srgbRed: 1, green: 0.80, blue: 0, alpha: 1)
    case .green: return NSColor(srgbRed: 0.16, green: 0.76, blue: 0.30, alpha: 1)
    case .blue: return NSColor(srgbRed: 0.04, green: 0.48, blue: 1, alpha: 1)
    case .black: return NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    case .white: return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }
  }
}

enum ShotSize: CGFloat, CaseIterable, Identifiable {
  case small = 3, medium = 5, large = 8
  var id: CGFloat { rawValue }
  var title: String {
    switch self {
    case .small: return "Small"
    case .medium: return "Medium"
    case .large: return "Large"
    }
  }
}

/// One annotation. All geometry is in source-image pixels with the origin at the top left.
struct ShotMark: Identifiable, Equatable {
  /// Raw values match the tool that draws each kind.
  enum Kind: String {
    case arrow, line, rectangle, highlight, spotlight, step, text, pixelate, redact

    var hasColor: Bool { ![.redact, .pixelate, .spotlight].contains(self) }
    var hasSize: Bool { ![.redact, .highlight, .spotlight].contains(self) }
  }

  var id = UUID()
  var kind: Kind
  var start: CGPoint
  var end: CGPoint
  var color: ShotColor = .red
  /// Stroke width in pixels. Text derives its font size from it.
  var width: CGFloat = 5
  var text = ""
  /// Shown by a numbered step.
  var number = 1
  /// Lines of text covered by a highlight. Empty highlights the whole box.
  var lines: [CGRect] = []
  /// Highlights lighten a dark capture instead of tinting it.
  var isOnDark = false

  /// Radius of a numbered step.
  var radius: CGFloat { width * 2.8 }
  /// Side of one pixelated block.
  var block: CGFloat { max(width * 2.4, 6) }

  var fontSize: CGFloat { width * 6 }

  var attributedText: NSAttributedString {
    NSAttributedString(
      string: text,
      attributes: [
        .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
        .foregroundColor: color.nsColor,
      ])
  }

  var frame: CGRect {
    switch kind {
    case .text: return CGRect(origin: start, size: attributedText.size())
    case .step:
      return CGRect(
        x: start.x - radius, y: start.y - radius, width: radius * 2, height: radius * 2)
    default: return CGRect(from: start, to: end)
    }
  }

  /// Draggable points: both ends of an arrow, or the four corners of a box.
  var handles: [CGPoint] {
    switch kind {
    case .arrow, .line: return [start, end]
    case .rectangle, .redact, .highlight, .spotlight, .pixelate:
      return [start, end, CGPoint(x: start.x, y: end.y), CGPoint(x: end.x, y: start.y)]
    case .text, .step: return []
    }
  }

  mutating func moveHandle(_ index: Int, to point: CGPoint) {
    switch index {
    case 0: start = point
    case 1: end = point
    case 2: (start.x, end.y) = (point.x, point.y)
    case 3: (end.x, start.y) = (point.x, point.y)
    default: break
    }
  }

  func moved(by delta: CGSize) -> ShotMark {
    var copy = self
    copy.start = CGPoint(x: start.x + delta.width, y: start.y + delta.height)
    copy.end = CGPoint(x: end.x + delta.width, y: end.y + delta.height)
    copy.lines = lines.map { $0.offsetBy(dx: delta.width, dy: delta.height) }
    return copy
  }

  func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
    let reach = tolerance + width / 2
    switch kind {
    case .arrow, .line: return ShotGeometry.distance(from: point, toSegment: start, end) <= reach
    case .rectangle, .spotlight:
      return frame.insetBy(dx: -reach, dy: -reach).contains(point)
        && !frame.insetBy(dx: reach, dy: reach).contains(point)
    case .redact, .text, .highlight, .step, .pixelate:
      return frame.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
    }
  }
}

struct ShotDocument: Equatable {
  var marks: [ShotMark] = []
  /// Region kept on export, in source pixels. Cropping never discards the source.
  var crop: CGRect
  var backdrop = ShotBackdrop()
  /// Size of the export relative to the capture's own pixels.
  var scale: CGFloat = 1

  /// Pixelation replaces the capture itself, so it always sits below every other mark.
  var layered: [ShotMark] {
    marks.filter { $0.kind == .pixelate } + marks.filter { $0.kind != .pixelate }
  }

  func mark(at point: CGPoint, tolerance: CGFloat) -> ShotMark? {
    layered.last { $0.contains(point, tolerance: tolerance) }
  }
}

struct ShotHistory {
  private(set) var present: ShotDocument
  private var past: [ShotDocument] = []
  private var future: [ShotDocument] = []

  init(_ document: ShotDocument) { present = document }

  var canUndo: Bool { !past.isEmpty }
  var canRedo: Bool { !future.isEmpty }

  mutating func commit(_ document: ShotDocument) {
    guard document != present else { return }
    past.append(present)
    present = document
    future.removeAll()
  }

  mutating func undo() {
    guard let previous = past.popLast() else { return }
    future.append(present)
    present = previous
  }

  mutating func redo() {
    guard let next = future.popLast() else { return }
    past.append(present)
    present = next
  }
}

// MARK: - Geometry

extension CGRect {
  fileprivate init(from a: CGPoint, to b: CGPoint) {
    self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
  }
}

/// Which side of a rect is being dragged on each axis: -1 min, 0 neither, 1 max.
struct ShotEdge: Equatable {
  var x: Int
  var y: Int
}

enum ShotGeometry {
  static func clamp(_ point: CGPoint, to rect: CGRect) -> CGPoint {
    CGPoint(
      x: min(max(point.x, rect.minX), rect.maxX), y: min(max(point.y, rect.minY), rect.maxY))
  }

  static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x
    let dy = b.y - a.y
    let length = dx * dx + dy * dy
    let t = length == 0 ? 0 : min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / length, 0), 1)
    return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
  }

  /// Shift-drag: the end point that makes a square.
  static func square(from start: CGPoint, to end: CGPoint) -> CGPoint {
    let side = min(abs(end.x - start.x), abs(end.y - start.y))
    return CGPoint(
      x: start.x + (end.x < start.x ? -side : side), y: start.y + (end.y < start.y ? -side : side))
  }

  /// Shift-drag: the end point snapped to the nearest 45° direction.
  static func snapAngle(from start: CGPoint, to end: CGPoint) -> CGPoint {
    let step = CGFloat.pi / 4
    let angle = (atan2(end.y - start.y, end.x - start.x) / step).rounded() * step
    let length = hypot(end.x - start.x, end.y - start.y)
    return CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
  }

  /// Whole pixels, inside the image, and never empty.
  static func cropRect(_ rect: CGRect, in bounds: CGRect) -> CGRect? {
    let result = rect.integral.intersection(bounds)
    return result.isNull || result.width < 1 || result.height < 1 ? nil : result
  }

  static func edge(at point: CGPoint, of rect: CGRect, tolerance: CGFloat) -> ShotEdge? {
    guard rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { return nil }
    func side(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> Int {
      let toLow = abs(value - low)
      let toHigh = abs(value - high)
      guard min(toLow, toHigh) <= tolerance else { return 0 }
      return toLow < toHigh ? -1 : 1
    }
    let edge = ShotEdge(
      x: side(point.x, rect.minX, rect.maxX), y: side(point.y, rect.minY, rect.maxY))
    return edge.x == 0 && edge.y == 0 ? nil : edge
  }

  static func resize(_ rect: CGRect, edge: ShotEdge, to point: CGPoint) -> CGRect {
    CGRect(
      from: CGPoint(
        x: edge.x == -1 ? point.x : rect.minX, y: edge.y == -1 ? point.y : rect.minY),
      to: CGPoint(x: edge.x == 1 ? point.x : rect.maxX, y: edge.y == 1 ? point.y : rect.maxY))
  }

  /// Resizes at a fixed aspect ratio, holding the opposite side or corner still.
  static func resize(
    _ rect: CGRect, edge: ShotEdge, to point: CGPoint, ratio: CGFloat, in bounds: CGRect
  ) -> CGRect {
    func axis(
      _ side: Int, _ low: CGFloat, _ high: CGFloat, _ value: CGFloat, _ min: CGFloat, _ max: CGFloat
    ) -> (anchor: CGFloat, sign: CGFloat, length: CGFloat, room: CGFloat) {
      if side == 0 {
        let middle = (low + high) / 2
        return (middle, 0, 0, 2 * Swift.min(middle - min, max - middle))
      }
      let anchor = side == 1 ? low : high
      let sign: CGFloat = value >= anchor ? 1 : -1
      return (anchor, sign, abs(value - anchor), sign > 0 ? max - anchor : anchor - min)
    }
    let x = axis(edge.x, rect.minX, rect.maxX, point.x, bounds.minX, bounds.maxX)
    let y = axis(edge.y, rect.minY, rect.maxY, point.y, bounds.minY, bounds.maxY)
    let width = min(max(x.length, y.length * ratio), x.room, y.room * ratio)
    let size = CGSize(width: width.rounded(), height: (width / ratio).rounded())
    return CGRect(
      x: (x.anchor + (x.sign - 1) / 2 * size.width).rounded(),
      y: (y.anchor + (y.sign - 1) / 2 * size.height).rounded(),
      width: size.width, height: size.height)
  }

  /// The largest centered rect with the given aspect ratio.
  static func fit(_ ratio: CGFloat, in rect: CGRect) -> CGRect {
    let width = min(rect.width, rect.height * ratio)
    let size = CGSize(width: width.rounded(), height: (width / ratio).rounded())
    return CGRect(
      x: (rect.midX - size.width / 2).rounded(.down),
      y: (rect.midY - size.height / 2).rounded(.down), width: size.width, height: size.height)
  }

  /// The parts of `lines` that a highlight dragged over `box` covers.
  static func textLines(_ lines: [CGRect], in box: CGRect) -> [CGRect] {
    lines.compactMap { line in
      let hit = line.intersection(box)
      guard !hit.isNull, hit.height >= line.height * 0.4, hit.width >= 2 else { return nil }
      return CGRect(x: hit.minX, y: line.minY, width: hit.width, height: line.height)
        .insetBy(dx: -line.height * 0.12, dy: -line.height * 0.06)
    }
  }

  static func move(_ rect: CGRect, by delta: CGSize, in bounds: CGRect) -> CGRect {
    CGRect(
      x: min(max(rect.minX + delta.width, bounds.minX), bounds.maxX - rect.width),
      y: min(max(rect.minY + delta.height, bounds.minY), bounds.maxY - rect.height),
      width: rect.width, height: rect.height)
  }

  /// A filled arrow with a tapered shaft whose tip lands exactly on `end`.
  static func arrow(from start: CGPoint, to end: CGPoint, width: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let length = hypot(end.x - start.x, end.y - start.y)
    guard length > 0 else { return path }
    // Short arrows shrink as a whole so the head never overruns the tail.
    let head = min(width * 4.5, length * 0.7)
    let unit = head / 4.5
    let notch = length - head * 0.82
    path.addLines(between: [
      CGPoint(x: 0, y: -unit * 0.3), CGPoint(x: notch, y: -unit * 0.6),
      CGPoint(x: length - head, y: -unit * 1.9), CGPoint(x: length, y: 0),
      CGPoint(x: length - head, y: unit * 1.9), CGPoint(x: notch, y: unit * 0.6),
      CGPoint(x: 0, y: unit * 0.3),
    ])
    path.closeSubpath()
    var transform = CGAffineTransform(translationX: start.x, y: start.y)
      .rotated(by: atan2(end.y - start.y, end.x - start.x))
    return path.copy(using: &transform) ?? path
  }
}

/// Maps source pixels to view points: fits `visible` in the view, never above actual size.
struct ShotViewport: Equatable {
  let visible: CGRect
  let zoom: CGFloat
  let frame: CGRect

  init(visible: CGRect, in size: CGSize, pixelsPerPoint: CGFloat, padding: CGFloat = 28) {
    self.visible = visible
    let fit = min(
      max(size.width - padding * 2, 1) / visible.width,
      max(size.height - padding * 2, 1) / visible.height)
    zoom = min(fit, 1 / pixelsPerPoint)
    let fitted = CGSize(width: visible.width * zoom, height: visible.height * zoom)
    frame = CGRect(
      x: ((size.width - fitted.width) / 2).rounded(),
      y: ((size.height - fitted.height) / 2).rounded(),
      width: fitted.width, height: fitted.height)
  }

  func toView(_ p: CGPoint) -> CGPoint {
    CGPoint(
      x: frame.minX + (p.x - visible.minX) * zoom, y: frame.minY + (p.y - visible.minY) * zoom)
  }

  func toImage(_ p: CGPoint) -> CGPoint {
    CGPoint(
      x: (p.x - frame.minX) / zoom + visible.minX, y: (p.y - frame.minY) / zoom + visible.minY)
  }

  func toView(_ r: CGRect) -> CGRect {
    CGRect(origin: toView(r.origin), size: CGSize(width: r.width * zoom, height: r.height * zoom))
  }
}

// MARK: - Rendering

enum ShotRenderer {
  /// The highest-resolution bitmap in `image`, at its native pixel size.
  static func bitmap(from image: NSImage) -> CGImage? {
    if let rep = image.representations.max(by: { $0.pixelsWide < $1.pixelsWide }),
      rep.pixelsWide > 0, rep.pixelsHigh > 0
    {
      if let bitmap = rep as? NSBitmapImageRep, let result = bitmap.cgImage { return result }
      var rect = CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh)
      if let result = rep.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
        return result
      }
    }
    return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
  }

  /// Flattens the document. Unless it is resized, one source pixel is always one output pixel.
  /// `unit` is the number of pixels per unit of padding, corner radius and shadow.
  static func render(_ source: CGImage, document: ShotDocument, unit: CGFloat = 1) -> CGImage? {
    guard var image = renderContent(source, document: document) else { return nil }
    if document.backdrop.background != nil {
      let layout = ShotBackdropLayout(
        content: CGSize(width: image.width, height: image.height), backdrop: document.backdrop,
        unit: unit)
      guard let framed = compose(image, backdrop: document.backdrop, layout: layout) else {
        return nil
      }
      image = framed
    }
    let size = scaled(CGSize(width: image.width, height: image.height), by: document.scale)
    if size.width == CGFloat(image.width), size.height == CGFloat(image.height) { return image }
    return resample(image, to: size)
  }

  static func scaled(_ size: CGSize, by scale: CGFloat) -> CGSize {
    CGSize(
      width: max((size.width * scale).rounded(), 1), height: max((size.height * scale).rounded(), 1))
  }

  private static func renderContent(_ source: CGImage, document: ShotDocument) -> CGImage? {
    let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
    guard let crop = ShotGeometry.cropRect(document.crop, in: bounds) else { return nil }
    if document.marks.isEmpty { return crop == bounds ? source : source.cropping(to: crop) }

    guard let context = makeContext(like: source, size: crop.size) else { return nil }
    // Match the document's top-left origin.
    context.translateBy(x: 0, y: crop.height)
    context.scaleBy(x: 1, y: -1)
    context.translateBy(x: -crop.minX, y: -crop.minY)
    context.interpolationQuality = .none
    drawImage(source, in: bounds, context: context)
    draw(document.layered, source: source, in: context)
    return context.makeImage()
  }

  static func makeContext(like source: CGImage, size: CGSize) -> CGContext? {
    func make(_ space: CGColorSpace, bits: Int) -> CGContext? {
      CGContext(
        data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: bits,
        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    if let space = source.colorSpace, space.model == .rgb,
      let context = make(space, bits: source.bitsPerComponent > 8 ? 16 : 8) ?? make(space, bits: 8)
    {
      return context
    }
    return make(CGColorSpace(name: CGColorSpace.sRGB)!, bits: 8)
  }

  /// Draws an image upright in a context whose origin is at the top left.
  static func drawImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
    context.saveGState()
    context.translateBy(x: rect.minX, y: rect.maxY)
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(origin: .zero, size: rect.size))
    context.restoreGState()
  }

  /// Draws marks in top-left pixel coordinates. The canvas and export share this.
  static func draw(_ marks: [ShotMark], source: CGImage, in context: CGContext) {
    let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
    for mark in marks where mark.kind == .pixelate { pixelate(mark, source: source, in: context) }
    // Overlapping spotlights light their combined area. Other marks stay bright on top.
    let lights = marks.filter { $0.kind == .spotlight }.map { rounded($0.frame, $0.width * 2) }
    if let first = lights.first {
      let lit = lights.dropFirst().reduce(first) { $0.union($1) }
      context.saveGState()
      context.setFillColor(CGColor(gray: 0, alpha: 0.6))
      context.addPath(CGPath(rect: bounds, transform: nil).subtracting(lit))
      context.fillPath()
      context.restoreGState()
    }
    marks.forEach { draw($0, in: context) }
  }

  /// Replaces an area with blocks averaged from the capture, leaving none of its own pixels.
  private static func pixelate(_ mark: ShotMark, source: CGImage, in context: CGContext) {
    let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
    guard let area = ShotGeometry.cropRect(mark.frame, in: bounds) else { return }
    let grid = CGSize(
      width: max((area.width / mark.block).rounded(), 1),
      height: max((area.height / mark.block).rounded(), 1))
    guard let cropped = source.cropping(to: area), let blocks = resample(cropped, to: grid) else {
      return
    }
    context.saveGState()
    context.setShouldAntialias(false)
    context.setBlendMode(.copy)
    context.interpolationQuality = .none
    drawImage(blocks, in: area, context: context)
    context.restoreGState()
  }

  private static func draw(_ mark: ShotMark, in context: CGContext) {
    context.saveGState()
    defer { context.restoreGState() }
    let color = mark.color.nsColor.cgColor
    switch mark.kind {
    case .arrow:
      context.setFillColor(color)
      context.setStrokeColor(color)
      context.setLineJoin(.round)
      context.setLineWidth(mark.width * 0.2)
      context.addPath(ShotGeometry.arrow(from: mark.start, to: mark.end, width: mark.width))
      context.drawPath(using: .fillStroke)
    case .line:
      context.setStrokeColor(color)
      context.setLineWidth(mark.width)
      context.setLineCap(.round)
      context.move(to: mark.start)
      context.addLine(to: mark.end)
      context.strokePath()
    case .highlight:
      context.setBlendMode(mark.isOnDark ? .screen : .multiply)
      context.setFillColor(color.copy(alpha: 0.4) ?? color)
      // One path, so lines that touch don't double up.
      let boxes = (mark.lines.isEmpty ? [mark.frame] : mark.lines)
        .map { rounded($0, min($0.height * 0.15, mark.width * 1.5)) }
      context.addPath(boxes.dropFirst().reduce(boxes[0]) { $0.union($1) })
      context.fillPath()
    case .step:
      context.setFillColor(color)
      context.fillEllipse(in: mark.frame)
      let digits = String(mark.number)
      let label = NSAttributedString(
        string: digits,
        attributes: [
          .font: NSFont.systemFont(
            ofSize: mark.radius * (digits.count < 3 ? 1.15 : 0.85), weight: .bold),
          .foregroundColor: [.yellow, .white].contains(mark.color) ? NSColor.black : .white,
        ])
      let size = label.size()
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
      label.draw(at: CGPoint(x: mark.start.x - size.width / 2, y: mark.start.y - size.height / 2))
      NSGraphicsContext.restoreGraphicsState()
    case .pixelate, .spotlight: break  // Drawn before the other marks.
    case .rectangle:
      let frame = mark.frame
      let radius = min(mark.width, frame.width / 2, frame.height / 2)
      context.setStrokeColor(color)
      context.setLineWidth(mark.width)
      context.addPath(
        CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
      context.strokePath()
    case .redact:
      // Snapped outward with no antialiasing, so no edge pixel keeps any original content.
      context.setShouldAntialias(false)
      context.setBlendMode(.copy)
      context.setFillColor(NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1).cgColor)
      context.fill(mark.frame.integral)
    case .text:
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
      mark.attributedText.draw(at: mark.start)
      NSGraphicsContext.restoreGraphicsState()
    }
  }
}

// MARK: - Session

@MainActor
final class ShotSession: ObservableObject {
  let source: CGImage?
  /// Backing scale of the capture: 2 for a Retina screenshot.
  let pixelsPerPoint: CGFloat

  @Published private(set) var history: ShotHistory
  /// Uncommitted state while a drag is in progress.
  @Published var draft: ShotDocument?
  @Published var pendingCrop: CGRect?
  @Published var selection: ShotMark.ID?
  @Published private(set) var tool = ShotTool.arrow
  @Published private(set) var color = ShotColor.red
  @Published private(set) var size = ShotSize.medium
  /// The text mark being typed. It is hidden from the canvas while its field is on screen.
  @Published var editing: ShotMark?

  /// Set by the canvas: commits the open text field, if any.
  var endTextEditing: () -> Void = {}
  private var toolBeforeCrop = ShotTool.arrow
  @Published private var highlightColor = ShotColor.yellow
  @Published private(set) var showsBackgrounds = false
  /// Width over height that the crop is held to, if any.
  @Published private(set) var cropRatio: CGFloat?
  /// Lines of text found in the capture, for highlights to snap to.
  var textLines: [CGRect] = []
  private var textSearch: Task<Void, Never>?

  init(image: NSImage) {
    let source = ShotRenderer.bitmap(from: image)
    self.source = source
    let width = CGFloat(source?.width ?? 1)
    let height = CGFloat(source?.height ?? 1)
    pixelsPerPoint = image.size.width > 0 ? max(width / image.size.width, 0.1) : 1
    history = ShotHistory(
      ShotDocument(crop: CGRect(x: 0, y: 0, width: width, height: height)))
  }

  var bounds: CGRect {
    CGRect(x: 0, y: 0, width: source?.width ?? 1, height: source?.height ?? 1)
  }
  var document: ShotDocument { draft ?? history.present }
  /// Crop mode reveals the whole capture so an earlier crop can be widened again.
  var content: CGRect { pendingCrop == nil ? document.crop : bounds }
  /// Everything on the canvas, in source pixels. A background extends past the capture.
  var visible: CGRect {
    guard let layout = backdropLayout else { return content }
    return CGRect(
      x: content.minX - layout.card.minX, y: content.minY - layout.card.minY,
      width: layout.size.width, height: layout.size.height)
  }
  /// Nil without a background, and while cropping.
  var backdropLayout: ShotBackdropLayout? {
    guard pendingCrop == nil, document.backdrop.background != nil else { return nil }
    return ShotBackdropLayout(
      content: document.crop.size, backdrop: document.backdrop, unit: strokeUnit)
  }
  /// Pixels per unit of stroke. Large captures are shown scaled down, so their marks grow to match.
  var strokeUnit: CGFloat { max(pixelsPerPoint, max(bounds.width, bounds.height) / 1000) }
  var strokeWidth: CGFloat { size.rawValue * strokeUnit }
  /// Export size before resizing.
  var fullSize: CGSize { backdropLayout?.size ?? (pendingCrop ?? document.crop).integral.size }
  var outputSize: CGSize { ShotRenderer.scaled(fullSize, by: document.scale) }
  /// The kind of mark the style controls apply to.
  var styledKind: ShotMark.Kind? {
    editing?.kind ?? (tool == .select ? selectedMark?.kind : ShotMark.Kind(rawValue: tool.rawValue))
  }
  var currentColor: ShotColor {
    (editing ?? selectedMark)?.color ?? (tool == .highlight ? highlightColor : color)
  }
  var selectedMark: ShotMark? { document.marks.first { $0.id == selection } }

  func setTool(_ next: ShotTool) {
    guard next != tool else { return }
    endTextEditing()
    commitCrop()
    if next == .crop {
      toolBeforeCrop = tool
      pendingCrop = document.crop
    }
    selection = nil
    draft = nil
    tool = next
    if next == .highlight { findText() }
  }

  func setColor(_ next: ShotColor) {
    if styledKind == .highlight { highlightColor = next } else { color = next }
    editing?.color = next
    updateSelected { if $0.kind.hasColor { $0.color = next } }
  }

  func setSize(_ next: ShotSize) {
    size = next
    editing?.width = strokeWidth
    updateSelected { if $0.kind.hasSize { $0.width = strokeWidth } }
  }

  private func updateSelected(_ change: (inout ShotMark) -> Void) {
    var next = history.present
    guard let index = next.marks.firstIndex(where: { $0.id == selection }) else { return }
    change(&next.marks[index])
    history.commit(next)
  }

  func commit(_ document: ShotDocument) {
    draft = nil
    history.commit(document)
  }

  func commitDraft() {
    if let draft { commit(draft) }
  }

  func finishText(_ text: String, cancelled: Bool = false) {
    guard var mark = editing else { return }
    editing = nil
    guard !cancelled else { return }
    mark.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var next = history.present
    if let index = next.marks.firstIndex(where: { $0.id == mark.id }) {
      if mark.text.isEmpty { next.marks.remove(at: index) } else { next.marks[index] = mark }
    } else if !mark.text.isEmpty {
      next.marks.append(mark)
    }
    commit(next)
  }

  /// A new mark for the current tool.
  func newMark(at point: CGPoint) -> ShotMark? {
    guard let kind = ShotMark.Kind(rawValue: tool.rawValue) else { return nil }
    var mark = ShotMark(
      kind: kind, start: point, end: point, color: currentColor, width: strokeWidth)
    // Spotlight corners don't follow the stroke size.
    if !kind.hasSize { mark.width = ShotSize.medium.rawValue * strokeUnit }
    mark.number = history.present.marks.filter { $0.kind == .step }.count + 1
    return mark
  }

  /// Snaps a highlight to the text under it and picks a blend that stays readable.
  func fitted(_ mark: ShotMark) -> ShotMark {
    guard mark.kind == .highlight else { return mark }
    var mark = mark
    mark.lines = ShotGeometry.textLines(textLines, in: mark.frame)
    mark.isOnDark = isDark(mark.frame)
    return mark
  }

  private func isDark(_ rect: CGRect) -> Bool {
    guard let area = ShotGeometry.cropRect(rect, in: bounds),
      let cropped = source?.cropping(to: area),
      let context = CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { return false }
    context.interpolationQuality = .medium
    context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return (context.data?.load(as: UInt8.self) ?? 255) < 90
  }

  private func findText() {
    guard textSearch == nil, let source else { return }
    textSearch = Task { [weak self] in
      let lines = await Task.detached(priority: .userInitiated) { () -> [CGRect] in
        let request = VNRecognizeTextRequest()
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: source).perform([request])
        let width = CGFloat(source.width)
        let height = CGFloat(source.height)
        return (request.results ?? []).map { line in
          let box = line.boundingBox
          return CGRect(
            x: box.minX * width, y: (1 - box.maxY) * height, width: box.width * width,
            height: box.height * height)
        }
      }.value
      self?.textLines = lines
    }
  }

  // MARK: Background and size

  func toggleBackgrounds() {
    endTextEditing()
    applyCrop()
    showsBackgrounds.toggle()
  }

  func setBackground(_ id: String?) {
    var next = document.backdrop
    next.background = id
    setBackdrop(next)
  }

  /// `live` previews a value while its slider moves, without adding an undo step.
  func setBackdrop(_ backdrop: ShotBackdrop, live: Bool = false) {
    endTextEditing()
    applyCrop()
    var next = history.present
    next.backdrop = backdrop
    if live { draft = next } else { commit(next) }
  }

  func setScale(_ scale: CGFloat) {
    guard scale.isFinite else { return }
    var next = history.present
    next.scale = min(max(scale, 0.05), 2)
    commit(next)
  }

  func setCropRatio(_ ratio: CGFloat?) {
    cropRatio = ratio
    if let ratio, let crop = pendingCrop { pendingCrop = ShotGeometry.fit(ratio, in: crop) }
  }

  /// Types an exact crop size, keeping the top left corner where it fits.
  func setCropSize(width: CGFloat? = nil, height: CGFloat? = nil) {
    guard let crop = pendingCrop else { return }
    var size = CGSize(width: width ?? crop.width, height: height ?? crop.height)
    if let cropRatio {
      if width != nil { size.height = size.width / cropRatio } else { size.width = size.height * cropRatio }
      let fit = min(1, bounds.width / max(size.width, 1), bounds.height / max(size.height, 1))
      size = CGSize(width: size.width * fit, height: size.height * fit)
    }
    size.width = min(max(size.width.rounded(), 1), bounds.width)
    size.height = min(max(size.height.rounded(), 1), bounds.height)
    pendingCrop = ShotGeometry.move(CGRect(origin: crop.origin, size: size), by: .zero, in: bounds)
  }

  func resetCrop() {
    cropRatio = nil
    pendingCrop = bounds
  }

  func deleteSelection() {
    var next = history.present
    next.marks.removeAll { $0.id == selection }
    // Close the gap a deleted step leaves in the sequence.
    var number = 0
    for index in next.marks.indices where next.marks[index].kind == .step {
      number += 1
      next.marks[index].number = number
    }
    selection = nil
    commit(next)
  }

  private func commitCrop() {
    guard let pendingCrop else { return }
    self.pendingCrop = nil
    cropRatio = nil
    var next = history.present
    next.crop = ShotGeometry.cropRect(pendingCrop, in: bounds) ?? next.crop
    commit(next)
  }

  func applyCrop() {
    guard tool == .crop else { return }
    commitCrop()
    tool = toolBeforeCrop
  }

  func cancelCrop() {
    pendingCrop = nil
    cropRatio = nil
    applyCrop()
  }

  func undo() { step { $0.undo() } }
  func redo() { step { $0.redo() } }

  private func step(_ change: (inout ShotHistory) -> Void) {
    draft = nil
    selection = nil
    change(&history)
    if tool == .crop { pendingCrop = history.present.crop }
  }

  /// Commits anything in progress and flattens to an image at the capture's own resolution.
  func export() -> NSImage? {
    endTextEditing()
    applyCrop()
    draft = nil
    guard let source, let output = ShotRenderer.render(source, document: history.present, unit: strokeUnit)
    else {
      return nil
    }
    let rep = NSBitmapImageRep(cgImage: output)
    rep.size = CGSize(
      width: CGFloat(output.width) / pixelsPerPoint, height: CGFloat(output.height) / pixelsPerPoint
    )
    let image = NSImage(size: rep.size)
    image.addRepresentation(rep)
    return image
  }
}

// MARK: - Editor

/// Annotates one capture. Give the view a new `.id` to load a different image.
struct ShotEditor: View {
  @StateObject private var session: ShotSession
  @State private var exportFailed = false
  @State private var showsStylePopover = false
  @State private var showsResize = false
  /// When the image was last copied, while the button still says so.
  @State private var copied: Date?
  private let onCopy: (NSImage) -> Void
  private let onSave: (NSImage) -> Void
  private let onPin: (NSImage) -> Void

  init(
    image: NSImage, onCopy: @escaping (NSImage) -> Void, onSave: @escaping (NSImage) -> Void,
    onPin: @escaping (NSImage) -> Void
  ) {
    _session = StateObject(wrappedValue: ShotSession(image: image))
    self.onCopy = onCopy
    self.onSave = onSave
    self.onPin = onPin
  }

  /// Shows an existing session, for previews and tests.
  init(session: ShotSession) {
    _session = StateObject(wrappedValue: session)
    onCopy = { _ in }
    onSave = { _ in }
    onPin = { _ in }
  }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      if session.source == nil {
        ContentUnavailableView(
          "Can’t open this screenshot", systemImage: "photo",
          description: Text("Take the screenshot again.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        HStack(spacing: 0) {
          if session.showsBackgrounds {
            ShotBackgroundPanel(session: session)
            Divider()
          }
          ShotCanvas(session: session)
            .overlay(alignment: .bottomTrailing) { if session.tool != .crop { dimensions } }
            .overlay(alignment: .bottom) { if session.tool != .crop { dragHandle } }
        }
        if session.tool == .crop {
          Divider()
          cropBar
        }
      }
    }
    .frame(minWidth: 780, minHeight: 420)
    .alert("Couldn’t create the image", isPresented: $exportFailed) {
      Button("OK", role: .cancel) {}
    } message: {
      Text("Your edits are still here. Try again.")
    }
  }

  private var toolbar: some View {
    HStack(spacing: 8) {
      HStack(spacing: 1) {
        ForEach(ShotTool.allCases) { tool in
          ShotToolButton(
            title: tool.title, symbol: tool.symbol, help: tool.help, isOn: session.tool == tool
          ) { session.setTool(tool) }
        }
        ShotToolButton(
          title: "Background", symbol: "photo.artframe", help: "Background (B)",
          isOn: session.showsBackgrounds
        ) { session.toggleBackgrounds() }
      }
      Divider().frame(height: 20)
      if let kind = session.styledKind, kind.hasColor || kind.hasSize {
        ViewThatFits(in: .horizontal) {
          style(kind)
          styleButton(kind)
        }
        .layoutPriority(1)
      }
      Spacer(minLength: 0)
      HStack(spacing: 2) {
        ShotToolButton(title: "Undo", symbol: "arrow.uturn.backward", help: "Undo (⌘Z)") {
          session.undo()
        }
        .keyboardShortcut(shortcut("z"))
        .disabled(!session.history.canUndo || session.editing != nil)
        ShotToolButton(title: "Redo", symbol: "arrow.uturn.forward", help: "Redo (⇧⌘Z)") {
          session.redo()
        }
        .keyboardShortcut(shortcut("z", [.command, .shift]))
        .disabled(!session.history.canRedo || session.editing != nil)
      }
      Divider().frame(height: 20)
      ShotToolButton(title: "Pin", symbol: "pin", help: "Pin to screen (⌘P)") { export(onPin) }
        .keyboardShortcut("p")
      Button("Save") { export(onSave) }
        .keyboardShortcut("s")
        .help("Save (⌘S)")
      Button {
        export {
          onCopy($0)
          copied = Date()
          NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: "Copied"])
        }
      } label: {
        // Both are laid out, so the button keeps its width as they swap.
        ZStack {
          Text("Copy").opacity(copied == nil ? 1 : 0)
          Label("Copied", systemImage: "checkmark").opacity(copied == nil ? 0 : 1)
        }
      }
      .buttonStyle(.borderedProminent)
      .tint(copied == nil ? nil : .green)
      .keyboardShortcut(shortcut("c"))
      .help("Copy (⌘C)")
      .animation(.easeOut(duration: 0.15), value: copied == nil)
      .task(id: copied) {
        guard copied != nil else { return }
        try? await Task.sleep(for: .seconds(1.6))
        if !Task.isCancelled { copied = nil }
      }
    }
    .disabled(session.source == nil)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, 12)
    .frame(height: 48)
    .background(.bar)
  }

  /// The style controls folded into one button, for narrow windows.
  private func styleButton(_ kind: ShotMark.Kind) -> some View {
    Button { showsStylePopover = true } label: {
      HStack(spacing: 5) {
        if kind.hasColor {
          Circle().fill(Color(nsColor: session.currentColor.nsColor))
            .overlay(Circle().strokeBorder(.primary.opacity(0.2)))
            .frame(width: 14, height: 14)
        } else {
          Image(systemName: "lineweight")
        }
        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
          .foregroundStyle(.secondary)
      }
      .frame(width: 38, height: 28)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Color and size")
    .accessibilityLabel("Color and size")
    .popover(isPresented: $showsStylePopover, arrowEdge: .bottom) { style(kind).padding(10) }
  }

  private func style(_ kind: ShotMark.Kind) -> some View {
    let target = session.editing ?? session.selectedMark
    let color = session.currentColor
    let width = target?.width ?? session.strokeWidth
    return HStack(spacing: 10) {
      if kind.hasColor { HStack(spacing: 2) {
        ForEach(ShotColor.allCases) { choice in
          Button { session.setColor(choice) } label: {
            Circle()
              .fill(Color(nsColor: choice.nsColor))
              .overlay(Circle().strokeBorder(.primary.opacity(0.2)))
              .frame(width: 14, height: 14)
              .padding(3)
              .overlay(
                Circle().strokeBorder(.primary.opacity(color == choice ? 0.8 : 0), lineWidth: 1.5)
              )
              .frame(width: 24, height: 28)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(choice.rawValue.capitalized)
          .accessibilityLabel(choice.rawValue.capitalized)
          .accessibilityAddTraits(color == choice ? .isSelected : [])
        }
      } }
      if kind.hasSize { HStack(spacing: 2) {
        ForEach(ShotSize.allCases) { choice in
          let isOn = abs(width - choice.rawValue * session.strokeUnit) < 0.01
          Button { session.setSize(choice) } label: {
            Capsule()
              .fill(.primary)
              .frame(width: 14, height: choice.rawValue * 0.8)
              .frame(width: 26, height: 28)
              .background(.primary.opacity(isOn ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(choice.title)
          .accessibilityLabel(choice.title)
          .accessibilityAddTraits(isOn ? .isSelected : [])
        }
      } }
    }
    .fixedSize()
  }

  private var dragHandle: some View {
    Label("Drag me", systemImage: "hand.draw")
      .font(.caption.weight(.medium))
      .padding(.horizontal, 12)
      .padding(.vertical, 5)
      .background(.regularMaterial, in: Capsule())
      .overlay(Capsule().strokeBorder(.primary.opacity(0.12)))
      .contentShape(Capsule())
      .onDrag {
        commitField()
        guard let image = session.export() else { return NSItemProvider() }
        return ScreenshotController.shared.dragProvider(image)
      }
      .help("Drag the edited image into another app")
      .padding(8)
  }

  private var dimensions: some View {
    Button { showsResize = true } label: {
      HStack(spacing: 5) {
        Text(verbatim: "\(Int(session.outputSize.width)) × \(Int(session.outputSize.height)) px")
        Image(systemName: "arrow.up.left.and.arrow.down.right").imageScale(.small)
      }
      .font(.caption.monospacedDigit())
      .foregroundStyle(.secondary)
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .background(.regularMaterial, in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .help("Resize the exported image")
    .popover(isPresented: $showsResize, arrowEdge: .top) { resize }
    .padding(8)
  }

  private var resize: some View {
    let full = session.fullSize
    return VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        ShotPixelField(title: "Width", value: session.outputSize.width) {
          session.setScale($0 / full.width)
        }
        Text(verbatim: "×").foregroundStyle(.secondary)
        ShotPixelField(title: "Height", value: session.outputSize.height) {
          session.setScale($0 / full.height)
        }
        Text("px").foregroundStyle(.secondary)
      }
      HStack(spacing: 6) {
        ForEach([25, 50, 75, 100, 200], id: \.self) { percent in
          Button("\(percent)%") { session.setScale(CGFloat(percent) / 100) }
            .disabled(abs(session.document.scale * 100 - CGFloat(percent)) < 0.01)
        }
      }
      .controlSize(.small)
    }
    .padding(14)
  }

  private var cropBar: some View {
    let crop = session.pendingCrop ?? session.bounds
    return HStack(spacing: 8) {
      Picker("Aspect ratio", selection: Binding { session.cropRatio } set: { session.setCropRatio($0) })
      {
        Text("Freeform").tag(CGFloat?.none)
        Text("Original").tag(CGFloat?.some(session.bounds.width / session.bounds.height))
        Divider()
        ForEach(ShotBackdrop.Ratio.allCases.filter { $0.value != nil }) {
          Text($0.rawValue).tag($0.value)
        }
      }
      .labelsHidden()
      .frame(width: 120)
      ShotPixelField(title: "Width", value: crop.width) { session.setCropSize(width: $0) }
      Text(verbatim: "×").foregroundStyle(.secondary)
      ShotPixelField(title: "Height", value: crop.height) { session.setCropSize(height: $0) }
      Text("px").foregroundStyle(.secondary)
      Spacer()
      Button("Reset") { session.resetCrop() }
        .disabled(crop == session.bounds && session.cropRatio == nil)
      Button("Cancel") { session.cancelCrop() }
      Button("Apply") {
        commitField()
        session.applyCrop()
      }
      .buttonStyle(.borderedProminent)
    }
    .padding(.horizontal, 12)
    .frame(height: 44)
    .background(.bar)
  }

  /// While text is being typed, ⌘C and ⌘Z belong to the text field.
  private func shortcut(
    _ key: KeyEquivalent, _ modifiers: EventModifiers = .command
  ) -> KeyboardShortcut? {
    session.editing == nil ? KeyboardShortcut(key, modifiers: modifiers) : nil
  }

  /// Buttons don't take focus, so a size still being typed has to be committed by hand.
  private func commitField() {
    if session.tool == .crop { NSApp.keyWindow?.makeFirstResponder(nil) }
  }

  private func export(_ action: (NSImage) -> Void) {
    commitField()
    if let image = session.export() { action(image) } else { exportFailed = true }
  }
}

/// A whole number of pixels, applied on Return or when focus leaves the field.
private struct ShotPixelField: View {
  let title: String
  let value: CGFloat
  let onCommit: (CGFloat) -> Void

  var body: some View {
    TextField(
      title,
      value: Binding { Int(value) } set: { if $0 > 0, $0 != Int(value) { onCommit(CGFloat($0)) } },
      format: .number.grouping(.never)
    )
    .textFieldStyle(.roundedBorder)
    .multilineTextAlignment(.trailing)
    .monospacedDigit()
    .frame(width: 64)
    .labelsHidden()
    .accessibilityLabel(title)
  }
}

private struct ShotToolButton: View {
  let title: String
  let symbol: String
  let help: String
  var isOn = false
  let action: () -> Void
  @State private var hovering = false
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(isOn ? Color.white : .primary.opacity(isEnabled ? 0.85 : 0.3))
        .frame(width: 30, height: 28)
        .background(
          isOn ? Color.accentColor : .primary.opacity(hovering && isEnabled ? 0.08 : 0),
          in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .help(help)
    .accessibilityLabel(title)
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }
}

// MARK: - Canvas

private struct ShotCanvas: NSViewRepresentable {
  @ObservedObject var session: ShotSession

  func makeNSView(context: Context) -> ShotCanvasView { ShotCanvasView(session: session) }
  func updateNSView(_ view: ShotCanvasView, context: Context) { view.refresh() }
}

@MainActor
final class ShotCanvasView: NSView, NSTextFieldDelegate {
  private enum Drag {
    case draw(ShotMark)
    case place(ShotMark, from: CGPoint)
    case move(ShotMark, from: CGPoint)
    case handle(ShotMark, Int)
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

  init(session: ShotSession) {
    self.session = session
    super.init(frame: .zero)
    session.endTextEditing = { [weak self] in self?.endEditing(cancelled: false) }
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
    ShotViewport(visible: session.visible, in: bounds.size, pixelsPerPoint: session.pixelsPerPoint)
  }
  /// Eight view points, in source pixels, so targets feel the same at any zoom.
  private var tolerance: CGFloat { 8 / viewport.zoom }

  func refresh() {
    layoutField()
    needsDisplay = true
    window?.invalidateCursorRects(for: self)
  }

  override func layout() {
    super.layout()
    layoutField()
  }

  override func resetCursorRects() {
    switch session.tool {
    case .select: addCursorRect(bounds, cursor: .arrow)
    case .text: addCursorRect(viewport.toView(session.content), cursor: .iBeam)
    default: addCursorRect(viewport.toView(session.content), cursor: .crosshair)
    }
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
      ShotRenderer.drawImage(preview, in: viewport.frame, context: context)
    }
    context.saveGState()
    context.addPath(
      ShotRenderer.rounded(
        viewport.toView(session.content), (layout?.radius ?? 0) * viewport.zoom))
    context.clip()
    context.translateBy(x: viewport.frame.minX, y: viewport.frame.minY)
    context.scaleBy(x: viewport.zoom, y: viewport.zoom)
    context.translateBy(x: -viewport.visible.minX, y: -viewport.visible.minY)
    ShotRenderer.draw(
      session.document.layered.filter { $0.id != session.editing?.id }, source: source, in: context)
    context.restoreGState()

    if let crop = session.pendingCrop { drawCrop(viewport.toView(crop), viewport, context) }
    if let mark = session.selectedMark { drawSelection(mark, viewport, context) }
  }

  /// The capture resampled once per layout, so dragging doesn't rescale a 5K image each frame.
  private func preview(of source: CGImage, viewport: ShotViewport) -> CGImage? {
    let backing = window?.backingScaleFactor ?? 2
    let size = CGSize(
      width: max((viewport.frame.width * backing).rounded(), 1),
      height: max((viewport.frame.height * backing).rounded(), 1))
    let layout = session.backdropLayout
    let backdrop = layout == nil ? nil : session.document.backdrop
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
    let raw = viewport.toImage(convert(event.locationInWindow, from: nil))
    let point = ShotGeometry.clamp(raw, to: session.content)
    let onImage = session.content.contains(raw)

    switch session.tool {
    case .select:
      if let mark = session.selectedMark,
        let index = mark.handles.firstIndex(where: {
          hypot($0.x - raw.x, $0.y - raw.y) <= tolerance
        })
      {
        drag = .handle(mark, index)
        return
      }
      let hit = session.document.mark(at: raw, tolerance: tolerance)
      session.selection = hit?.id
      guard let hit else { return }
      if hit.kind == .text, event.clickCount == 2 {
        beginEditing(hit)
      } else {
        drag = .move(hit, from: raw)
      }
    case .step:
      guard onImage, let mark = session.newMark(at: point) else { return }
      drag = .place(mark, from: point)
      place(mark)
    case .arrow, .line, .rectangle, .highlight, .spotlight, .pixelate, .redact:
      guard onImage, let mark = session.newMark(at: point) else { return }
      drag = .draw(mark)
    case .text:
      guard onImage else { return }
      if let hit = session.document.mark(at: raw, tolerance: 0), hit.kind == .text {
        beginEditing(hit)
      } else {
        var mark = ShotMark(
          kind: .text, start: point, end: point, color: session.color, width: session.strokeWidth)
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

  override func mouseDragged(with event: NSEvent) {
    guard let drag else { return }
    let raw = viewport.toImage(convert(event.locationInWindow, from: nil))
    let point = ShotGeometry.clamp(raw, to: session.content)
    let shift = event.modifierFlags.contains(.shift)
    let isLongEnough = { (start: CGPoint) in
      hypot(point.x - start.x, point.y - start.y) * self.viewport.zoom >= 4
    }

    switch drag {
    case .draw(var mark):
      mark.end = point
      if shift {
        mark.end =
          mark.kind == .arrow || mark.kind == .line
          ? ShotGeometry.snapAngle(from: mark.start, to: point)
          : ShotGeometry.square(from: mark.start, to: point)
      } else if mark.kind == .line, abs(point.y - mark.start.y) < abs(point.x - mark.start.x) * 0.04 {
        // Almost level lines straighten, so striking through text takes one casual drag.
        mark.end.y = mark.start.y
      }
      var next = session.history.present
      if isLongEnough(mark.start) { next.marks.append(session.fitted(mark)) }
      session.draft = next
    case .place(let mark, let from):
      place(mark.moved(by: CGSize(width: point.x - from.x, height: point.y - from.y)))
    case .move(let mark, let from):
      replace(mark.moved(by: CGSize(width: raw.x - from.x, height: raw.y - from.y)))
    case .handle(var mark, let index):
      mark.moveHandle(index, to: point)
      replace(session.fitted(mark))
    case .cropNew(let from, let original):
      let ratio = session.cropRatio ?? (shift ? 1 : nil)
      let rect =
        ratio.map {
          ShotGeometry.resize(
            CGRect(origin: from, size: .zero), edge: ShotEdge(x: 1, y: 1), to: point, ratio: $0,
            in: session.bounds)
        } ?? CGRect(from: from, to: point)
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
    guard drag != nil else { return }
    drag = nil
    session.commitDraft()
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

  override func keyDown(with event: NSEvent) {
    guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
      return super.keyDown(with: event)
    }
    switch event.keyCode {
    case 53: cancelOperation(nil)
    case 36 where session.tool == .crop, 76 where session.tool == .crop: session.applyCrop()
    case 51 where session.selection != nil, 117 where session.selection != nil:
      session.deleteSelection()
    default:
      let key = event.charactersIgnoringModifiers?.lowercased()
      if drag == nil, let tool = ShotTool.allCases.first(where: { $0.key == key }) {
        session.setTool(tool)
      } else if drag == nil, key == "b" {
        session.toggleBackgrounds()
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
    } else if session.tool == .crop {
      session.cancelCrop()
    } else if session.selection != nil {
      session.selection = nil
    } else {
      nextResponder?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: sender)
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
    field.textColor = mark.color.nsColor
    (field.currentEditor() as? NSTextView)?.insertionPointColor = mark.color.nsColor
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

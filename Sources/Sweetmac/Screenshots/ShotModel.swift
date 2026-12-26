import AppKit

// MARK: - Document

enum ShotTool: String, CaseIterable, Identifiable {
  case select, crop, arrow, line, rectangle, pen, text, step, highlight, spotlight, magnify
  case pixelate, redact, ruler, extract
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
    case .pen: return "Freehand"
    case .magnify: return "Magnifier"
    case .ruler: return "Ruler"
    case .extract: return "Copy text or QR code"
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
    case .pen: return "scribble"
    case .magnify: return "plus.magnifyingglass"
    case .ruler: return "ruler"
    case .extract: return "text.viewfinder"
    }
  }

  /// Tools that get a divider before them in the toolbar.
  var startsGroup: Bool { [.arrow, .highlight, .ruler].contains(self) }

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
    case .pen: return "d"
    case .magnify: return "m"
    case .ruler: return "u"
    case .extract: return "e"
    }
  }
}

extension ShotTool {
  var help: String {
    self == .pixelate
      ? "Pixelate, blur or erase (P). Use Redact for passwords and other secrets."
      : "\(title) (\(key.uppercased()))"
  }
}

enum ShotColor: String, CaseIterable, Identifiable, Codable {
  case red, orange, yellow, green, blue, purple, black, white
  var id: String { rawValue }

  var nsColor: NSColor {
    switch self {
    case .red: return NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)
    case .orange: return NSColor(srgbRed: 1, green: 0.55, blue: 0, alpha: 1)
    case .purple: return NSColor(srgbRed: 0.69, green: 0.32, blue: 0.87, alpha: 1)
    case .yellow: return NSColor(srgbRed: 1, green: 0.80, blue: 0, alpha: 1)
    case .green: return NSColor(srgbRed: 0.16, green: 0.76, blue: 0.30, alpha: 1)
    case .blue: return NSColor(srgbRed: 0.04, green: 0.48, blue: 1, alpha: 1)
    case .black: return NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    case .white: return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }
  }
}

enum ShotSize: CGFloat, CaseIterable, Identifiable, Codable {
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

enum ShotArrow: String, CaseIterable, Codable {
  case tapered = "Tapered", open = "Open", double = "Double"
}

/// How a covered area is hidden.
enum ShotHide: String, CaseIterable, Codable {
  case pixelate = "Pixelate", blur = "Blur", erase = "Erase"
}

/// The options of one tool, remembered between captures.
struct ShotStyle: Codable, Equatable {
  var color = ShotColor.red
  var size = ShotSize.medium
  var arrow = ShotArrow.tapered
  var oval = false
  var filled = false
  var hide = ShotHide.pixelate
  var textOnly = false
  var magnification: CGFloat = 2
  var dim: CGFloat = 0.6
  /// The ruler reads in points rather than pixels.
  var inPoints = false

  static func standard(for tool: ShotTool) -> ShotStyle {
    var style = ShotStyle()
    if tool == .highlight { style.color = .yellow }
    return style
  }
}

/// One annotation. All geometry is in source-image pixels with the origin at the top left.
struct ShotMark: Identifiable, Equatable {
  /// Raw values match the tool that draws each kind.
  enum Kind: String {
    case arrow, line, rectangle, pen, highlight, spotlight, magnify, step, text, pixelate, redact, ruler

    var hasColor: Bool { ![.redact, .pixelate, .spotlight].contains(self) }
    var hasSize: Bool { ![.redact, .highlight, .spotlight, .magnify].contains(self) }
    /// Covers part of the capture, so it sits under every other mark.
    var hides: Bool { self == .pixelate || self == .redact }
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
  var arrow = ShotArrow.tapered
  var oval = false
  /// Fills a rectangle, or puts a plate behind text.
  var filled = false
  var hide = ShotHide.pixelate
  var dim: CGFloat = 0.6
  var magnification: CGFloat = 2
  /// Offset of a magnifier's lens from the spot it enlarges.
  var lens = CGSize.zero
  /// How far the middle of an arrow or line is pulled off straight.
  var bend = CGSize.zero
  /// A freehand stroke.
  var points: [CGPoint] = []
  /// Pixels per unit a ruler reads in: 1 for pixels, the backing scale for points.
  var measureScale: CGFloat = 1

  /// Radius of a numbered step.
  var radius: CGFloat { width * 2.8 }
  /// Side of one pixelated block.
  var block: CGFloat { max(width * 2.4, 6) }

  var fontSize: CGFloat { width * 6 }

  var isLinear: Bool { kind == .arrow || kind == .line }
  var middle: CGPoint {
    CGPoint(x: (start.x + end.x) / 2 + bend.width, y: (start.y + end.y) / 2 + bend.height)
  }
  /// The quadratic control point that carries the curve through `middle`.
  var control: CGPoint {
    CGPoint(x: (start.x + end.x) / 2 + bend.width * 2, y: (start.y + end.y) / 2 + bend.height * 2)
  }
  var length: CGFloat { hypot(end.x - start.x, end.y - start.y) }
  var measurement: String {
    "\(Int((length / max(measureScale, 0.1)).rounded())) \(measureScale > 1 ? "pt" : "px")"
  }
  var lensCenter: CGPoint { CGPoint(x: start.x + lens.width, y: start.y + lens.height) }
  var sourceFrame: CGRect {
    CGRect(x: start.x - length, y: start.y - length, width: length * 2, height: length * 2)
  }
  /// Black or white, whichever reads on the mark's color.
  var contrast: NSColor { [.yellow, .white, .orange].contains(color) ? .black : .white }

  var attributedText: NSAttributedString {
    NSAttributedString(
      string: text,
      attributes: [
        .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
        .foregroundColor: filled ? contrast : color.nsColor,
      ])
  }

  var frame: CGRect {
    switch kind {
    case .text: return CGRect(origin: start, size: attributedText.size())
    case .pen:
      guard let first = points.first else { return CGRect(from: start, to: end) }
      return points.reduce(CGRect(origin: first, size: .zero)) {
        $0.union(CGRect(origin: $1, size: .zero))
      }
    case .magnify:
      let radius = length * magnification
      return CGRect(
        x: lensCenter.x - radius, y: lensCenter.y - radius, width: radius * 2, height: radius * 2)
    case .step:
      return CGRect(
        x: start.x - radius, y: start.y - radius, width: radius * 2, height: radius * 2)
    default: return CGRect(from: start, to: end)
    }
  }

  /// Draggable points: both ends of an arrow, or the four corners of a box.
  var handles: [CGPoint] {
    switch kind {
    case .arrow, .line: return [start, end, middle]
    case .ruler: return [start, end]
    case .magnify: return [end]
    case .rectangle, .redact, .highlight, .spotlight, .pixelate:
      return [start, end, CGPoint(x: start.x, y: end.y), CGPoint(x: end.x, y: start.y)]
    case .text, .step, .pen: return []
    }
  }

  mutating func moveHandle(_ index: Int, to point: CGPoint) {
    // A magnifier has only its radius, and a line's third handle bends it.
    switch kind == .magnify ? 1 : isLinear && index == 2 ? 4 : index {
    case 0: start = point
    case 1: end = point
    case 2: (start.x, end.y) = (point.x, point.y)
    case 3: (end.x, start.y) = (point.x, point.y)
    case 4:
      bend = CGSize(width: point.x - (start.x + end.x) / 2, height: point.y - (start.y + end.y) / 2)
      // Close to straight is straight.
      if hypot(bend.width, bend.height) < length * 0.03 { bend = .zero }
    default: break
    }
  }

  func moved(by delta: CGSize) -> ShotMark {
    var copy = self
    copy.start = CGPoint(x: start.x + delta.width, y: start.y + delta.height)
    copy.end = CGPoint(x: end.x + delta.width, y: end.y + delta.height)
    copy.lines = lines.map { $0.offsetBy(dx: delta.width, dy: delta.height) }
    copy.points = points.map { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) }
    return copy
  }

  func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
    let reach = tolerance + width / 2
    switch kind {
    case .arrow, .line:
      let curve = (0...24).map { step -> CGPoint in
        let t = CGFloat(step) / 24
        let u = 1 - t
        return CGPoint(
          x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
          y: u * u * start.y + 2 * u * t * control.y + t * t * end.y)
      }
      return ShotGeometry.distance(from: point, toPath: curve) <= reach
    case .ruler: return ShotGeometry.distance(from: point, toSegment: start, end) <= reach
    case .pen: return ShotGeometry.distance(from: point, toPath: points) <= reach
    case .magnify:
      return hypot(point.x - lensCenter.x, point.y - lensCenter.y)
        <= length * magnification + tolerance
        || hypot(point.x - start.x, point.y - start.y) <= length + tolerance
    case .rectangle, .spotlight:
      if filled { return frame.insetBy(dx: -reach, dy: -reach).contains(point) }
      if oval, kind == .rectangle {
        let ring = CGPath(ellipseIn: frame, transform: nil)
          .copy(strokingWithWidth: reach * 2, lineCap: .round, lineJoin: .round, miterLimit: 1)
        return ring.contains(point)
      }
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

  /// Keeps numbered steps in sequence.
  mutating func renumber() {
    var number = 0
    for index in marks.indices where marks[index].kind == .step {
      number += 1
      marks[index].number = number
    }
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

  static func distance(from p: CGPoint, toPath points: [CGPoint]) -> CGFloat {
    guard let first = points.first else { return .infinity }
    return zip(points, points.dropFirst()).reduce(hypot(p.x - first.x, p.y - first.y)) {
      min($0, distance(from: p, toSegment: $1.0, $1.1))
    }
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

/// Maps source pixels to view points. Without a zoom it fits `visible` in the view, never above
/// actual size; with one it centers `center`, keeping the picture from drifting off the view.
struct ShotViewport: Equatable {
  let visible: CGRect
  let zoom: CGFloat
  let frame: CGRect

  init(
    visible: CGRect, in size: CGSize, pixelsPerPoint: CGFloat, padding: CGFloat = 28,
    zoom: CGFloat? = nil, center: CGPoint? = nil
  ) {
    self.visible = visible
    let fit = min(
      max(size.width - padding * 2, 1) / visible.width,
      max(size.height - padding * 2, 1) / visible.height)
    let scale = zoom ?? min(fit, 1 / pixelsPerPoint)
    self.zoom = scale
    let fitted = CGSize(width: visible.width * scale, height: visible.height * scale)
    let focus = zoom == nil ? nil : center
    func origin(_ view: CGFloat, _ length: CGFloat, _ offset: CGFloat?) -> CGFloat {
      guard let offset, length > view - padding * 2 else { return ((view - length) / 2).rounded() }
      return min(max(view / 2 - offset * scale, view - padding - length), padding).rounded()
    }
    frame = CGRect(
      x: origin(size.width, fitted.width, focus.map { $0.x - visible.minX }),
      y: origin(size.height, fitted.height, focus.map { $0.y - visible.minY }),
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

extension ShotMark {
  /// The size button that matches this mark's stroke.
  func sizeChoice(_ unit: CGFloat) -> ShotSize? {
    ShotSize.allCases.first { abs(width - $0.rawValue * unit) < 0.01 }
  }
}

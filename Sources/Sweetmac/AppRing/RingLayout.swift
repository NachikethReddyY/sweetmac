import SwiftUI

enum RingStyle: String, CaseIterable { case ring = "Ring", list = "List" }

/// Where each app goes and which one a point means. Points are measured from the top left of the
/// space the ring is drawn in, which stays the same size while typing narrows it.
struct RingLayout: Equatable {
  /// One tile of the ring. Angles are clockwise from the top, in radians.
  struct Wedge: Equatable {
    let angle: CGFloat
    /// How far it turns. Each is a little wider than the turn to the next, so they overlap.
    let step: CGFloat
    let inner: CGFloat
    let outer: CGFloat
    let icon: CGFloat

    /// Somewhere along the middle of it, from the centre of the ring. 0 is the inner edge, 1 the outer.
    func point(_ depth: CGFloat) -> CGPoint {
      let r = inner + (outer - inner) * depth
      return CGPoint(x: sin(angle) * r, y: -cos(angle) * r)
    }
  }

  static let margin: CGFloat = 28
  /// More than this many need a second ring.
  static let oneRing = 16
  private static let widest = 30 * CGFloat.pi / 180
  private static let radii: [(inner: CGFloat, outer: CGFloat)] = [(80, 176), (180, 268)]
  static let row: CGFloat = 36
  static let listWidth: CGFloat = 248

  let style: RingStyle
  let count: Int
  let scale: CGFloat
  /// The space to draw in, big enough for every app.
  let size: CGSize
  private(set) var wedges: [Wedge] = []
  /// Rows in each column of the list.
  private(set) var rows = 1

  /// `count` apps are left of the `total` it opened with. `room` is the screen.
  init(style: RingStyle, count: Int, of total: Int, scale wanted: CGFloat, room: CGSize) {
    self.style = style
    self.count = count
    switch style {
    case .ring:
      let side = 2 * (Self.radii[total > Self.oneRing ? 1 : 0].outer + Self.margin)
      scale = min(wanted, min(room.width, room.height) / side)
      size = CGSize(width: side * scale, height: side * scale)
      let inside = Self.inside(count)
      wedges = Self.ring(inside, 0, scale) + Self.ring(count - inside, 1, scale)
    case .list:
      // As many rows as fit, then another column, and only then smaller.
      let pad = 2 * Self.margin
      let tall = max(1, Int((room.height / wanted - pad) / Self.row))
      let widest = max(1, Int((room.width / wanted - pad) / Self.listWidth))
      let columns = min(widest, (max(total, 1) + tall - 1) / tall)
      let rows = max(1, (total + columns - 1) / columns)
      let full = CGSize(width: CGFloat(columns) * Self.listWidth + pad, height: CGFloat(rows) * Self.row + pad)
      scale = min(wanted, room.width / full.width, room.height / full.height)
      size = CGSize(width: full.width * scale, height: full.height * scale)
      self.rows = rows
    }
  }

  /// How many go on the inner ring.
  static func inside(_ count: Int) -> Int { count <= oneRing ? count : min(oneRing, max(12, count - 28)) }

  private static func ring(_ count: Int, _ number: Int, _ scale: CGFloat) -> [Wedge] {
    guard count > 0 else { return [] }
    let (inner, outer) = radii[number]
    // The same width of tile on both rings, with a gap left before the first.
    let step = min(number == 0 ? widest : widest * 0.62, 346 * .pi / 180 / (CGFloat(count) + 0.2))
    let icon = min(46, (inner + (outer - inner) * 0.62) * step * 0.82)
    return (0..<count).map {
      Wedge(angle: CGFloat($0) * step, step: step, inner: inner * scale, outer: outer * scale, icon: icon * scale)
    }
  }

  var centre: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2) }

  /// The card behind the list.
  var card: CGRect {
    let columns = (max(count, 1) + rows - 1) / rows
    return CGRect(
      x: Self.margin * scale, y: Self.margin * scale, width: CGFloat(columns) * Self.listWidth * scale,
      height: CGFloat(min(max(count, 1), rows)) * Self.row * scale)
  }

  func cell(_ index: Int) -> CGRect {
    CGRect(
      x: card.minX + CGFloat(index / rows) * Self.listWidth * scale, y: card.minY + CGFloat(index % rows) * Self.row * scale,
      width: Self.listWidth * scale, height: Self.row * scale)
  }

  /// Closer to the centre than this is nothing.
  var still: CGFloat { 30 * scale }

  /// The app a point means. In the ring it is the direction from the centre that counts, however far
  /// out when `anywhere` is set; the centre itself is none.
  func index(at point: CGPoint, anywhere: Bool = false) -> Int? {
    guard count > 0 else { return nil }
    if style == .list { return (0..<count).first { cell($0).contains(point) } }
    let x = point.x - centre.x, y = point.y - centre.y
    let away = hypot(x, y)
    guard away > still, anywhere || away < (wedges.map(\.outer).max() ?? 0) + Self.margin * scale else { return nil }
    let inside = Self.inside(count)
    let second = inside < count && away > (wedges[0].outer + wedges[inside].inner) / 2
    let first = second ? inside : 0, ring = second ? count - inside : inside
    let step = wedges[first].step
    var angle = atan2(x, -y)
    // Counted from the leading edge of the first tile.
    if angle < -step / 2 { angle += 2 * .pi }
    let at = Int(((angle + step / 2) / step).rounded(.down))
    if at < ring { return first + at }
    // In the gap, the nearer end counts when it is close.
    let past = angle - (CGFloat(ring) - 0.5) * step, before = 2 * .pi - step / 2 - angle
    guard min(past, before) < step * 0.75 else { return nil }
    return past < before ? first + ring - 1 : first
  }

  /// Centred on the pointer, but kept on the screen.
  static func frame(_ size: CGSize, near point: CGPoint, in screen: CGRect) -> CGRect {
    CGRect(
      x: max(screen.minX, min(point.x - size.width / 2, screen.maxX - size.width)),
      y: max(screen.minY, min(point.y - size.height / 2, screen.maxY - size.height)), width: size.width, height: size.height)
  }
}

/// A tile with rounded corners, drawn at its own angle around the middle of the space it is given.
struct WedgeShape: Shape {
  let wedge: RingLayout.Wedge
  /// From the middle of the ring to the top left of the rectangle drawn in.
  var origin = CGPoint.zero

  private func at(_ angle: CGFloat, _ radius: CGFloat) -> CGPoint {
    CGPoint(x: sin(angle) * radius - origin.x, y: -cos(angle) * radius - origin.y)
  }

  func path(in rect: CGRect) -> Path {
    drawn().offsetBy(dx: rect.minX, dy: rect.minY)
  }

  private func drawn() -> Path {
    let half = wedge.step * 0.6, from = wedge.angle - half, to = wedge.angle + half
    let round = min(9, wedge.inner * half * 0.5, (wedge.outer - wedge.inner) * 0.2)
    let turn = CGFloat.pi / 2
    var path = Path()
    let far = round / wedge.outer, near = round / wedge.inner
    path.move(to: at(from + far, wedge.outer))
    path.addArc(
      center: at(0, 0), radius: wedge.outer, startAngle: .radians(from + far - turn), endAngle: .radians(to - far - turn),
      clockwise: false)
    path.addQuadCurve(to: at(to, wedge.outer - round), control: at(to, wedge.outer))
    path.addLine(to: at(to, wedge.inner + round))
    path.addQuadCurve(to: at(to - near, wedge.inner), control: at(to, wedge.inner))
    path.addArc(
      center: at(0, 0), radius: wedge.inner, startAngle: .radians(to - near - turn), endAngle: .radians(from + near - turn),
      clockwise: true)
    path.addQuadCurve(to: at(from, wedge.inner + round), control: at(from, wedge.inner))
    path.addLine(to: at(from, wedge.outer - round))
    path.addQuadCurve(to: at(from + far, wedge.outer), control: at(from, wedge.outer))
    path.closeSubpath()
    return path
  }

  /// The smallest rectangle around it, measured from the middle of the ring.
  static func bounds(_ wedge: RingLayout.Wedge) -> CGRect {
    WedgeShape(wedge: wedge).drawn().boundingRect.insetBy(dx: -1, dy: -1).integral
  }
}

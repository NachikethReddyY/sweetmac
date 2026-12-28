import SwiftUI

/// Where a blob is between hiding in the island and hanging clear of it.
struct Blob: Equatable {
  var rect: CGRect
  var radius: CGFloat

  /// At 0 it is `home`, at 1 it is `out`. A spring may carry it a little past either.
  static func between(_ home: CGRect, _ out: CGRect, radius: CGFloat, at progress: CGFloat) -> Blob {
    let mix = { (a: CGFloat, b: CGFloat) in a + (b - a) * progress }
    let height = max(4, mix(home.height, out.height))
    // Drawn out along the way, as the neck pulls on it. A large card is too heavy for that.
    let pull = out.height < 60 ? 0.24 * sin(.pi * min(max(progress, 0), 1)) : 0
    let width = max(4, mix(home.width, out.width)) * (1 + pull)
    let middle = CGPoint(x: mix(home.midX, out.midX), y: mix(home.midY, out.midY))
    let rect = CGRect(x: middle.x - width / 2, y: middle.y - height / 2, width: width, height: height)
    return Blob(rect: rect, radius: min(max(2, mix(home.height / 2, radius)), height / 2, width / 2))
  }

  /// How far apart the two can be before the neck gives way. A card lets go sooner than a bead.
  var reach: CGFloat { min(18, radius * 1.35) * min(max(1 - (rect.height - 34) / 60, 0), 1) }
}

/// The blob and the liquid neck that ties it to the island's edge. Both come from the distance
/// between them alone, so the shape is right at any moment and can turn back halfway.
/// Across is measured from the middle of the frame, down from its top.
struct DropletShape: Shape {
  var blob: Blob
  /// The island's edge on the side the blob leaves from: left of the middle is negative.
  var edge: CGFloat
  var reachScale: CGFloat = 1

  func path(in frame: CGRect) -> Path {
    var path = Path(roundedRect: blob.rect, cornerRadius: blob.radius, style: .continuous)
    if let neck = neck() { path = path.union(neck) }
    return path.applying(CGAffineTransform(translationX: frame.midX, y: frame.minY))
  }

  /// From the island's edge to the near side of the blob.
  var gap: CGFloat { edge < 0 ? edge - blob.rect.maxX : blob.rect.minX - edge }

  /// The half width of the neck at its thinnest, and nothing once it has given way.
  var waist: CGFloat {
    let reach = blob.reach * reachScale
    guard reach > 0.5 else { return 0 }
    let pull = gap / reach
    return pull >= 1 ? 0 : blob.radius * 0.72 * pow(1 - max(pull, 0), 1.15)
  }

  private func neck() -> Path? {
    let reach = blob.reach * reachScale
    let radius = blob.radius
    let away = 2 * radius + gap
    guard reach > 0.5, away > 1, gap < reach * 1.4 else { return nil }
    let pull = max(gap / reach, 0)
    // Worked out as if it leaves to the right, then turned round for the left.
    let side: CGFloat = edge < 0 ? -1 : 1
    let middle = blob.rect.midY
    let centre = abs(edge) + gap + radius
    let start = abs(edge) - 1
    let point = { (x: CGFloat, y: CGFloat) in CGPoint(x: x * side, y: middle + y) }
    // Where the neck meets the blob: further round it while it is still mostly inside.
    let inside = acos(min(max((radius + gap - 2) / radius, -1), 1))
    let angle = max(inside, (56 - 20 * min(pull, 1)) * .pi / 180)
    let end = CGPoint(x: centre - radius * cos(angle), y: radius * sin(angle))
    let foot = min(radius * (1.05 - 0.35 * min(pull, 1)), end.y + 5)
    var path = Path()
    guard pull < 1 else {
      // It has snapped: each end draws back into its own side.
      let left = (1.4 - pull) / 0.4
      let tip = reach * 0.42 * left
      path.move(to: point(start, -foot * 0.7))
      path.addQuadCurve(to: point(start + 1 + tip, 0), control: point(start + 1, -1))
      path.addQuadCurve(to: point(start, foot * 0.7), control: point(start + 1, 1))
      path.closeSubpath()
      let near = centre - radius
      path.move(to: point(end.x, -end.y))
      path.addQuadCurve(to: point(near - tip * 0.6, 0), control: point(near + 1, -end.y * 0.35))
      path.addQuadCurve(to: point(end.x, end.y), control: point(near + 1, end.y * 0.35))
      path.closeSubpath()
      return path
    }
    // Halfway along, a curve is a quarter its ends and three quarters its handles.
    let handle = (waist - 0.25 * (foot + end.y) / 2) / 0.75
    let span = max(end.x - start, 0)
    path.move(to: point(start, -foot))
    path.addCurve(
      to: point(end.x, -end.y), control1: point(start + 1 + span * 0.3, -handle),
      control2: point(end.x - span * 0.3, -handle))
    path.addLine(to: point(end.x, end.y))
    path.addCurve(
      to: point(start, foot), control1: point(end.x - span * 0.3, handle),
      control2: point(start + 1 + span * 0.3, handle))
    path.closeSubpath()
    return path
  }
}

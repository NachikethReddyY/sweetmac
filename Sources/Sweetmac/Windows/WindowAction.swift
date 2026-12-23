import Foundation

/// Where a window can be put. Frames use AppKit coordinates, with y going up.
enum WindowAction: String, CaseIterable {
  case left, right, top, bottom
  case topLeft, topRight, bottomLeft, bottomRight
  case leftThird, centerThird, rightThird
  case maximize, almostMaximize, center

  var title: String {
    switch self {
    case .left: "Left Half"
    case .right: "Right Half"
    case .top: "Top Half"
    case .bottom: "Bottom Half"
    case .topLeft: "Top Left"
    case .topRight: "Top Right"
    case .bottomLeft: "Bottom Left"
    case .bottomRight: "Bottom Right"
    case .leftThird: "Left Third"
    case .centerThird: "Center Third"
    case .rightThird: "Right Third"
    case .maximize: "Maximize"
    case .almostMaximize: "Almost Maximize"
    case .center: "Center"
    }
  }

  /// Halves go on to two thirds and then one third when chosen again.
  static let cycle: [CGFloat] = [1.0 / 2, 2.0 / 3, 1.0 / 3]

  func frame(in area: CGRect, window: CGSize, gap: CGFloat = 0, step: Int = 0) -> CGRect {
    let share = Self.cycle[step % Self.cycle.count]
    // Fractions of the screen, measured from its top left.
    let unit: CGRect
    switch self {
    case .left: unit = CGRect(x: 0, y: 0, width: share, height: 1)
    case .right: unit = CGRect(x: 1 - share, y: 0, width: share, height: 1)
    case .top: unit = CGRect(x: 0, y: 0, width: 1, height: share)
    case .bottom: unit = CGRect(x: 0, y: 1 - share, width: 1, height: share)
    case .topLeft: unit = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
    case .topRight: unit = CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
    case .bottomLeft: unit = CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
    case .bottomRight: unit = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
    case .leftThird: unit = CGRect(x: 0, y: 0, width: 1.0 / 3, height: 1)
    case .centerThird: unit = CGRect(x: 1.0 / 3, y: 0, width: 1.0 / 3, height: 1)
    case .rightThird: unit = CGRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1)
    case .maximize: unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    case .almostMaximize: unit = CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9)
    case .center:
      let size = CGSize(width: min(window.width, area.width), height: min(window.height, area.height))
      return CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        .integral
    }
    // Half a gap inside each tile and half around the screen gives equal spacing everywhere.
    let inner = area.insetBy(dx: gap / 2, dy: gap / 2)
    return CGRect(
      x: inner.minX + unit.minX * inner.width, y: inner.maxY - unit.maxY * inner.height,
      width: unit.width * inner.width, height: unit.height * inner.height
    ).insetBy(dx: gap / 2, dy: gap / 2).integral
  }

  /// The half or corner in the direction the pointer moved, with y going up.
  static func toward(_ delta: CGSize, deadZone: CGFloat = 24) -> WindowAction? {
    guard hypot(delta.width, delta.height) >= deadZone else { return nil }
    let turns = atan2(delta.height, delta.width) / (2 * .pi)
    let order: [WindowAction] = [.right, .topRight, .top, .topLeft, .left, .bottomLeft, .bottom, .bottomRight]
    return order[(Int((turns * 8).rounded()) + 8) % 8]
  }

  /// Keys pressed while the trigger is held.
  static let keys: [Int: WindowAction] = [
    123: .left, 124: .right, 126: .top, 125: .bottom,
    32: .topLeft, 34: .topRight, 38: .bottomLeft, 40: .bottomRight,
    2: .leftThird, 3: .centerThird, 5: .rightThird,
    36: .maximize, 46: .almostMaximize, 8: .center,
  ]
}

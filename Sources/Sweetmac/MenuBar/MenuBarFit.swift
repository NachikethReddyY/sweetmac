import Foundation

/// Whether the items sit in an order that is safe to hide from: icons to hide, divider, chevron.
enum MenuBarOrder: Equatable {
  case ready
  /// The chevron would be pushed off the screen with the rest.
  case chevronLeft
  /// So would Sweetmac's own icon.
  case sweetmacLeft
  /// On macOS 27 icons between the divider and the chevron would go too.
  case apart
  /// The menu bar is covered or too full to show the items.
  case noRoom

  static func check(divider: CGRect?, spacers: [CGRect?] = [], chevron: CGRect?, own: CGRect?) -> MenuBarOrder {
    guard let divider, let chevron, abs(divider.midY - chevron.midY) < 10 else { return .noRoom }
    // Items macOS stacks under its own « button overlap, which is no order at all.
    if chevron.minX < divider.maxX - 4 { return .chevronLeft }
    // Sweetmac's icon may be on another screen's menu bar for a moment.
    if let own, abs(own.midY - divider.midY) < 10, own.midX <= divider.midX { return .sweetmacLeft }
    // An empty spacer may have no place of its own, so only the ones that do are looked at.
    let between = spacers.compactMap { $0 }
    if !spacers.isEmpty {
      let gap = chevron.minX - divider.maxX - between.reduce(0) { $0 + $1.width }
      if gap >= 16 || between.contains(where: { $0.midX < divider.midX || $0.midX > chevron.midX }) { return .apart }
    }
    return .ready
  }

  var title: String {
    switch self {
    case .ready: "Ready"
    case .chevronLeft: "The chevron is left of the line"
    case .sweetmacLeft: "Sweetmac is left of the line"
    case .apart: "The line is away from the chevron"
    case .noRoom: "The line isn't in the menu bar"
    }
  }

  var fix: String {
    switch self {
    case .ready: ""
    case .chevronLeft:
      "Hiding now would hide the chevron too. Hold ⌘ and drag the chevron to the right of the line, then try again."
    case .sweetmacLeft:
      "Sweetmac stays in reach. Hold ⌘ and drag its icon to the right of the chevron, then try again."
    case .apart:
      "Hold ⌘ and drag the line until it is directly left of the chevron. If that doesn't help, turn this off and on again."
    case .noRoom:
      "The menu bar may be covered or too full. Leave full screen or quit an app with a menu bar icon, then try again."
    }
  }
}

/// How long the divider has to be, and when to hide.
enum MenuBarFit {
  static let shown: CGFloat = 12
  static let step: CGFloat = 40
  /// The divider and three spacers.
  static let pieces = 4
  /// Room for the « button macOS 27 adds.
  static let overflow: CGFloat = 40

  /// Up to macOS 26: past the edge of the widest screen, since every screen shows the same items.
  static func length(for widths: [CGFloat]) -> CGFloat {
    min(10_000, max(500, (widths.max() ?? 1728) * 2))
  }

  /// A screen's menu bar. `start` is where the space right of the notch begins.
  struct Bar {
    var width: CGFloat
    var start: CGFloat = 0
  }

  /// macOS 27: enough to fill the menu bar that has the most room left of the chevron.
  static func target(right: CGFloat, bars: [Bar]) -> CGFloat {
    max(shown, (bars.map { $0.width - $0.start - right - overflow }.max() ?? 0).rounded(.down))
  }

  /// The longest a single piece may be, safely under half of the narrowest screen.
  static func limit(_ bars: [Bar]) -> CGFloat { ((bars.map(\.width).min() ?? 1440) * 0.45).rounded(.down) }

  /// Fills the first piece before the next, and never goes over what the pieces can hold.
  static func split(_ length: CGFloat, limit: CGFloat) -> [CGFloat] {
    (0..<pieces).map { min(limit, max(0, length - CGFloat($0) * limit)) }
  }

  /// Seconds until the icons should hide: nil is never, 0 is now. It waits while an icon is in use.
  static func wait(_ delay: Int, since shown: Date, now: Date, busy: Bool) -> TimeInterval? {
    guard delay > 0 else { return nil }
    let left = max(0, shown.addingTimeInterval(TimeInterval(delay)).timeIntervalSince(now))
    return busy ? max(2, left) : left
  }
}

import SwiftUI

enum SwitcherSize: String, CaseIterable {
  case small = "Small", medium = "Medium", large = "Large"

  /// The tallest a preview may be; more windows make it smaller.
  var preview: CGFloat { self == .small ? 104 : self == .medium ? 150 : 214 }
  var icon: CGFloat { self == .small ? 52 : self == .medium ? 72 : 96 }
}

/// Where the switcher's windows come from.
enum SwitcherScope: String, CaseIterable {
  case all = "Every desktop", desktop = "This desktop", screen = "This screen"
}

/// Where each window's card goes, worked out once when the list changes.
struct SwitcherLayout: Equatable {
  static let spacing: CGFloat = 4
  /// Around the picture inside its card.
  static let inset: CGFloat = 8
  /// The line under the picture, with the gap above it.
  static let caption: CGFloat = 28
  static let row = CGSize(width: 520, height: 36)

  /// The picture's or icon's height.
  var tile: CGFloat = 0
  var rows: [[Int]] = []
  var frames: [CGRect] = []
  /// Of everything, which is taller than the panel when `scrolls`.
  var size: CGSize = .zero
  var visible: CGSize = .zero
  var scrolls: Bool { size.height > visible.height + 0.5 }

  static func card(_ aspect: CGFloat, style: SwitcherStyle, tile: CGFloat) -> CGSize {
    switch style {
    case .thumbnails:
      // Wide enough for a title and the buttons, and no strip runs away with the row.
      CGSize(width: min(max(tile * aspect, 108), tile * 2.1) + inset * 2, height: tile + caption + inset * 2)
    case .icons: CGSize(width: tile + 40, height: tile + caption + inset * 2)
    case .list: row
    }
  }

  /// The largest cards, up to the chosen size, that all fit in `room`. Past the smallest readable
  /// size the list scrolls instead.
  static func fit(_ aspects: [CGFloat], style: SwitcherStyle, size: SwitcherSize, room: CGSize) -> SwitcherLayout {
    var tile = style == .thumbnails ? size.preview : style == .icons ? size.icon : row.height
    let least: CGFloat = style == .thumbnails ? 76 : style == .icons ? 40 : row.height
    func cards() -> [CGSize] { aspects.map { card($0, style: style, tile: tile) } }
    func tall(_ rows: Int) -> CGFloat {
      CGFloat(rows) * (card(1, style: style, tile: tile).height + spacing) - spacing
    }
    while tile > least, tall(SwitcherRules.rows(cards().map(\.width), into: room.width, spacing: spacing).count) > room.height {
      tile = max(least, tile - 4)
    }
    return place(cards(), tile: tile, style: style, room: room, within: nil)
  }

  /// The same cards, fewer of them, in the panel as it was. Searching must not make it jump about.
  func filtered(_ aspects: [CGFloat], style: SwitcherStyle) -> SwitcherLayout {
    Self.place(aspects.map { Self.card($0, style: style, tile: tile) }, tile: tile, style: style, room: visible, within: visible)
  }

  private static func place(
    _ cards: [CGSize], tile: CGFloat, style: SwitcherStyle, room: CGSize, within: CGSize?
  ) -> SwitcherLayout {
    let widths = cards.map(\.width)
    let rows = style == .list
      ? widths.indices.map { [$0] } : SwitcherRules.balanced(widths, into: room.width, spacing: spacing)
    let across = rows.map { row in row.map { widths[$0] }.reduce(0, +) + spacing * CGFloat(row.count - 1) }
    let height = cards.first?.height ?? 0
    let tall = max(0, CGFloat(rows.count) * (height + spacing) - spacing)
    let wide = max(within?.width ?? 0, across.max() ?? 0)
    let visible = within ?? CGSize(width: wide, height: min(tall, room.height))
    let size = CGSize(width: wide, height: max(tall, visible.height))
    var frames = [CGRect](repeating: .zero, count: cards.count)
    var y = (size.height - tall) / 2
    for (row, span) in zip(rows, across) {
      var x = (wide - span) / 2
      for index in row {
        frames[index] = CGRect(x: x, y: y, width: widths[index], height: height)
        x += widths[index] + spacing
      }
      y += height + spacing
    }
    return SwitcherLayout(tile: tile, rows: rows, frames: frames, size: size, visible: visible)
  }
}

/// Puts each card in the place already worked out for it, so nothing has to be measured.
struct PlacedCards: Layout {
  let frames: [CGRect]
  let size: CGSize

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { size }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (view, frame) in zip(subviews, frames) {
      view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
    }
  }
}

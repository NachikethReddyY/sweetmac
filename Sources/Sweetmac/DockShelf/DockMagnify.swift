import SwiftUI

/// The pointer over a shelf, and how much room the shelf's window has above the glass for what
/// it magnifies.
final class DockHover: ObservableObject {
  /// From the window's left edge. Nil while the pointer is elsewhere.
  @Published var lightGlass = false
  @Published var x: CGFloat?
  @Published var headroom: CGFloat = 0
  /// The window's width, which nothing magnified may pass.
  @Published var width: CGFloat = 0
  /// How large the item under the pointer gets. 1 leaves everything as it is.
  @Published var magnification: CGFloat = 1
}

extension DockGeometry {
  /// The Dock's own magnification, as a factor. `height` is the Dock's, whose icons are a little
  /// smaller than it is.
  static func magnification(on: Bool, largeSize: CGFloat, height: CGFloat) -> CGFloat {
    guard on else { return 1 }
    return min(2, max(1, largeSize / max(16, height - 14)))
  }

  /// How an item `distance` from the pointer grows, and how far it moves aside. Nearby items
  /// ease apart without ever passing each other, and the shelf's ends stay where they are.
  static func magnify(distance: CGFloat, magnification: CGFloat, height: CGFloat) -> (scale: CGFloat, shift: CGFloat) {
    let range = height * 1.8
    guard magnification > 1, abs(distance) < range else { return (1, 0) }
    let curve = cos(.pi * distance / (2 * range))
    return (
      1 + (magnification - 1) * curve * curve,
      (magnification - 1) * height * 0.12 * sin(.pi * distance / range))
  }
}

/// Grows upward out of the glass as the pointer nears, like an icon in the Dock.
private struct Magnified: ViewModifier {
  let limit: CGFloat
  @EnvironmentObject private var hover: DockHover
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// The middle in the window, and how much the shelf's own scaling stretches a point.
  @State private var middle: CGFloat = 0
  @State private var stretch: CGFloat = 1
  @State private var width: CGFloat = 0
  @State private var height: CGFloat = 64

  func body(content: Content) -> some View {
    let effect = hover.x.map {
      DockGeometry.magnify(distance: middle - $0, magnification: min(limit, hover.magnification), height: height)
    } ?? (1, 0)
    // At the ends it grows inward rather than off the shelf.
    let half = width * effect.scale / 2
    var shift = effect.shift
    if effect.scale > 1, hover.width > 2 * half {
      shift = min(max(middle + shift, half), hover.width - half) - middle
    }
    return content
      .scaleEffect(effect.scale, anchor: .bottom)
      .offset(x: shift / max(stretch, 0.01))
      // Eases in and out, but keeps right up with the pointer in between.
      .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hover.x == nil)
      // Read from the layout, which the effects above don't move.
      .background(
        GeometryReader { space in
          Color.clear.onChange(of: space.frame(in: .global), initial: true) { _, frame in
            middle = frame.midX
            width = frame.width
            stretch = space.size.width > 0 ? frame.width / space.size.width : 1
            height = DockGeometry.designHeight * stretch
          }
        }
      )
      .zIndex(effect.scale)
  }
}

extension View {
  /// `limit` holds back what is already large, which would otherwise cover its neighbours.
  func magnified(limit: CGFloat = 2) -> some View { modifier(Magnified(limit: limit)) }
}

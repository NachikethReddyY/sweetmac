import SwiftUI

struct RingView: View {
  @ObservedObject var ring: AppRing
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  var usesGlass = true

  var body: some View {
    let layout = ring.layout
    ZStack(alignment: .topLeading) {
      if layout.style == .ring {
        ForEach(Array(zip(ring.shown.indices, ring.shown)), id: \.1.id) { at, item in
          if layout.wedges.indices.contains(at) {
            RingTile(
              item: item, wedge: layout.wedges[at], size: layout.size, lifted: ring.highlighted == item.id,
              motion: ring.motion, speed: ring.speed, dealt: ring.dealt, order: at, count: layout.count, ring: ring,
              glass: usesGlass && !reduceTransparency
            )
            // Each lies on the one after it, like a hand of cards.
            .zIndex(ring.highlighted == item.id ? 1000 : Double(-at))
          }
        }
        RingName(name: ring.shown.first { $0.id == ring.highlighted }?.name ?? ring.query, scale: layout.scale,
          glass: usesGlass && !reduceTransparency)
          .position(layout.centre).zIndex(1001)
      } else {
        RingList(ring: ring, layout: layout, glass: usesGlass && !reduceTransparency)
      }
    }
    .frame(width: layout.size.width, height: layout.size.height)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("App Ring")
  }
}

extension View {
  /// Clear glass that takes on what is behind it, with just enough on top to read against.
  @ViewBuilder fileprivate func ringGlass<S: Shape>(_ shape: S, dark: Bool, glass: Bool, lifted: Bool = false) -> some View {
    background {
      ZStack {
        if !glass {
          shape.fill(Color(white: dark ? 0.17 : 0.94))
        } else if #available(macOS 26, *) {
          Color.clear.glassEffect(.regular, in: shape)
        } else {
          shape.fill(.ultraThinMaterial)
        }
        shape.fill(dark ? Color.black.opacity(0.24) : Color.white.opacity(0.3))
        shape.fill(Color.accentColor.opacity(lifted ? 0.42 : 0))
        shape.stroke(.white.opacity(lifted ? 0.8 : dark ? 0.22 : 0.5), lineWidth: lifted ? 1.25 : 0.75)
      }
    }
  }
}

/// A shadow around a shape and not under it, so it doesn't dull the glass.
private struct RingShadow<S: Shape>: View {
  let shape: S
  let radius: CGFloat

  var body: some View {
    Canvas { context, size in
      let path = shape.path(in: CGRect(origin: .zero, size: size).insetBy(dx: radius * 2, dy: radius * 2))
      context.clip(to: path, options: .inverse)
      context.addFilter(.shadow(color: .black.opacity(0.42), radius: radius, y: radius * 0.25))
      context.fill(path, with: .color(.black))
    }
    .padding(-radius * 2)
    .allowsHitTesting(false)
  }
}

private struct RingTile: View {
  let item: AppRing.Item
  let wedge: RingLayout.Wedge
  let size: CGSize
  let lifted: Bool
  let motion: RingMotion
  let speed: Double
  let dealt: Bool
  let order: Int
  let count: Int
  let ring: AppRing
  let glass: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let bounds = WedgeShape.bounds(wedge)
    let shape = WedgeShape(wedge: wedge, origin: bounds.origin)
    let middle = CGPoint(x: size.width / 2, y: size.height / 2)
    let icon = wedge.point(0.62), letter = wedge.point(0.17), heart = wedge.point(0.5)
    let about = UnitPoint(x: 0.5 + heart.x / size.width, y: 0.5 + heart.y / size.height)
    let motion = reduceMotion ? .fade : motion
    let away = !dealt
    ZStack {
      Image(nsImage: item.icon).resizable().interpolation(.high)
        .frame(width: wedge.icon, height: wedge.icon)
        .shadow(color: .black.opacity(0.25), radius: 2.5, y: 1)
        .opacity(item.running ? 1 : 0.55)
        .rotationEffect(.radians(wedge.angle))
        .position(x: icon.x - bounds.minX, y: icon.y - bounds.minY)
      if let text = item.letter {
        // Turned the other way up in the lower half, where M would read as W.
        let upright = cos(wedge.angle) < -0.2 ? wedge.angle + .pi : wedge.angle
        Text(text).font(.system(size: max(9, wedge.icon * 0.25), weight: .bold, design: .rounded))
          .foregroundStyle(.primary.opacity(0.85))
          .rotationEffect(.radians(upright))
          .position(x: letter.x - bounds.minX, y: letter.y - bounds.minY)
      }
    }
    .frame(width: bounds.width, height: bounds.height)
    .ringGlass(shape, dark: scheme == .dark, glass: glass, lifted: lifted)
    .background { RingShadow(shape: shape, radius: 8) }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(item.running ? item.name : "\(item.name), not open")
    .accessibilityAddTraits(lifted ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { ring.choose(item) }
    .position(x: middle.x + bounds.midX, y: middle.y + bounds.midY)
    .frame(width: size.width, height: size.height)
    // Up and out of the hand.
    .scaleEffect(lifted ? 1.07 : 1, anchor: about)
    .offset(x: lifted ? sin(wedge.angle) * 9 : 0, y: lifted ? -cos(wedge.angle) * 9 : 0)
    .animation(reduceMotion ? nil : .spring(duration: 0.18, bounce: 0.3), value: lifted)
    // From under the one before it.
    .scaleEffect(away && motion == .deal ? 0.4 : 1, anchor: about)
    .rotationEffect(.radians(away && motion == .deal ? -wedge.step : 0))
    .scaleEffect(away && motion == .bloom ? 0.55 : 1)
    .opacity(away ? 0 : 1)
    .animation(dealt ? arrival(motion) : nil, value: dealt)
  }

  /// All of them are down within half a second, however many there are.
  private func arrival(_ motion: RingMotion) -> Animation {
    switch motion {
    case .deal:
      .spring(duration: 0.3 / speed, bounce: 0.18).delay(Double(order) * min(0.022, 0.24 / Double(max(count, 1))) / speed)
    case .bloom: .spring(duration: 0.3 / speed, bounce: 0.28)
    case .fade: .easeOut(duration: 0.14 / speed)
    }
  }
}

/// The name of the chosen app, in the middle of the ring.
private struct RingName: View {
  let name: String
  let scale: CGFloat
  let glass: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Text(name.isEmpty ? " " : name)
      .font(.system(size: 13 * min(max(scale, 0.85), 1.3), weight: .semibold)).lineLimit(1).truncationMode(.middle)
      .padding(.horizontal, 12).padding(.vertical, 6)
      .frame(maxWidth: 146 * scale)
      .fixedSize(horizontal: false, vertical: true)
      .ringGlass(Capsule(), dark: scheme == .dark, glass: glass)
      .opacity(name.isEmpty ? 0 : 1)
      .accessibilityHidden(true)
  }
}

private struct RingList: View {
  @ObservedObject var ring: AppRing
  let layout: RingLayout
  let glass: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let scale = layout.scale, card = layout.card
    let shape = RoundedRectangle(cornerRadius: 16 * scale, style: .continuous)
    ZStack(alignment: .topLeading) {
      ForEach(Array(zip(ring.shown.indices, ring.shown)), id: \.1.id) { at, item in
        let cell = layout.cell(at)
        row(item, lifted: ring.highlighted == item.id, scale: scale)
          .frame(width: cell.width, height: cell.height)
          .offset(x: cell.minX - card.minX, y: cell.minY - card.minY)
      }
    }
    .frame(width: card.width, height: card.height, alignment: .topLeading)
    .padding(6 * scale)
    .ringGlass(shape, dark: scheme == .dark, glass: glass)
    .background { RingShadow(shape: shape, radius: 10) }
    .offset(x: card.minX - 6 * scale, y: card.minY - 6 * scale)
    .scaleEffect(ring.dealt || reduceMotion || ring.motion == .fade ? 1 : 0.92)
    .opacity(ring.dealt ? 1 : 0)
    .animation(ring.dealt ? .spring(duration: 0.22 / ring.speed, bounce: 0.15) : nil, value: ring.dealt)
  }

  private func row(_ item: AppRing.Item, lifted: Bool, scale: CGFloat) -> some View {
    HStack(spacing: 10 * scale) {
      Image(nsImage: item.icon).resizable().interpolation(.high).frame(width: 24 * scale, height: 24 * scale)
        .opacity(item.running ? 1 : 0.55)
      Text(item.name).font(.system(size: 13 * scale, weight: .medium)).lineLimit(1)
      Spacer(minLength: 0)
      if let letter = item.letter {
        Text(letter).font(.system(size: 11 * scale, weight: .semibold, design: .rounded))
          .frame(width: 22 * scale, height: 20 * scale)
          .background(Color.primary.opacity(0.1), in: .rect(cornerRadius: 6 * scale))
      }
    }
    .padding(.horizontal, 9 * scale).frame(maxHeight: .infinity)
    .background(Color.accentColor.opacity(lifted ? 0.42 : 0), in: .rect(cornerRadius: 10 * scale))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(item.running ? item.name : "\(item.name), not open")
    .accessibilityAddTraits(lifted ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { ring.choose(item) }
  }
}

/// The picture on Discover.
struct RingArtwork: View {
  let colors: [Color]
  let spread: Bool

  var body: some View {
    ZStack {
      ForEach(0..<11, id: \.self) { at in
        let step = CGFloat.pi / 180 * (spread ? 30 : 27)
        WedgeShape(
          wedge: .init(angle: CGFloat(at) * step, step: step, inner: 28, outer: 62, icon: 14), origin: CGPoint(x: -66, y: -66)
        )
        .fill(LinearGradient(colors: at == 2 ? [.white, colors[0]] : colors, startPoint: .top, endPoint: .bottom))
        .stroke(.white.opacity(0.7), lineWidth: 1)
        .zIndex(at == 2 ? 1 : Double(-at))
      }
    }
    .frame(width: 132, height: 132).shadow(color: .black.opacity(0.15), radius: 8, y: 5).accessibilityHidden(true)
  }
}

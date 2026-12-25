import SwiftUI

/// What is unusual about a window, and so worth a word on its picture.
enum WindowState: Equatable {
  case minimized, hidden
  case desktop(name: String, symbol: String)

  var symbol: String {
    switch self {
    case .minimized: "minus.circle"
    case .hidden: "eye.slash"
    case .desktop(_, let symbol): symbol
    }
  }
  var label: String {
    switch self {
    case .minimized: "Minimised"
    case .hidden: "Hidden"
    case .desktop(let name, _): name
    }
  }
}

enum WindowControl: CaseIterable {
  case close, minimize, fullScreen, quit
}

/// A window's picture or icon with its title, as the switcher and the Dock previews both draw it.
/// Equatable so that moving the highlight redraws two cards rather than all of them.
struct WindowCard: View, Equatable {
  struct Info: Equatable {
    var icon: NSImage
    var app: String
    var title: String
    var image: CGImage?
    /// Width over height.
    var aspect: CGFloat
    var state: WindowState?
    /// Drawn fainter, as it isn't on screen.
    var dimmed = false
    var minimized = false
    var selected = false
    var hovered = false
    var showsTitle = true
    /// The Dock previews name the app once, above.
    var showsIcon = true
    var controls: [WindowControl] = WindowControl.allCases
    var style = SwitcherStyle.thumbnails
    var tile: CGFloat
    var size: CGSize
  }

  let info: Info
  let act: (WindowControl) -> Void
  @Environment(\.colorScheme) private var colorScheme

  private var titleColor: Color {
    info.selected ? Color(nsColor: .alternateSelectedControlTextColor) : (colorScheme == .dark ? .white : .black)
  }

  nonisolated static func == (a: WindowCard, b: WindowCard) -> Bool { a.info == b.info }

  private static let plate = RoundedRectangle(cornerRadius: 14, style: .continuous)

  var body: some View {
    Group {
      switch info.style {
      case .thumbnails: thumbnail
      case .icons: icon
      case .list: row
      }
    }
    .frame(width: info.size.width, height: info.size.height)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spoken)
    .accessibilityAddTraits(info.selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityActions {
      ForEach(info.controls, id: \.self) { control in
        Button(WindowControls.label(control, minimized: info.minimized, app: info.app)) { act(control) }
      }
    }
  }

  private var spoken: String {
    var words = info.title == info.app ? [info.app] : [info.app, info.title]
    if info.minimized { words.append("minimised") }
    if let state = info.state, state != .minimized { words.append(state.label) }
    return words.joined(separator: ", ")
  }

  // MARK: Styles

  private var thumbnail: some View {
    let room = CGSize(width: info.size.width - SwitcherLayout.inset * 2, height: info.tile)
    let aspect = info.image.map { CGFloat($0.width) / CGFloat(max($0.height, 1)) } ?? info.aspect
    let fitted = Self.fitted(aspect, in: room)
    return VStack(spacing: 0) {
      picture
        .frame(width: fitted.width, height: fitted.height)
        .overlay(alignment: .bottomTrailing) { if let state = info.state { badge(state, words: fitted.width > 104) } }
        .frame(width: room.width, height: room.height)
        .overlay(alignment: .topLeading) {
          if info.selected && !info.controls.isEmpty {
            WindowControls(controls: info.controls, minimized: info.minimized, app: info.app, act: act).padding(5)
          }
        }
      caption.frame(width: room.width, height: SwitcherLayout.caption, alignment: .bottom)
    }
    .padding(SwitcherLayout.inset)
    .background(Color.primary.opacity(info.selected ? 0.13 : 0), in: Self.plate)
  }

  private var picture: some View {
    let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
    return Group {
      if let image = info.image {
        Image(decorative: image, scale: 1).resizable().interpolation(.medium)
          .clipShape(shape)
          .background { shape.fill(.background).shadow(color: .black.opacity(0.28), radius: 3, y: 1.5) }
      } else {
        // The window's shape, so the picture lands in the same place when it comes.
        shape.fill(.primary.opacity(0.07))
          .overlay {
            Image(nsImage: info.icon).resizable().scaledToFit().frame(width: min(info.tile * 0.46, 72))
          }
      }
    }
    .overlay { shape.strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }
    .opacity(info.dimmed ? 0.5 : 1)
  }

  private var icon: some View {
    VStack(spacing: 0) {
      Image(nsImage: info.icon).resizable().scaledToFit().frame(width: info.tile, height: info.tile)
        .opacity(info.dimmed ? 0.5 : 1)
        .overlay(alignment: .bottomTrailing) { if let state = info.state { badge(state, words: false).offset(x: 6) } }
      caption.frame(height: SwitcherLayout.caption, alignment: .bottom)
    }
    .padding(.horizontal, 4).padding(.vertical, SwitcherLayout.inset)
    .background(Color.primary.opacity(info.selected ? 0.13 : 0), in: Self.plate)
    .overlay(alignment: .top) {
      // Only for the pointer, as they would cover the icon the keyboard has landed on.
      if info.hovered && !info.controls.isEmpty {
        WindowControls(controls: info.controls, minimized: info.minimized, app: info.app, act: act).offset(y: -4)
      }
    }
  }

  private var row: some View {
    HStack(spacing: 9) {
      Image(nsImage: info.icon).resizable().frame(width: 22, height: 22).opacity(info.dimmed ? 0.5 : 1)
      Text(info.title).font(.system(size: 13)).lineLimit(1).truncationMode(.middle).layoutPriority(1)
      Spacer(minLength: 8)
      if let state = info.state { Label(state.label, systemImage: state.symbol).font(.system(size: 11)).opacity(0.75) }
      if info.selected && !info.controls.isEmpty {
        WindowControls(controls: info.controls, minimized: info.minimized, app: info.app, act: act)
      } else if info.title != info.app {
        Text(info.app).font(.system(size: 11)).opacity(0.65).lineLimit(1)
      }
    }
    .foregroundStyle(titleColor)
    .padding(.horizontal, 10).frame(maxHeight: .infinity)
    .background(
      info.selected ? Color(nsColor: .selectedContentBackgroundColor) : .clear,
      in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  // MARK: Pieces

  /// Marked the way Finder marks a chosen icon's name.
  private var caption: some View {
    HStack(spacing: 3) {
      if info.showsIcon && info.style == .thumbnails {
        Image(nsImage: info.icon).resizable().frame(width: 18, height: 18)
      }
      if info.showsTitle || info.selected {
        Text(info.title).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
          .foregroundStyle(titleColor)
          .padding(.horizontal, 6).padding(.vertical, 2)
          .background(
            info.selected ? Color(nsColor: .selectedContentBackgroundColor) : .clear,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      }
    }
  }

  private func badge(_ state: WindowState, words: Bool) -> some View {
    HStack(spacing: 4) {
      Image(systemName: state.symbol)
      if words { Text(state.label).lineLimit(1) }
    }
    .font(.system(size: 10, weight: .semibold))
    .padding(.horizontal, words ? 7 : 5).frame(height: 18)
    .windowChip().padding(5)
  }

  static func fitted(_ aspect: CGFloat, in room: CGSize) -> CGSize {
    let aspect = max(aspect, 0.05)
    return room.width / aspect <= room.height
      ? CGSize(width: room.width, height: room.width / aspect) : CGSize(width: room.height * aspect, height: room.height)
  }
}

/// A window's own buttons, in the order and colours of a title bar, and Quit after them.
struct WindowControls: View {
  var controls = WindowControl.allCases
  let minimized: Bool
  let app: String
  let act: (WindowControl) -> Void

  static func label(_ control: WindowControl, minimized: Bool, app: String) -> String {
    switch control {
    case .close: "Close window"
    case .minimize: minimized ? "Restore window" : "Minimise window"
    case .fullScreen: "Full screen"
    case .quit: "Quit \(app)"
    }
  }

  var body: some View {
    HStack(spacing: 0) {
      ForEach(controls, id: \.self) { control in
        Button { act(control) } label: {
          Image(systemName: symbol(control)).font(.system(size: control == .fullScreen ? 6.5 : 7.5, weight: .heavy))
            .foregroundStyle(control == .quit ? Color.white : .black.opacity(0.6))
            .frame(width: 14, height: 14).background(color(control), in: Circle())
            // Easier to hit than it looks.
            .frame(width: 20, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Self.label(control, minimized: minimized, app: app))
      }
    }
    .padding(.horizontal, 3).windowChip()
  }

  private func symbol(_ control: WindowControl) -> String {
    switch control {
    case .close: "xmark"
    case .minimize: minimized ? "plus" : "minus"
    case .fullScreen: "arrow.up.left.and.arrow.down.right"
    case .quit: "power"
    }
  }

  private func color(_ control: WindowControl) -> Color {
    switch control {
    case .close: Color(red: 1, green: 0.37, blue: 0.34)
    case .minimize: Color(red: 1, green: 0.74, blue: 0.18)
    case .fullScreen: Color(red: 0.16, green: 0.79, blue: 0.25)
    case .quit: Color(white: 0.45)
    }
  }
}

extension View {
  /// Small print over a picture. Nearly solid, as a blur on every card would be slow to draw.
  func windowChip() -> some View {
    foregroundStyle(.primary)
      .background(Color(nsColor: .windowBackgroundColor).opacity(0.92), in: Capsule())
      .overlay { Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
  }

  func windowGlass<S: InsettableShape>(_ shape: S) -> some View { modifier(WindowGlass(shape: shape)) }
}

/// Liquid Glass in light or dark to match the Mac, over a veil that keeps titles readable on a busy desktop.
private struct WindowGlass<S: InsettableShape>: ViewModifier {
  let shape: S
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    let dark = colorScheme == .dark
    let base = Color(white: dark ? 0.13 : 0.97)
    let foreground: Color = dark ? .white : .black
    let readable = content.foregroundStyle(foreground)
    if opaque {
      readable.background(base, in: shape).overlay { shape.strokeBorder(foreground.opacity(0.2)).allowsHitTesting(false) }
    } else if #available(macOS 26, *) {
      readable.background(base.opacity(0.82), in: shape).glassEffect(.regular, in: shape)
    } else {
      readable.background(base.opacity(0.82), in: shape).background(.regularMaterial, in: shape)
        .overlay { shape.strokeBorder(foreground.opacity(0.12)).allowsHitTesting(false) }
    }
  }
}

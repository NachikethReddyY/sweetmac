import SwiftUI

enum NotchStyle {
  static let orange = Color(red: 1, green: 0.62, blue: 0.04)
  static let green = Color(red: 0.36, green: 0.86, blue: 0.55)
  static let yellow = Color(red: 0.95, green: 0.77, blue: 0.32)
  static let card = Color.white.opacity(0.07)
  /// The one spring small things move with.
  static let spring = Animation.spring(duration: 0.25, bounce: 0.3)
}

/// How everything pressable on the island answers: lit under the pointer, and pushed in while
/// held. With Reduce Motion it only dims.
struct IslandPress<Outline: Shape>: ButtonStyle {
  let outline: Outline

  func makeBody(configuration: Configuration) -> some View {
    Face(outline: outline, configuration: configuration)
  }

  private struct Face: View {
    let outline: Outline
    let configuration: Configuration
    @State private var over = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.isEnabled) private var enabled

    var body: some View {
      configuration.label
        .overlay { outline.fill(.white.opacity(over && enabled ? 0.09 : 0)).allowsHitTesting(false) }
        .scaleEffect(configuration.isPressed && !still ? 0.92 : 1)
        .opacity(configuration.isPressed ? 0.7 : 1)
        .contentShape(outline)
        .onHover { over = $0 }
        .animation(still ? nil : NotchStyle.spring, value: configuration.isPressed)
        .animation(.easeOut(duration: 0.12), value: over)
    }
  }
}

extension ButtonStyle where Self == IslandPress<Circle> {
  static var islandRound: Self { IslandPress(outline: Circle()) }
}
extension ButtonStyle where Self == IslandPress<Capsule> {
  static var islandPill: Self { IslandPress(outline: Capsule()) }
}
extension ButtonStyle where Self == IslandPress<RoundedRectangle> {
  static var islandTile: Self { IslandPress(outline: RoundedRectangle(cornerRadius: 9, style: .continuous)) }
}

struct NotchDivider: View {
  var body: some View { Rectangle().fill(.white.opacity(0.1)).frame(width: 1).padding(.vertical, 8) }
}

/// A round button with a faint fill.
struct NotchRound: View {
  let title: String
  let symbol: String
  /// An agent's mark in place of the symbol.
  var logo: AgentLogo.Mark?
  var side: CGFloat = 30
  var tint = Color.white
  var fill = Color.white.opacity(0.1)
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Group {
        if let logo {
          AgentLogo(mark: logo, side: side * 0.55)
        } else {
          Image(systemName: symbol).font(.system(size: side * 0.38, weight: .semibold))
        }
      }.foregroundStyle(tint)
        .frame(width: side, height: side).background(fill, in: Circle()).contentShape(Circle())
    }.buttonStyle(.islandRound).help(title).accessibilityLabel(title)
  }
}

struct NotchPill: View {
  let title: String
  var symbol: String?
  var tint = Color.white
  var fill = Color.white.opacity(0.1)
  var height: CGFloat = 28
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        if let symbol { Image(systemName: symbol) }
        Text(title)
      }
      .font(.system(size: height * 0.43, weight: .semibold)).foregroundStyle(tint).lineLimit(1).fixedSize()
      .padding(.horizontal, height * 0.45).frame(height: height).background(fill, in: Capsule())
      .contentShape(Capsule())
    }.buttonStyle(.islandPill)
  }
}

/// Album art with the app it comes from in the corner.
struct NotchArt: View {
  let source: MediaSource?
  let side: CGFloat

  var body: some View {
    Group {
      if let url = source?.artwork {
        AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { blank }
      } else {
        blank
      }
    }
    .frame(width: side, height: side)
    .clipShape(RoundedRectangle(cornerRadius: side * 0.18, style: .continuous))
    .overlay(alignment: .bottomTrailing) {
      if let app = source?.app, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
          .frame(width: side * 0.34, height: side * 0.34).offset(x: side * 0.07, y: side * 0.07)
      }
    }
  }

  private var blank: some View {
    ZStack {
      NotchStyle.card
      Image(systemName: "music.note").font(.system(size: side * 0.35)).foregroundStyle(.secondary)
    }
  }
}

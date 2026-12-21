import SwiftUI

struct ClipboardArtwork: View {
  var spread: Bool
  var body: some View {
    ZStack {
      ForEach(0..<3) { index in
        let angle = Double(index - 1)
        let ink = [Color.orange, .blue, .pink][index]
        let symbol = ["link", "doc.text.fill", "photo.fill"][index]
        VStack(spacing: 0) {
          HStack(spacing: 4) {
            ForEach(0..<2) { _ in Circle().fill(.white.opacity(0.75)).frame(width: 4, height: 4) }
            Spacer()
          }.padding(.horizontal, 8).frame(width: 67, height: 19).background(ink.gradient)
          Image(systemName: symbol).font(.system(size: 26, weight: .medium)).foregroundStyle(
            ink.gradient
          )
          .frame(width: 67, height: 57).background(.white)
        }.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.4)))
          .shadow(color: .indigo.opacity(0.21), radius: 7, y: 6)
          .rotationEffect(.degrees(angle * (spread ? 20 : 14)))
          .offset(x: angle * (spread ? 53 : 43), y: index == 1 ? -6 : 4)
          .zIndex(index == 1 ? 2 : 1)
      }
    }.frame(width: 200, height: 114).accessibilityHidden(true)
  }
}

struct ToolArtwork: View {
  let tool: SuitePage
  let spread: Bool
  let scanning: Bool

  var body: some View {
    switch tool {
    case .clipboard:
      ClipboardArtwork(spread: spread)
    case .care:
      CareOrb(page: .overview, scanning: scanning).frame(width: 160, height: 160).scaleEffect(
        spread ? 1.08 : 1)
    case .converter: ConverterArtwork(active: spread)
    case .glance: GlanceArtwork(active: spread)
    case .library, .general: EmptyView()
    }
  }
}

/// What the primary action does for a utility in its current state.
enum StoreAction {
  case install, turnOn, openHistory, open

  init(tool: SuitePage, state: InstallationState) {
    switch state {
    case .available: self = .install
    case .disabled: self = .turnOn
    case .enabled: self = tool == .clipboard ? .openHistory : .open
    }
  }

  var title: String {
    switch self {
    case .install: return "Get"
    case .turnOn: return "Turn On"
    case .openHistory: return "Open History"
    case .open: return "Open"
    }
  }
}

/// The single editorial banner at the top of Discover.
struct FeaturedBanner: View {
  let tool: SuitePage
  let state: InstallationState
  let scanning: Bool
  let details: () -> Void
  let perform: () -> Void
  @State private var hovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let action = StoreAction(tool: tool, state: state)
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 0) {
        Text(state == .available ? "NEW FOR YOUR MAC" : "FEATURED")
          .font(.system(size: 11, weight: .semibold)).tracking(0.6)
          .foregroundStyle(tool.gradient[1])
        Text(tool.rawValue).font(.system(size: 26, weight: .bold)).padding(.top, 6)
          .accessibilityAddTraits(.isHeader)
        Text(tool.tagline).font(.title3).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
        HStack(spacing: 10) {
          Button(action.title, action: perform).primaryAction()
            .controlSize(.large)
          Button("Details", action: details).secondaryAction().controlSize(.large)
          if action == .openHistory {
            Text("or press ⇧⌘V").font(.callout).foregroundStyle(.tertiary)
              .accessibilityLabel("or press Shift Command V")
          }
        }.padding(.top, 20)
      }
      .padding(.leading, 28).padding(.vertical, 24)
      Spacer(minLength: 12)
      ToolArtwork(tool: tool, spread: hovering && !reduceMotion, scanning: scanning)
        .scaleEffect(tool == .clipboard ? 1.02 : 0.95)
        .frame(width: 250).padding(.trailing, 18)
    }
    .frame(minHeight: 176)
    .background(
      LinearGradient(
        colors: [
          tool.gradient[0].opacity(scheme == .dark ? 0.30 : 0.20),
          tool.gradient[1].opacity(scheme == .dark ? 0.16 : 0.07),
        ], startPoint: .topTrailing, endPoint: .bottomLeading), in: shape
    )
    .background(.background, in: shape)
    .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
    .clipShape(shape)
    .onHover { hovering = $0 }
    .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.15), value: hovering)
    .accessibilityElement(children: .contain)
  }
}

/// Compact App Store–style lockup: icon, name, category, pitch and a capsule action.
struct UtilityLockup: View {
  let tool: SuitePage
  let state: InstallationState
  let open: () -> Void
  let perform: () -> Void
  @State private var hovering = false

  private var status: String {
    switch state {
    case .available: return tool.category
    case .enabled: return "Installed"
    case .disabled: return "Installed · Off"
    }
  }

  /// In the catalog, an installed utility's action opens its page.
  private var actionTitle: String { state == .enabled ? "Open" : StoreAction(tool: tool, state: state).title }

  var body: some View {
    HStack(alignment: .top, spacing: 14) {
      Button(action: open) {
        UtilityIcon(tool: tool, size: 56, dimmed: state == .disabled)
      }.buttonStyle(.plain).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .top) {
          Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
              Text(tool.rawValue).font(.headline)
              HStack(spacing: 4) {
                if state != .available {
                  Image(systemName: state == .enabled ? "checkmark.circle.fill" : "pause.circle")
                    .foregroundStyle(state == .enabled ? Color.green : Color.secondary)
                    .imageScale(.small)
                }
                Text(status)
              }.font(.subheadline).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
          }
          .buttonStyle(.plain).help("About \(tool.rawValue)")
          .accessibilityLabel("\(tool.rawValue), \(status)").accessibilityHint(tool.summary)
          Button(actionTitle, action: perform)
            .primaryAction()
            .accessibilityLabel("\(actionTitle) \(tool.rawValue)")
        }
        Text(tool.summary).font(.callout).foregroundStyle(.secondary)
          .lineLimit(2, reservesSpace: true).fixedSize(horizontal: false, vertical: true)
          .onTapGesture(perform: open).accessibilityHidden(true)
      }
    }
    .padding(14)
    .background(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(Color.primary.opacity(hovering ? 0.05 : 0.025))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
    )
    .onHover { hovering = $0 }
    .animation(.easeOut(duration: 0.15), value: hovering)
  }
}

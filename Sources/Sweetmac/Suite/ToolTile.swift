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
    case .screenshot:
      ZStack {
        RoundedRectangle(cornerRadius: 13).fill(LinearGradient(
          colors: [.orange, .pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
        Image(systemName: "mountain.2.fill").font(.system(size: 62)).foregroundStyle(.white.opacity(0.5))
        RoundedRectangle(cornerRadius: 5).strokeBorder(.white, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
          .padding(15).overlay(alignment: .bottomTrailing) {
            Image(systemName: "cursorarrow").font(.title).foregroundStyle(.black)
              .shadow(color: .white, radius: 1).offset(x: spread ? 0 : -6, y: 5)
          }
      }.frame(width: 154, height: 102).shadow(color: .pink.opacity(0.25), radius: 9, y: 5)
        .rotationEffect(.degrees(spread ? 0 : -5)).accessibilityHidden(true)
    case .notes:
      VStack(alignment: .leading, spacing: 9) {
        HStack(spacing: 4) {
          ForEach([Color.red, .orange, .green], id: \.self) { color in
            Circle().fill(color).frame(width: 6, height: 6)
          }
          Spacer()
        }
        ForEach(["Sales = 10k", "Costs = 3.5k", "Sales − Costs"], id: \.self) { label in
          HStack {
            Text(label)
            Spacer()
            if label == "Sales − Costs" { Text("6,500").foregroundStyle(.green).bold() }
          }
        }.font(.system(size: 12, design: .monospaced)).foregroundStyle(.white)
      }.padding(14).frame(width: 188).background(
        Color(white: 0.15).gradient, in: RoundedRectangle(cornerRadius: 14)
      )
      .shadow(color: .black.opacity(0.2), radius: 10, y: 6).rotationEffect(
        .degrees(spread ? 0 : -5)
      ).accessibilityHidden(true)
    case .converter: ConverterArtwork(active: spread)
    case .dockshelf:
      HStack(spacing: spread ? 10 : 6) {
        ForEach(["tray.and.arrow.down", "dock.rectangle", "gauge.with.dots.needle.50percent"], id: \.self) { symbol in
          Image(systemName: symbol).font(.title2).foregroundStyle(tool.gradient[1])
            .frame(width: 54, height: 46).background(.background, in: RoundedRectangle(cornerRadius: 12))
        }
      }.shadow(color: .black.opacity(0.15), radius: 8, y: 5).accessibilityHidden(true)
    case .glance: GlanceArtwork(active: spread)
    case .dictation:
      HStack(spacing: spread ? 7 : 5) {
        Image(systemName: "mic.fill").font(.title2)
        ForEach([10, 24, 34, 18, 28, 12], id: \.self) { height in
          Capsule().frame(width: 4, height: CGFloat(spread ? height : height / 2 + 4))
        }
      }.foregroundStyle(tool.gradient[1]).padding(.horizontal, 20).frame(height: 56)
        .background(.background, in: Capsule()).shadow(color: .black.opacity(0.15), radius: 8, y: 5)
        .accessibilityHidden(true)
    case .skyhigh:
      RoundedRectangle(cornerRadius: 12).fill(.background).frame(width: 156, height: 104)
        .overlay(alignment: .topLeading) {
          VStack(alignment: .leading, spacing: 8) {
            ForEach([84, 112, 62], id: \.self) { width in
              Capsule().fill(tool.gradient[1].opacity(0.22)).frame(width: width, height: 7)
            }
          }.padding(16)
        }
        .overlay(alignment: .bottomTrailing) {
          Image(systemName: "text.bubble.fill").font(.system(size: 46))
            .foregroundStyle(LinearGradient(colors: tool.gradient, startPoint: .top, endPoint: .bottom))
            .offset(x: spread ? 18 : 8, y: spread ? 14 : 8)
        }.shadow(color: .black.opacity(0.15), radius: 8, y: 5).accessibilityHidden(true)
    case .reminders:
      HStack(spacing: 10) {
        Image(systemName: "plus").font(.title3.weight(.semibold)).frame(width: 46, height: 46)
          .background(.background, in: Circle())
        ZStack {
          Circle().fill(.background)
          Circle().trim(from: 0, to: spread ? 0.9 : 0.7)
            .stroke(tool.gradient[1], style: StrokeStyle(lineWidth: 5, lineCap: .round))
            .rotationEffect(.degrees(-90)).padding(5)
          Text("25").font(.title2.weight(.bold)).monospacedDigit()
        }.frame(width: 84, height: 84)
      }.shadow(color: .black.opacity(0.15), radius: 8, y: 5).accessibilityHidden(true)
    case .focus:
      ZStack {
        Circle().fill(.background)
        Circle().trim(from: 0, to: spread ? 0.8 : 0.62)
          .stroke(FocusStyle.tint, style: StrokeStyle(lineWidth: 8, lineCap: .round))
          .rotationEffect(.degrees(-90)).padding(9)
        Text("25:00").font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
      }.frame(width: 116, height: 116).shadow(color: .black.opacity(0.15), radius: 8, y: 5)
        .accessibilityHidden(true)
    case .backdrop:
      ZStack {
        ForEach([-1.0, 1], id: \.self) { side in
          RoundedRectangle(cornerRadius: 12).fill(tool.gradient[0]).frame(width: 88, height: 74)
            .offset(x: side * 44, y: side * 14).blur(radius: spread ? 7 : 4)
        }
        RoundedRectangle(cornerRadius: 12).fill(.background).frame(width: 112, height: 82)
          .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 8) {
              ForEach([46, 78, 62], id: \.self) { width in
                Capsule().fill(tool.gradient[1].opacity(0.4)).frame(width: width, height: 7)
              }
            }.padding(15)
          }.shadow(color: .black.opacity(0.2), radius: 9, y: 5)
      }.accessibilityHidden(true)
    case .cleaning:
      Image(systemName: "keyboard").font(.system(size: 84)).foregroundStyle(tool.gradient[1])
        .overlay(alignment: .topTrailing) {
          Image(systemName: "sparkles").font(.system(size: 28)).foregroundStyle(tool.gradient[0])
            .offset(x: spread ? 20 : 14, y: spread ? -20 : -14)
        }.accessibilityHidden(true)
    case .switches:
      Image(systemName: "switch.2").font(.system(size: spread ? 88 : 80)).foregroundStyle(tool.gradient[1])
        .accessibilityHidden(true)
    case .battery:
      RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.background).frame(width: 148, height: 76)
        .overlay(alignment: .leading) {
          RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(LinearGradient(colors: tool.gradient, startPoint: .top, endPoint: .bottom))
            .frame(width: spread ? 104 : 78).padding(8)
        }
        .overlay(alignment: .trailing) {
          Capsule().fill(.background).frame(width: 7, height: 28).offset(x: 11)
        }
        .overlay { Image(systemName: "bolt.fill").font(.system(size: 26)).foregroundStyle(.white).offset(x: -18) }
        .shadow(color: .black.opacity(0.15), radius: 8, y: 5).accessibilityHidden(true)
    case .calendar:
      VStack(spacing: 0) {
        Rectangle().fill(tool.gradient[1]).frame(height: 24)
        VStack(alignment: .leading, spacing: spread ? 11 : 8) {
          ForEach([Color.blue, .orange, .green], id: \.self) { color in
            HStack(spacing: 6) {
              Circle().fill(color).frame(width: 7, height: 7)
              Capsule().fill(.secondary.opacity(0.35)).frame(width: color == .orange ? 58 : 76, height: 6)
            }
          }
        }.frame(width: 124, height: 78)
      }.background(.background).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 5).accessibilityHidden(true)
    case .studio:
      Image(systemName: "wand.and.stars").font(.system(size: spread ? 88 : 80)).foregroundStyle(tool.gradient[1])
        .accessibilityHidden(true)
    case .notch:
      HStack(spacing: spread ? 74 : 54) {
        Image(systemName: "music.note")
        Image(systemName: "waveform")
      }.font(.title3).foregroundStyle(.white).frame(height: 44).padding(.horizontal, 22)
        .background(.black, in: Capsule()).shadow(color: .black.opacity(0.2), radius: 8, y: 5)
        .accessibilityHidden(true)
    case .windows:
      HStack(spacing: spread ? 8 : 4) {
        RoundedRectangle(cornerRadius: 8).fill(tool.gradient[1]).frame(width: 74)
        VStack(spacing: spread ? 8 : 4) {
          RoundedRectangle(cornerRadius: 8).fill(tool.gradient[0])
          RoundedRectangle(cornerRadius: 8).fill(tool.gradient[0].opacity(0.55))
        }.frame(width: 74)
      }.frame(height: 100).accessibilityHidden(true)
    case .appkeys:
      HStack(spacing: spread ? 12 : 7) {
        HyperKeycap(title: "⌥", lit: spread)
        ForEach(["S", "N", "M"], id: \.self) { HyperKeycap(title: $0) }
      }.frame(height: 100).accessibilityHidden(true)
    case .float:
      RoundedRectangle(cornerRadius: 12).fill(.background).frame(width: 164, height: 108)
        .overlay(alignment: .bottomTrailing) {
          RoundedRectangle(cornerRadius: 8).fill(tool.gradient[1]).frame(width: 70, height: 46)
            .overlay(Image(systemName: "play.fill").foregroundStyle(.white))
            .offset(x: spread ? 16 : -8, y: spread ? 12 : -8)
        }.shadow(color: .black.opacity(0.15), radius: 8, y: 5).accessibilityHidden(true)
    case .autocomplete:
      HStack(spacing: spread ? 8 : 4) {
        Text("See you")
        Text("tomorrow").foregroundStyle(.secondary)
        HyperKeycap(title: "⇥", lit: spread)
      }.font(.title3).frame(height: 100).accessibilityHidden(true)
    case .appring: RingArtwork(colors: tool.gradient, spread: spread)
    case .orbit:
      ZStack {
        Circle().fill(tool.gradient[1]).frame(width: 44, height: 44)
        ForEach(0..<6, id: \.self) { index in
          let angle = Double(index) * .pi / 3
          RoundedRectangle(cornerRadius: 8).fill(tool.gradient[0].opacity(index.isMultiple(of: 2) ? 1 : 0.6))
            .frame(width: 30, height: 30)
            .offset(x: sin(angle) * (spread ? 54 : 42), y: -cos(angle) * (spread ? 54 : 42))
        }
      }.frame(height: 132).accessibilityHidden(true)
    case .video:
      VStack(spacing: spread ? 12 : 6) {
        RoundedRectangle(cornerRadius: 12).fill(tool.gradient[1]).frame(width: 124, height: 78)
          .overlay(Image(systemName: "play.fill").font(.title).foregroundStyle(.white))
        Capsule().fill(tool.gradient[0].opacity(0.3)).frame(width: 124, height: 8)
          .overlay(alignment: .leading) { Capsule().fill(tool.gradient[0]).frame(width: spread ? 110 : 52) }
      }.frame(height: 132).accessibilityHidden(true)
    case .hyperkey: HyperArtwork(active: spread)
    case .library, .general, .permissions: EmptyView()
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
        Text(tool.settingsTitle).font(.system(size: 26, weight: .bold)).padding(.top, 6)
          .accessibilityAddTraits(.isHeader)
        Text(tool.settingsMembers.count > 1 ? tool.settingsSummary : tool.tagline).font(.title3).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
        HStack(spacing: 10) {
          Button(action.title, action: perform).primaryAction()
            .controlSize(.large)
          Button("Details", action: details).secondaryAction().controlSize(.large)
          if action == .openHistory {
            Text("or press \(GlobalShortcut.clipboard.key.label)").font(.callout).foregroundStyle(.tertiary)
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
  private var actionTitle: String {
    state == .enabled ? "Open" : StoreAction(tool: tool, state: state).title
  }

  var body: some View {
    HStack(alignment: .top, spacing: 14) {
      Button(action: open) {
        UtilityIcon(tool: tool, size: 52, dimmed: state == .disabled)
      }.buttonStyle(.plain).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .top) {
          Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
              Text(tool.settingsTitle).font(.headline)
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
          Button(action: perform) {
            Text(actionTitle).fontWeight(.semibold).frame(minWidth: 38)
          }
            .primaryAction().controlSize(.small)
            .accessibilityLabel("\(actionTitle) \(tool.settingsTitle)")
        }
        Text(tool.settingsSummary).font(.callout).foregroundStyle(.secondary)
          .lineLimit(2, reservesSpace: true).fixedSize(horizontal: false, vertical: true)
          .onTapGesture(perform: open).accessibilityHidden(true)
      }
    }
    .padding(16)
    .background(
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .fill(.quinary.opacity(hovering ? 1 : 0.7))
    )
    .onHover { hovering = $0 }
    .animation(.easeOut(duration: 0.15), value: hovering)
  }
}

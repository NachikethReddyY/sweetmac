import SwiftUI

/// Square at the top, flaring out to meet the screen edge, and rounded underneath.
struct NotchShape: Shape {
  var radius: CGFloat
  var flare: CGFloat = 6
  var animatableData: AnimatablePair<CGFloat, CGFloat> {
    get { AnimatablePair(radius, flare) }
    set { (radius, flare) = (newValue.first, newValue.second) }
  }

  func path(in rect: CGRect) -> Path {
    // Curves that ease into the straight edges, rather than quarter circles bolted onto them.
    let drop = min(flare * 1.2, rect.height / 2)
    let corner = max(0, min(radius * 1.3, rect.height - drop, rect.width / 2 - flare))
    let left = rect.minX + flare
    let right = rect.maxX - flare
    var path = Path()
    path.move(to: CGPoint(x: rect.minX, y: rect.minY))
    path.addCurve(
      to: CGPoint(x: left, y: rect.minY + drop), control1: CGPoint(x: rect.minX + flare * 0.62, y: rect.minY),
      control2: CGPoint(x: left, y: rect.minY + drop * 0.38))
    path.addLine(to: CGPoint(x: left, y: rect.maxY - corner))
    path.addCurve(
      to: CGPoint(x: left + corner, y: rect.maxY), control1: CGPoint(x: left, y: rect.maxY - corner * 0.36),
      control2: CGPoint(x: left + corner * 0.36, y: rect.maxY))
    path.addLine(to: CGPoint(x: right - corner, y: rect.maxY))
    path.addCurve(
      to: CGPoint(x: right, y: rect.maxY - corner), control1: CGPoint(x: right - corner * 0.36, y: rect.maxY),
      control2: CGPoint(x: right, y: rect.maxY - corner * 0.36))
    path.addLine(to: CGPoint(x: right, y: rect.minY + drop))
    path.addCurve(
      to: CGPoint(x: rect.maxX, y: rect.minY), control1: CGPoint(x: right, y: rect.minY + drop * 0.38),
      control2: CGPoint(x: rect.maxX - flare * 0.62, y: rect.minY))
    path.closeSubpath()
    return path
  }
}

struct NotchView: View {
  @ObservedObject var controller: NotchController
  @ObservedObject var media: NotchMedia
  @ObservedObject var agents: AgentMonitor
  @ObservedObject var shelf: NotchShelf
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// Opening pours out with a little give; closing goes straight home.
  private var spring: Animation? {
    reduceMotion
      ? nil : .spring(duration: controller.expanded ? 0.46 : 0.32, bounce: controller.expanded ? 0.22 : 0)
  }

  /// What is inside comes out of the camera housing with the shape, and is gone before it closes.
  private var reveal: AnyTransition { emerge(scale: 0.6, rise: 0, delay: 0.05) }
  /// The bar of pages drips out from under the panel.
  private var drip: AnyTransition { emerge(scale: 0.5, rise: 36, delay: 0.12) }

  private func emerge(scale: CGFloat, rise: CGFloat, delay: Double) -> AnyTransition {
    if reduceMotion { return .opacity }
    let arriving = AnyTransition.modifier(
      active: Emerge(amount: 1, scale: scale, rise: rise), identity: Emerge(amount: 0, scale: scale, rise: rise))
    return .asymmetric(
      insertion: arriving.animation(.spring(duration: 0.42, bounce: 0.2).delay(delay)),
      removal: arriving.animation(.easeIn(duration: 0.14)))
  }

  var body: some View {
    let size = controller.size
    let open = controller.expanded
    let banner = controller.banner
    let shape = NotchShape(radius: open ? 38 : banner != nil ? 28 : 16, flare: open ? 20 : banner != nil ? 15 : 10)
    let scale = controller.arrangement.scale
    VStack(spacing: 8) {
      HStack(alignment: .top, spacing: 8) {
      if open && controller.sides > 0 { side(left: true).transition(drip) }
      ZStack(alignment: .top) {
        if open {
          page.padding(.horizontal, 36).padding(.top, (controller.metrics.height + 2) / scale).padding(.bottom, 16)
            .frame(width: size.width / scale, height: size.height / scale, alignment: .top)
            .scaleEffect(scale, anchor: .top)
            .frame(width: size.width, height: size.height, alignment: .top)
            .transition(reveal)
        } else if let banner {
          AgentBanner(session: banner).padding(.top, controller.metrics.height)
        } else {
          closed.padding(.horizontal, 6).frame(height: controller.metrics.height)
        }
      }
      .frame(width: size.width, height: size.height, alignment: .top)
      .clipShape(shape)
      .background {
        NotchGlass(
          shape: shape, open: open || banner != nil, top: controller.metrics.height,
          glassy: controller.arrangement.glass, glassClosed: controller.arrangement.glassClosed)
      }
      .contentShape(shape)
      .onTapGesture { controller.setExpanded(true) }
      if open && controller.sides > 0 { side(left: false).transition(drip) }
      }
      if open { tabs.transition(drip) }
    }
    // The gap above the bar still counts as being on the notch.
    .contentShape(Rectangle())
    .onHover { controller.hovering($0) }
    .onDrop(of: DockDrop.types, isTargeted: Binding(get: { controller.dropping }, set: { controller.drop($0) })) {
      providers in
      Task {
        var urls: [URL] = []
        for provider in providers {
          if let url = await DockDrop.file(from: provider) { urls.append(url) }
        }
        shelf.add(files: urls)
      }
      return true
    }
    .foregroundStyle(.white)
    .environment(\.colorScheme, .dark)
    .environment(\.controlActiveState, .key)
    .animation(spring, value: size)
    .animation(spring, value: controller.expanded)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .ignoresSafeArea()
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Notch")
  }

  @ViewBuilder private var page: some View {
    switch controller.page {
    case .nook: NookPage(controller: controller, shelf: shelf)
    case .music: MusicPage()
    case .flow: FlowPage(controller: controller)
    case .calendar: CalendarPage(controller: controller)
    case .tray: TrayPage(controller: controller, shelf: shelf)
    case .prompter: PrompterPage(controller: controller, shelf: shelf)
    case .agents: AgentsView(monitor: agents, picked: $controller.agentPicked)
    case .plugins: PluginsPage()
    }
  }

  private func side(left: Bool) -> some View {
    VStack(spacing: 8) {
      ForEach(controller.actions(left: left), id: \.self) { action in
        Button { controller.perform(action) } label: {
          Image(systemName: action.symbol).font(.system(size: 15, weight: .semibold))
            .frame(width: 40, height: 40).modifier(GlassCapsule()).contentShape(Circle())
        }
        .buttonStyle(.plain).help(action.rawValue).accessibilityLabel(action.rawValue)
      }
    }
    .frame(width: 44).padding(.top, controller.metrics.height + 6)
  }

  /// The bar of pages floating under the panel. Only the chosen one is named.
  private var tabs: some View {
    HStack(spacing: 2) {
      ForEach(controller.pages, id: \.self) { tab in
        let chosen = controller.page == tab
        Button { controller.show(tab) } label: {
          HStack(spacing: 6) {
            Image(systemName: tab.symbol)
            if chosen { Text(tab.rawValue) }
            if tab == .tray && !shelf.files.isEmpty {
              Text("\(shelf.files.count)").font(.system(size: 9, weight: .bold)).monospacedDigit()
                .padding(.horizontal, 4).frame(minWidth: 14, minHeight: 14).background(.blue, in: Capsule())
            }
          }
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(chosen ? Color.white : .white.opacity(0.55))
          .padding(.horizontal, 12).frame(height: 30)
          .background(.white.opacity(chosen ? 0.15 : 0), in: Capsule())
          .contentShape(Capsule())
        }
        .buttonStyle(.plain).help(tab.rawValue).accessibilityLabel(tab.rawValue)
        .accessibilityAddTraits(chosen ? .isSelected : [])
      }
    }
    .padding(4).modifier(GlassCapsule())
    .fixedSize()
  }

  /// The two sides of the camera housing.
  private var closed: some View {
    HStack(spacing: 0) {
      leading.frame(maxWidth: .infinity)
      Color.clear.frame(width: controller.metrics.width)
      trailing.frame(maxWidth: .infinity)
    }
    .font(.system(size: 12, weight: .semibold)).lineLimit(1)
  }

  @ViewBuilder private var leading: some View {
    switch controller.flash {
    case .volume(let level, let muted):
      Image(systemName: muted || level == 0 ? "speaker.slash.fill" : "speaker.wave.3.fill", variableValue: Double(level))
    case .power(let state):
      Text(state.pluggedIn ? "Charging" : state.percent <= 20 ? "Low Battery" : "On Battery")
        .foregroundStyle(!state.pluggedIn && state.percent <= 20 ? .red : .white)
    default:
      if let agent = agents.working.first {
        AgentLogo(mark: AgentStyle.mark(agent.kind), side: 17)
          .foregroundStyle(AgentStyle.tint(agent.kind))
          .accessibilityLabel("\(agent.kind.rawValue) is working")
      } else if media.track?.playing == true {
        Group {
          if let image = media.artwork {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
          } else {
            Image(systemName: "music.note")
          }
        }.frame(width: 22, height: 22).clipShape(RoundedRectangle(cornerRadius: 5))
      } else if controller.timerText != nil {
        Image(systemName: "timer").foregroundStyle(NotchStyle.orange)
      }
    }
  }

  @ViewBuilder private var trailing: some View {
    switch controller.flash {
    case .volume(let level, let muted):
      Capsule().fill(.white.opacity(0.22)).frame(width: 56, height: 5)
        .overlay(alignment: .leading) {
          Capsule().frame(width: 56 * CGFloat(muted ? 0 : level))
        }
        .accessibilityElement().accessibilityLabel("Volume").accessibilityValue("\(Int(level * 100)) percent")
    case .power(let state):
      HStack(spacing: 4) {
        Text("\(state.percent)%").monospacedDigit()
        Image(systemName: state.pluggedIn ? "battery.100percent.bolt" : "battery.25percent")
          .foregroundStyle(state.pluggedIn ? .green : state.percent <= 20 ? .red : .white)
      }
    default:
      if let timer = controller.timerText {
        Text(timer).monospacedDigit().foregroundStyle(NotchStyle.orange)
      } else if !agents.working.isEmpty {
        ProgressView().controlSize(.mini)
      } else if media.track?.playing == true {
        SoundBars().scaleEffect(0.85)
      }
    }
  }
}

/// Black where it meets the camera, so the notch seems to grow, and Liquid Glass below.
private struct NotchGlass: View {
  let shape: NotchShape
  let open: Bool
  /// How far down the camera housing reaches.
  let top: CGFloat
  let glassy: Bool
  let glassClosed: Bool
  @Environment(\.accessibilityReduceTransparency) private var opaque

  var body: some View {
    GeometryReader { proxy in
      let edge = min(top / max(proxy.size.height, 1), 1)
      // Always here, so it grows with the shape instead of appearing at full size.
      ZStack {
        glass
        shape.fill(
          LinearGradient(
            stops: [
              .init(color: .black, location: 0), .init(color: .black, location: edge),
              .init(color: .black.opacity(0.94), location: min(edge + 0.3, 1)),
              .init(color: .black.opacity(0.84), location: 1),
            ], startPoint: .top, endPoint: .bottom)
        ).opacity(open ? 1 : 0)
        shape.fill(.black).opacity(lit ? 0 : 1)
      }
    }
  }

  /// Whether anything shows through.
  private var lit: Bool { !opaque && (open ? glassy : glassClosed) }

  @ViewBuilder private var glass: some View {
    if #available(macOS 26, *) {
      Color.clear.glassEffect(lit ? .regular.tint(.black.opacity(0.35)) : .identity, in: shape)
    } else {
      shape.fill(.ultraThinMaterial).opacity(lit ? 1 : 0)
    }
  }
}

private struct GlassCapsule: ViewModifier {
  func body(content: Content) -> some View {
    if #available(macOS 26, *) {
      // A dark backing, or the names of the pages wash out over a white window.
      content.background(.black.opacity(0.7), in: Capsule()).glassEffect(.regular.interactive(), in: .capsule)
    } else {
      content.background(.ultraThinMaterial, in: Capsule()).background(.black.opacity(0.5), in: Capsule())
    }
  }
}

/// Small, soft and tucked up under the notch at 1; itself at 0.
private struct Emerge: ViewModifier {
  let amount: CGFloat
  let scale: CGFloat
  let rise: CGFloat

  func body(content: Content) -> some View {
    content
      .scaleEffect(1 - (1 - scale) * amount, anchor: .top)
      .offset(y: -rise * amount)
      .blur(radius: 9 * amount)
      .opacity(Double(1 - amount))
  }
}

/// Drops down when an agent finishes.
private struct AgentBanner: View {
  let session: AgentSession

  var body: some View {
    HStack(spacing: 12) {
      AgentLogo(mark: AgentStyle.mark(session.kind), side: 20)
        .frame(width: 34, height: 34)
        .background(AgentStyle.tint(session.kind), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
      VStack(alignment: .leading, spacing: 1) {
        Text("\(session.kind.rawValue) finished").font(.system(size: 13, weight: .bold))
        Text(session.name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer()
      Image(systemName: "checkmark.circle").font(.system(size: 24, weight: .semibold)).foregroundStyle(.green)
    }
    .padding(.horizontal, 28).frame(height: 56)
  }
}

struct NotchSettings: View {
  @ObservedObject var controller: NotchController

  @MainActor init() { controller = .shared }

  private enum Part: String, CaseIterable { case layout = "Layout", widgets = "Widgets", behavior = "Behavior" }
  @AppStorage("notchSettingsPart") private var part = Part.layout.rawValue

  var body: some View {
    VStack(spacing: 8) {
      Picker("Notch settings", selection: $part) {
        ForEach(Part.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
      }.pickerStyle(.segmented).labelsHidden().fixedSize()
      switch Part(rawValue: part) ?? .layout {
      case .layout: NotchLayoutEditor()
      case .widgets: NotchWidgets()
      case .behavior: behavior
      }
    }
  }

  private var behavior: some View {
    Form {
      Section {
        Toggle("Show volume changes", isOn: $controller.showVolume)
        Toggle("Take over the volume keys", isOn: $controller.replaceVolume)
        if controller.replaceVolume && !controller.replacingVolume {
          Text("Allow Sweetmac under Accessibility, then turn this off and on.").foregroundStyle(.red)
        }
        Toggle("Show charging and low battery", isOn: $controller.showPower)
      } header: {
        Text("Alerts")
      } footer: {
        Text("Taking over the volume keys hides the macOS volume pop-up.")
      }
      Section {
        Toggle(
          "Show your calendar",
          isOn: Binding(get: { controller.showCalendar }, set: { controller.setCalendar($0) }))
        if let problem = controller.calendarProblem { Text(problem).foregroundStyle(.red) }
      } header: {
        Text("Calendar")
      }
      Section {
        Toggle("Show what Claude Code and Codex are doing", isOn: $controller.showAgents)
      } header: {
        Text("Agents")
      } footer: {
        Text("Sweetmac reads their session logs on this Mac and changes nothing. It can’t approve or stop them.")
      }
      Section {
        Text("Point at the notch to open it, and choose a page from the bar beneath. Drag files onto the notch to keep them in the Tray. Swipe sideways with two fingers on Nook or Music to change tracks.")
          .foregroundStyle(.secondary)
      }
    }.formStyle(.grouped)
  }
}

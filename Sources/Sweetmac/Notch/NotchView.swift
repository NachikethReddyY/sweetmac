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

  /// Opening pours out with a little give; closing goes straight home. A spring can turn round
  /// halfway, so nothing has to finish first.
  private func motion(_ face: IslandLayout.Face) -> Animation {
    if reduceMotion { return .easeInOut(duration: 0.2) }
    return switch face {
    case .panel, .banner, .tucked: .spring(duration: 0.43, bounce: 0.12)
    case .bare, .compact: .spring(duration: 0.32, bounce: 0.04)
    }
  }

  /// What is inside comes out of the camera housing with the shape, and is gone before it closes.
  private var reveal: AnyTransition { emerge(scale: 0.96, rise: 14) }
  /// The bar of pages drips out from under the panel.
  private var drip: AnyTransition { emerge(scale: 0.86, rise: 16) }

  private func emerge(scale: CGFloat, rise: CGFloat) -> AnyTransition {
    if reduceMotion { return .opacity }
    let arriving = AnyTransition.modifier(
      active: Emerge(amount: 1, scale: scale, rise: rise), identity: Emerge(amount: 0, scale: scale, rise: rise))
    return .asymmetric(
      insertion: arriving,
      removal: arriving.animation(.easeOut(duration: 0.16)))
  }

  var body: some View {
    let layout = controller.island
    let news = layout.bead == nil ? nil : controller.flash
    ZStack(alignment: .top) {
      IslandDroplets(
        layout: layout, item: controller.shownItem, news: news, items: controller.items, artwork: media.artwork,
        perform: controller.perform, open: controller.openPage,
        pendant: layout.pendant == nil ? nil : controller.flash)
      island(layout)
      if let item = controller.shownItem, layout.showsItem {
        let order = controller.stack.order
        IslandItem(
          layout: layout, item: item, artwork: media.artwork, count: order.count,
          index: order.firstIndex(of: item.kind) ?? 0)
      }
      ZStack {
        if let level = controller.openLevel { OpenIslandLevel(level: level, layout: layout).transition(.opacity) }
      }
      .animation(.easeOut(duration: 0.15), value: controller.openLevel == nil)
    }
    .foregroundStyle(.white)
    .environment(\.colorScheme, .dark)
    .environment(\.controlActiveState, .key)
    .animation(motion(layout.face), value: layout)
    .animation(motion(layout.face), value: controller.stack.shown)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .ignoresSafeArea()
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Notch")
  }

  /// The black shape that hangs from the top of the screen.
  private func island(_ layout: IslandLayout) -> some View {
    let size = layout.body
    let open = controller.expanded
    let banner = layout.face == .banner ? controller.flash : nil
    let batteryAlert: Bool = if case .batteryNotice = banner { true } else { false }
    let shape = NotchShape(
      radius: open ? 38 : banner != nil ? 28 : 16, flare: open ? 20 : banner != nil ? 15 : IslandLayout.flare)
    let scale = controller.arrangement.scale
    return VStack(spacing: 5) {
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
          IslandBanner(flash: banner, openBattery: controller.openPage)
            .frame(width: size.width).padding(.top, controller.metrics.height)
            .id(banner.source).transition(reveal)
        }
      }
      .frame(width: size.width, height: size.height, alignment: .top)
      .clipShape(shape)
      .background {
        NotchGlass(
          shape: shape, open: open || banner != nil, top: controller.metrics.height,
          glassy: (banner == nil || batteryAlert) && controller.arrangement.glass,
          blackGlass: batteryAlert)
      }
      .contentShape(shape)
      .onTapGesture {
        if banner == nil { controller.setExpanded(true) }
        else if case .batteryNotice = banner { return }
        else { controller.openPage() }
      }
      .id(reduceMotion ? layout.stage : 0).transition(.opacity)
      // The ripple as a droplet lands.
      .keyframeAnimator(initialValue: CGFloat(0), trigger: reduceMotion ? 0 : controller.merges) { view, ripple in
        view.scaleEffect(x: 1 + ripple, y: 1 + ripple * 1.6, anchor: .top)
      } keyframes: { _ in
        CubicKeyframe(0.03, duration: 0.09)
        SpringKeyframe(0, duration: 0.5, spring: .init(duration: 0.32, bounce: 0.5))
      }
      if open && controller.sides > 0 { side(left: false).transition(drip) }
      }
      if open { tabs.transition(drip) }
    }
    // The gap above the bar still counts as being on the notch.
    .contentShape(Rectangle())
    .onDrop(of: NotchDrop.types, isTargeted: Binding(get: { controller.dropping }, set: { controller.drop($0) })) {
      controller.take($0)
    }
  }

  @ViewBuilder private var page: some View {
    switch controller.page {
    case .nook: NookPage(controller: controller, shelf: shelf)
    case .music: MusicPage()
    case .flow: FlowPage(controller: controller)
    case .calendar: NotchCalendarPage(notch: controller)
    case .stats: StatsPage(stats: controller.stats)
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
        .buttonStyle(.islandRound).help(action.rawValue).accessibilityLabel(action.rawValue)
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
        .buttonStyle(.islandPill).help(tab.rawValue).accessibilityLabel(tab.rawValue)
        .accessibilityAddTraits(chosen ? .isSelected : [])
      }
    }
    .padding(4).modifier(GlassCapsule())
    .fixedSize()
    .animation(reduceMotion ? nil : NotchStyle.spring, value: controller.page)
  }

}

/// Black where it meets the camera, so the notch seems to grow, and Liquid Glass below.
private struct NotchGlass: View {
  let shape: NotchShape
  let open: Bool
  /// How far down the camera housing reaches.
  let top: CGFloat
  let glassy: Bool
  var blackGlass = false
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
              .init(color: .black.opacity(blackGlass ? 0.34 : 0.78), location: min(edge + 0.3, 1)),
              .init(color: .black.opacity(blackGlass ? 0.08 : 0.66), location: 1),
            ], startPoint: .top, endPoint: .bottom)
        )
        shape.fill(.black).opacity(lit ? 0 : 1)
      }
    }
  }

  /// Whether anything shows through.
  private var lit: Bool { !opaque && open && glassy }

  @ViewBuilder private var glass: some View {
    if #available(macOS 26, *) {
      Color.clear.glassEffect(
        lit ? (blackGlass ? .clear.tint(.black.opacity(0.32)) : .regular.tint(.black.opacity(0.35))) : .identity,
        in: shape)
        .overlay {
          if lit && blackGlass { shape.stroke(.white.opacity(0.14), lineWidth: 1) }
        }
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

/// Tucked up under the notch at 1, in place at 0.
private struct Emerge: ViewModifier, Animatable {
  var amount: CGFloat
  let scale: CGFloat
  let rise: CGFloat

  var animatableData: CGFloat {
    get { amount }
    set { amount = newValue }
  }

  func body(content: Content) -> some View {
    content
      .scaleEffect(1 - (1 - scale) * amount, anchor: .top)
      .offset(y: -rise * amount)
      .opacity(min(1, max(0, 1 - Double(amount) * 1.35)))
  }
}

struct NotchSettings: View {
  @ObservedObject var controller: NotchController

  @MainActor init() { controller = .shared }

  private enum Part: String, CaseIterable { case layout = "Layout", widgets = "Widgets", behavior = "Behavior", plugins = "Plugins" }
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
      case .plugins: StudioView(inIslandSettings: true)
      }
    }
  }

  private var behavior: some View {
    Form {
      Section {
        ForEach(NotchActivity.allCases, id: \.self) { activity in
          Toggle(
            activity.rawValue,
            isOn: Binding(
              get: { controller.arrangement.announces(activity) },
              set: { controller.arrangement.announce(activity, $0) }))
        }
        Toggle("Claude Code and Codex", isOn: $controller.showAgents)
        Toggle("Battery alerts", isOn: $controller.showPower)
        Toggle("Volume and brightness changes", isOn: $controller.showVolume)
        Toggle("Follow the pointer across displays", isOn: $controller.followsDisplays)
        CalendarToggle(place: .notch)
      } header: {
        Text("What shows")
      } footer: {
        Text("Pages and their order are under Widgets. Agent activity is read from session logs on this Mac; Sweetmac changes nothing and can’t approve or stop agents.")
      }
      Section {
        Toggle("Replace the macOS volume and brightness pop-ups", isOn: $controller.replaceVolume)
          .disabled(!controller.showVolume)
        if controller.showVolume && controller.replaceVolume && Permission.accessibility.status != .allowed {
          LabeledContent {
            Button("Allow…") { Permission.accessibility.request {} }
          } label: {
            Text("Allow Sweetmac under Accessibility to replace the pop-ups. Nothing else to turn on.")
              .foregroundStyle(.red)
          }
        }
      } header: {
        Text("Volume and brightness")
      } footer: {
        Text("Shown in the notch, or on glass under the menu bar of a screen without one. Brightness shows only while Sweetmac replaces the pop-ups. Keys that can’t change a display or speaker are left to macOS.")
      }
      Section {
        Toggle("Open the shelf when something is dragged near the notch", isOn: $controller.shelfOnDrag)
      } header: {
        Text("Shelf")
      } footer: {
        Text("Drop files, pictures, text or links on the notch to keep them in the Tray. The Tray page has to be on.")
      }
      Section {
        Text("Point at the notch to open it, and choose a page from the bar beneath. Swipe sideways with two fingers on Nook or Music to change tracks.")
          .foregroundStyle(.secondary)
      }
    }.formStyle(.grouped)
  }
}

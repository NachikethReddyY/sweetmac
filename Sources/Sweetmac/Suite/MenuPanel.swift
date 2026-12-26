import SwiftUI

/// The quick actions panel that hangs from the menu bar item. It is a non-activating panel, so
/// opening it or typing in it never brings Sweetmac's window forward or takes over from your app.
@MainActor final class MenuPanel {
  private unowned let app: AppDelegate
  private var panel: Panel?
  private var monitors: [Any] = []
  private var switching: NSObjectProtocol?
  /// The panel's top center, just under the menu bar item. It grows downward from here.
  private var anchor = CGPoint.zero
  private var screen = CGRect.zero
  private var live: MenuLive?

  init(app: AppDelegate) { self.app = app }

  var isShown: Bool { panel != nil }

  func toggle(from button: NSStatusBarButton?) {
    if isShown { return close() }
    guard let item = button?.window else { return }
    anchor = CGPoint(x: item.frame.midX, y: item.frame.minY - 4)
    screen = (item.screen ?? NSScreen.main)?.visibleFrame ?? item.frame

    let panel = Panel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    let display = item.screen?.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID
    let live = MenuLive(display: display ?? CGMainDisplayID())
    self.live = live
    let host = FirstClickHostingView(
      rootView: MenuTools(
        app: app, close: { [weak self] in self?.close() }, live: live, maxHeight: anchor.y - screen.minY - 64,
        resize: { [weak self] in self?.place($0) }))
    let size = host.fittingSize
    host.sizingOptions = []
    panel.contentView = host
    self.panel = panel
    place(size)
    panel.makeKeyAndOrderFront(nil)

    let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
    // Clicks in other apps, then clicks in Sweetmac's own windows, then Escape.
    monitors = [
      NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
        MainActor.assumeIsolated { self?.close() }
      },
      NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
        MainActor.assumeIsolated {
          // The menu bar item closes the panel through its own action.
          if let self, event.window !== self.panel, event.window !== item,
            event.window?.parent !== self.panel
          { self.close() }
        }
        return event
      },
      NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard event.keyCode == 53 else { return event }
        return MainActor.assumeIsolated {
          guard let self, event.window === self.panel else { return event }
          self.close()
          return nil
        }
      },
    ].compactMap { $0 }
    switching = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
  }

  private func place(_ size: CGSize) {
    guard let panel, size.width > 0, size.height > 0 else { return }
    let x = min(max(anchor.x - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)
    panel.setFrame(
      NSRect(x: x.rounded(), y: anchor.y - size.height, width: size.width, height: size.height),
      display: true)
    panel.invalidateShadow()
  }

  func close() {
    monitors.forEach(NSEvent.removeMonitor)
    monitors = []
    if let switching { NSWorkspace.shared.notificationCenter.removeObserver(switching) }
    switching = nil
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
    live?.stop()
    live = nil
  }
}

struct MenuTools: View {
  let app: AppDelegate
  let close: () -> Void
  @ObservedObject var live: MenuLive
  /// Taller than this, the tiles scroll.
  var maxHeight: CGFloat
  var resize: (CGSize) -> Void
  private let defaults: UserDefaults
  @State var timers: Bool
  @State private var editing: Bool
  /// Nil until the panel is first customised, so it follows the utilities that are on.
  @State private var saved: MenuLayout?
  @State private var height: CGFloat?
  @State private var drag: Drag?
  @Environment(\.accessibilityReduceMotion) private var still
  @ObservedObject private var store = UtilityStore.shared
  @ObservedObject private var switches = MacSwitches.shared
  @ObservedObject private var reminders = RemindersController.shared
  @ObservedObject private var recorder = ShotRecorder.shared

  private struct Drag {
    var id: String
    /// Where the tile was when taken hold of, and where it is now.
    var origin: CGPoint
    var at: CGPoint
    /// Where the tile last traded places. Nothing more moves until the pointer leaves it.
    var spent: CGRect?
  }

  private static let width: CGFloat = 320
  private static let cell = CGSize(width: 68, height: 60)
  private static let gap: CGFloat = 8

  init(
    app: AppDelegate, close: @escaping () -> Void, live: MenuLive, maxHeight: CGFloat = 2000, timers: Bool = false,
    editing: Bool = false, defaults: UserDefaults = .standard, resize: @escaping (CGSize) -> Void = { _ in }
  ) {
    self.app = app
    self.close = close
    self.live = live
    self.maxHeight = maxHeight
    self.resize = resize
    self.defaults = defaults
    _timers = State(initialValue: timers)
    _editing = State(initialValue: editing)
    _saved = State(initialValue: MenuLayout.load(defaults))
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    let catalog = MenuControl.catalog(app, store: store, live: live)
    let controls = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let sizes = controls.mapValues(\.sizes)
    let layout = saved ?? .standard(sizes)
    let shown = layout.shown(sizes)
    let packed = MenuLayout.pack(shown)
    let gridHeight = max(0, CGFloat(packed.rows) * (Self.cell.height + Self.gap) - Self.gap)
    VStack(spacing: 4) {
      header(layout)
      ScrollView {
        VStack(spacing: 10) {
          grid(shown, packed.cells, controls, layout)
            .frame(width: Self.width - 24, height: gridHeight, alignment: .topLeading)
          if shown.isEmpty {
            Text(catalog.isEmpty ? "Turn on a utility in Sweetmac to see its controls here." : "Add controls with Edit.")
              .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
          }
          if let problem = switches.problem {
            Text(problem).font(.system(size: 11)).foregroundStyle(.red).multilineTextAlignment(.center)
          }
          if editing {
            gallery(catalog, layout)
          } else if timers && store.isEnabled(.reminders) {
            ReminderMenu(controller: reminders).padding(12).modifier(TileSurface())
          }
        }
        .padding(.horizontal, 12).padding(.top, 7).padding(.bottom, 12)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(height: min(height ?? gridHeight + 19, maxHeight))
    }
    .frame(width: Self.width)
    .fixedSize(horizontal: false, vertical: true)
    .background(.regularMaterial, in: shape)
    .overlay(shape.strokeBorder(.primary.opacity(0.1)))
    .clipShape(shape)
    .onGeometryChange(for: CGSize.self) { $0.size } action: { resize($0) }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .onAppear { switches.refresh() }
    // The panel has the keyboard without the app being active, so draw controls as usable.
    .environment(\.controlActiveState, .key)
  }

  // MARK: Header

  private func header(_ layout: MenuLayout) -> some View {
    HStack(spacing: 2) {
      Text(editing ? "Edit Controls" : "Sweetmac").font(.headline)
      Spacer()
      if editing {
        Button("Reset") {
          change {
            defaults.removeObject(forKey: MenuLayout.key)
            saved = nil
          }
        }
        .buttonStyle(.plain).font(.system(size: 12)).padding(.horizontal, 8).disabled(saved == nil)
        Button { change { editing = false } } label: {
          Text("Done").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 12).frame(height: 22).background(Color.blue, in: Capsule())
        }.buttonStyle(PressStyle())
      } else {
        icon("slider.horizontal.3", "Edit Controls") {
          change {
            timers = false
            editing = true
          }
        }
        icon("magnifyingglass", "Quick Find  \(GlobalShortcut.find.key.label)") { run { app.find.open() } }
        icon("macwindow", "Open Sweetmac") { run { app.openSuite() } }
        icon("gearshape", "Settings") { run { app.settings() } }
        icon("power", "Quit Sweetmac") { app.quit() }
      }
    }
    .frame(height: 26)
    .padding(.leading, 18).padding(.trailing, 12).padding(.top, 11)
  }

  private func icon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 26, height: 24)
        .contentShape(Rectangle())
    }.buttonStyle(PressStyle()).foregroundStyle(.primary.opacity(0.7)).help(label).accessibilityLabel(label)
  }

  // MARK: Grid

  private static func frame(_ cell: MenuLayout.Cell) -> CGRect {
    CGRect(
      x: CGFloat(cell.column) * (Self.cell.width + gap), y: CGFloat(cell.row) * (Self.cell.height + gap),
      width: CGFloat(cell.columns) * (Self.cell.width + gap) - gap,
      height: CGFloat(cell.rows) * (Self.cell.height + gap) - gap)
  }

  private func grid(
    _ shown: [MenuLayout.Item], _ cells: [String: MenuLayout.Cell], _ controls: [String: MenuControl], _ layout: MenuLayout
  ) -> some View {
    let frames = cells.mapValues(Self.frame)
    return ZStack(alignment: .topLeading) {
      ForEach(shown) { item in
        if let control = controls[item.id], let frame = frames[item.id] {
          let held = drag?.id == item.id ? drag : nil
          let origin = held?.at ?? frame.origin
          place(control, item.size, frame.size, frames, layout)
            .scaleEffect(held == nil ? 1 : 1.06)
            .shadow(color: .black.opacity(held == nil ? 0 : 0.25), radius: 10, y: 5)
            .offset(x: origin.x, y: origin.y)
            .zIndex(held == nil ? 0 : 1)
        }
      }
    }
  }

  private func place(
    _ control: MenuControl, _ size: TileSize, _ extent: CGSize, _ frames: [String: CGRect], _ layout: MenuLayout
  ) -> some View {
    content(control, size)
      .frame(width: extent.width, height: extent.height)
      .allowsHitTesting(!editing)
      .accessibilityHidden(editing)
      .overlay {
        if editing {
          DragArea(
            moved: { dragged(control.id, from: $0, by: $1, frames, layout) },
            ended: { change { drag = nil } }
          )
            .accessibilityElement()
            .accessibilityLabel("\(control.title), \(size.label)")
            .accessibilityAction(named: "Move Earlier") { shift(control.id, by: -1, frames, layout) }
            .accessibilityAction(named: "Move Later") { shift(control.id, by: 1, frames, layout) }
        }
      }
      .overlay(alignment: .topLeading) {
        if editing {
          badge("minus", "Remove \(control.title)") { edit(layout) { $0.remove(control.id) } }
            .offset(x: -6, y: -6)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if editing && control.sizes.count > 1 {
          handle("Resize \(control.title)") { edit(layout) { $0.resize(control.id, among: control.sizes) } }
        }
      }
  }

  /// An arc round the tile's corner, clear of its name, as Control Center draws it.
  private func handle(_ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Path { $0.addArc(center: CGPoint(x: 4, y: 4), radius: 17, startAngle: .degrees(12), endAngle: .degrees(78), clockwise: false) }
        .stroke(.primary.opacity(0.6), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
    }.buttonStyle(PressStyle()).help(label).accessibilityLabel(label)
  }

  private func badge(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 9, weight: .bold))
        .frame(width: 19, height: 19)
        .background(Color(nsColor: .controlBackgroundColor), in: Circle())
        .overlay(Circle().strokeBorder(.primary.opacity(0.18)))
        .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
        .contentShape(Circle())
    }.buttonStyle(PressStyle()).help(label).accessibilityLabel(label)
  }

  private func dragged(
    _ id: String, from grip: CGPoint, by move: CGSize, _ frames: [String: CGRect], _ layout: MenuLayout
  ) {
    guard let frame = frames[id] else { return }
    var next = drag ?? Drag(id: id, origin: frame.origin, at: frame.origin)
    next.at = CGPoint(x: next.origin.x + move.width, y: next.origin.y + move.height)
    let pointer = CGPoint(x: next.at.x + grip.x, y: next.at.y + grip.y)
    // Tiles of different sizes can land back under the pointer, and would trade places for good.
    if next.spent?.contains(pointer) == false { next.spent = nil }
    let over = next.spent == nil ? frames.first { $0.key != id && $0.value.contains(pointer) } : nil
    next.spent = over?.value ?? next.spent
    drag = next
    if let over { edit(layout) { $0.move(id, onto: over.key) } }
  }

  private func shift(_ id: String, by step: Int, _ frames: [String: CGRect], _ layout: MenuLayout) {
    let order = layout.items.map(\.id).filter { frames[$0] != nil }
    guard let index = order.firstIndex(of: id), order.indices.contains(index + step) else { return }
    edit(layout) { $0.move(id, onto: order[index + step]) }
  }

  @ViewBuilder private func content(_ control: MenuControl, _ size: TileSize) -> some View {
    switch control.kind {
    case .action(let action):
      ButtonTile(
        title: action.title, subtitle: size == .small ? "" : action.shortcut, symbol: action.symbol, colors: control.colors,
        size: size, help: action.shortcut.isEmpty ? action.title : "\(action.title)  \(action.shortcut)"
      ) { run(action.run) }
    case .group(let actions):
      GroupTile(actions: actions, colors: control.colors, size: size) { run($0.run) }
    case .toggle(.awake):
      AwakeTile(awake: .shared, size: size, colors: control.colors) { change { switches.flip(.awake) } }
    case .toggle(let item):
      let on = switches.on.contains(item)
      ButtonTile(
        title: item.short, subtitle: item.momentary ? "" : on ? "On" : "Off",
        symbol: item.symbol, colors: control.colors, size: size, on: on, help: item.rawValue
      ) {
        // These leave the panel for somewhere else.
        if item.momentary { run { switches.flip(item) } } else { change { switches.flip(item) } }
      }
      .accessibilityAddTraits(on ? .isSelected : [])
    case .focus: FocusTile(controller: .shared, size: size)
    case .timers:
      TimersTile(store: reminders.store, size: size, expanded: timers) { change { timers.toggle() } }
    case .battery:
      BatteryTile(controller: .shared, size: size) { run { BatteryController.shared.togglePanel() } }
    case .playing: PlayingTile(live: live, size: size)
    case .volume:
      SliderTile(
        title: "Sound", symbol: live.muted ? "speaker.slash.fill" : "speaker.wave.3.fill", level: live.volume,
        dimmed: live.muted, set: live.setVolume
      ).onAppear { live.watchVolume() }
    case .brightness:
      SliderTile(title: "Display", symbol: "sun.max.fill", level: live.brightness, set: live.setBrightness)
    case .calendar:
      EventTile(calendar: .shared, open: { run { CalendarController.shared.togglePanel() } }) {
        close()
        CalendarController.shared.join($0)
      }
    }
  }

  // MARK: Gallery

  private func gallery(_ catalog: [MenuControl], _ layout: MenuLayout) -> some View {
    let waiting = catalog.filter { !layout.contains($0.id) }
    return VStack(alignment: .leading, spacing: 10) {
      Divider()
      Text(waiting.isEmpty ? "Every control is on the panel." : "Add Controls")
        .font(.system(size: 13, weight: .semibold))
      ForEach(MenuControl.Category.allCases, id: \.self) { category in
        let members = waiting.filter { $0.category == category }
        if !members.isEmpty {
          Text(category.rawValue).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.gap), count: 4), spacing: Self.gap) {
            ForEach(members) { control in
              Button {
                edit(layout) { $0.add(control.id, size: control.sizes[0]) }
              } label: {
                VStack(spacing: 4) {
                  GlyphBadge(symbol: control.symbol, colors: control.colors)
                    .overlay(alignment: .topTrailing) {
                      Image(systemName: "plus.circle.fill").font(.system(size: 13))
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .green)
                        .offset(x: 6, y: -5)
                    }
                  Text(control.title).font(.system(size: 10, weight: .medium)).multilineTextAlignment(.center)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(height: 28, alignment: .top)
                }
                .frame(maxWidth: .infinity).contentShape(Rectangle())
              }
              .buttonStyle(PressStyle()).help("Add \(control.title)").accessibilityLabel("Add \(control.title)")
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  // MARK: Changes

  private func change(_ work: () -> Void) {
    withAnimation(still ? nil : .spring(duration: 0.35, bounce: 0.25), work)
  }

  private func edit(_ layout: MenuLayout, _ work: (inout MenuLayout) -> Void) {
    var next = layout
    work(&next)
    guard next != layout else { return }
    next.save(defaults)
    change { saved = next }
  }

  /// Lets the panel leave the screen first, so it isn't captured or pasted into.
  private func run(_ action: @escaping @MainActor () -> Void) {
    close()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { action() }
  }
}

/// Follows a drag with AppKit's own mouse events: a SwiftUI drag inside the panel's scroll view can
/// go unheard.
private struct DragArea: NSViewRepresentable {
  /// Where the tile was taken hold of, from its top left, and how far the pointer has gone since.
  var moved: (CGPoint, CGSize) -> Void
  var ended: () -> Void

  final class Area: NSView {
    var moved: (CGPoint, CGSize) -> Void = { _, _ in }
    var ended: () -> Void = {}
    private var start = CGPoint.zero
    private var grip = CGPoint.zero
    private var dragging = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
      start = event.locationInWindow
      grip = convert(start, from: nil)
      dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
      let move = CGSize(width: event.locationInWindow.x - start.x, height: start.y - event.locationInWindow.y)
      guard dragging || hypot(move.width, move.height) > 3 else { return }
      dragging = true
      moved(grip, move)
    }

    override func mouseUp(with event: NSEvent) {
      if dragging { ended() }
      dragging = false
    }
  }

  func makeNSView(context: Context) -> Area { Area() }

  func updateNSView(_ view: Area, context: Context) {
    view.moved = moved
    view.ended = ended
  }
}

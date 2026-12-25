import Combine
import SwiftUI

/// Where the notch is, or where a stand-in goes on a screen without one.
struct NotchMetrics: Equatable {
  var width: CGFloat = 185
  var height: CGFloat = 32
  var physical = true

  static func of(_ screen: NSScreen) -> NotchMetrics {
    let top = screen.safeAreaInsets.top
    guard top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else {
      return NotchMetrics(height: max(24, screen.frame.maxY - screen.visibleFrame.maxY), physical: false)
    }
    return NotchMetrics(width: screen.frame.width - left.width - right.width, height: top, physical: true)
  }
}

/// Something that briefly takes over the notch.
enum NotchFlash: Equatable {
  case volume(Float, muted: Bool)
  case power(PowerState)
  case agent(AgentSession)
}

@MainActor final class NotchController: ObservableObject {
  static let shared = NotchController()

  let media = NotchMedia()
  let agents = AgentMonitor()
  let shelf: NotchShelf
  private let defaults: UserDefaults

  @Published private(set) var expanded = false
  @Published private(set) var flash: NotchFlash?
  @Published private(set) var timerText: String?
  @Published private(set) var events: [NotchEvent] = []
  @Published private(set) var busy: Set<Date> = []
  /// Shares of one, oldest first.
  @Published private(set) var cpu: [Double] = []
  @Published private(set) var battery: [Double] = []
  /// Something in the notch is being written, so it stays open and takes the keys.
  @Published var typing = false
  @Published var pinned = false
  /// Takes two-finger scrolling while the pointer is on something that slides.
  var slide: ((NSEvent) -> Void)?
  /// Something in the notch is being dragged, so straying outside it must not close it.
  var sliding = false {
    didSet { if oldValue && !sliding && !inside { hovering(false) } }
  }
  @Published private(set) var dropping = false
  @Published var run = PrompterRun()
  private var sampler = SystemSampler()
  private var beat: Timer?
  private var inside = false
  @Published private(set) var metrics = NotchMetrics()
  @Published private(set) var calendarProblem: String?
  @Published var showVolume: Bool { didSet { defaults.set(showVolume, forKey: "notchVolume") } }
  @Published var replaceVolume: Bool {
    didSet {
      defaults.set(replaceVolume, forKey: "notchReplaceVolume")
      updateKeys()
    }
  }
  @Published var showPower: Bool { didSet { defaults.set(showPower, forKey: "notchPower") } }
  @Published private(set) var showCalendar: Bool
  @Published var tab: NotchTab {
    didSet {
      defaults.set(tab.rawValue, forKey: "notchTab")
      scheduleLayout()
    }
  }
  /// A page shown for a moment, such as the tray under a dragged file, without forgetting `tab`.
  @Published private var visiting: NotchTab? { didSet { scheduleLayout() } }
  @Published var agentPicked: String?
  /// The order of the pages and Nook blocks, and which are hidden.
  @Published var arrangement: NotchLayout {
    didSet {
      defaults.set(try? JSONEncoder().encode(arrangement), forKey: "notchLayout")
      scheduleLayout()
    }
  }
  @Published var showAgents: Bool {
    didSet {
      defaults.set(showAgents, forKey: "notchAgents")
      updateAgents()
    }
  }

  private let volume = NotchVolume()
  private let keys = VolumeKeys()
  private let power = NotchPower()
  private lazy var calendar = NotchCalendar()
  private var enabled = false
  private var observation: AnyCancellable?
  private var changes: Set<AnyCancellable> = []
  private var screens: NSObjectProtocol?
  private var scrolls: Any?
  private var panel: Panel?
  private var expiry: DispatchWorkItem?
  /// An agent that finished during quiet time.
  private var held: AgentSession?
  private var hover: DispatchWorkItem?
  private var shrink: DispatchWorkItem?
  private var swipe: CGFloat = 0
  private var swiped = false

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    shelf = NotchShelf(defaults: defaults)
    showVolume = defaults.object(forKey: "notchVolume") as? Bool ?? true
    replaceVolume = defaults.bool(forKey: "notchReplaceVolume")
    showPower = defaults.object(forKey: "notchPower") as? Bool ?? true
    showCalendar = defaults.bool(forKey: "notchCalendar")
    tab = NotchTab(rawValue: defaults.string(forKey: "notchTab") ?? "") ?? .nook
    showAgents = defaults.object(forKey: "notchAgents") as? Bool ?? true
    arrangement = defaults.data(forKey: "notchLayout").flatMap { try? JSONDecoder().decode(NotchLayout.self, from: $0) }
      ?? NotchLayout()
  }

  var replacingVolume: Bool { keys.running }

  // MARK: Lifecycle

  func observe() {
    observation = UtilityStore.shared.$installations
      .map { $0["notch"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] enabled in self?.setEnabled(enabled) }
  }

  private func setEnabled(_ on: Bool) {
    guard on != enabled else { return }
    enabled = on
    guard on else {
      changes = []
      held = nil
      media.stop()
      agents.stop()
      Ambient.shared.stop()
      volume.stop()
      keys.stop()
      power.stop()
      if let screens { NotificationCenter.default.removeObserver(screens) }
      screens = nil
      if let scrolls { NSEvent.removeMonitor(scrolls) }
      scrolls = nil
      expiry?.cancel()
      hover?.cancel()
      beat?.invalidate()
      expanded = false
      typing = false
      pinned = false
      flash = nil
      panel?.orderOut(nil)
      panel = nil
      return
    }
    media.start()
    volume.changed = { [weak self] level, muted in
      guard let self, showVolume else { return }
      present(.volume(level, muted: muted))
    }
    volume.start()
    keys.handle = { [weak self] key, down, fine in self?.press(key, down: down, fine: fine) ?? false }
    updateKeys()
    power.changed = { [weak self] state in
      guard let self, showPower else { return }
      present(.power(state))
    }
    power.start()
    FocusController.shared.$menuTitle.combineLatest(RemindersController.shared.$menuTitle)
      .sink { [weak self] focus, reminder in
        self?.timerText = focus ?? reminder
        self?.scheduleLayout()
      }.store(in: &changes)
    media.$track.removeDuplicates().sink { [weak self] _ in self?.scheduleLayout() }.store(in: &changes)
    screens = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.layout() } }
    // Two fingers across the open notch skip tracks.
    agents.finished = { [weak self] session in
      if QuietTime.now { self?.held = session } else { self?.present(.agent(session)) }
    }
    // The latest banner held back shows once it is no longer in the way.
    FocusController.shared.$menuTitle.map { _ in }.merge(with: ShotRecorder.shared.$phase.map { _ in })
      .receive(on: DispatchQueue.main)
      .sink { [weak self] in
        guard let self, let session = held, !QuietTime.now else { return }
        held = nil
        present(.agent(session))
      }.store(in: &changes)
    agents.$sessions.removeDuplicates().sink { [weak self] _ in self?.scheduleLayout() }.store(in: &changes)
    updateAgents()
    scrolls = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
      MainActor.assumeIsolated {
        guard let self, event.window === self.panel else { return }
        self.scroll(event)
      }
      return event
    }
    makePanel()
  }

  private func updateAgents() {
    if enabled && showAgents { agents.start() } else { agents.stop() }
    scheduleLayout()
  }

  var pages: [NotchTab] {
    let shown = arrangement.orderedPages.filter {
      !arrangement.hiddenPages.contains($0.rawValue) && ($0 != .agents || showAgents) && ($0 != .plugins || hasPlugins)
    }
    return shown.isEmpty ? [.nook] : shown
  }
  private var hasPlugins: Bool { UtilityStore.shared.isEnabled(.studio) && !PluginStore.shared.on.isEmpty }
  /// Which page the open notch shows.
  var page: NotchTab {
    let wanted = visiting ?? tab
    return pages.contains(wanted) ? wanted : pages[0]
  }

  func show(_ new: NotchTab) {
    typing = false
    slide = nil
    visiting = nil
    tab = new
    if new == .plugins { PluginStore.shared.refresh() }
  }

  /// Opens on a page something was just sent to, and closes again if nobody comes to look.
  func reveal(_ page: NotchTab) {
    guard enabled else { return }
    show(page)
    setExpanded(true)
    hover?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, !inside else { return }
      hovering(false)
    }
    hover = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
  }

  /// Starts writing in the notch, which needs the keyboard.
  func type() {
    typing = true
    panel?.makeKey()
  }

  /// The banner under the camera, for news too long for the sides of it.
  var banner: AgentSession? {
    if !expanded, case .agent(let session) = flash { session } else { nil }
  }

  // MARK: Volume and power

  private func updateKeys() {
    if enabled && replaceVolume {
      if !keys.start() {
        _ = AXIsProcessTrustedWithOptions(
          [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
      }
    } else {
      keys.stop()
    }
    objectWillChange.send()
  }

  private func press(_ key: VolumeKey, down: Bool, fine: Bool) -> Bool {
    guard let level = volume.level else { return false }
    guard down else { return true }
    let step: Float = fine ? 1 / 64 : 1 / 16
    var muted = volume.muted
    var next = level
    if key == .mute {
      muted.toggle()
    } else {
      muted = false
      next = min(1, max(0, level + (key == .up ? step : -step)))
      volume.set(level: next)
    }
    volume.set(muted: muted)
    present(.volume(next, muted: muted))
    return true
  }

  private func present(_ flash: NotchFlash) {
    self.flash = flash
    layout()
    expiry?.cancel()
    let work = DispatchWorkItem { [weak self] in
      self?.flash = nil
      self?.layout()
    }
    expiry = work
    let seconds: Double =
      switch flash {
      case .volume: 1.4
      case .power: 3
      case .agent: 4
      }
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
  }

  // MARK: Calendar

  func setCalendar(_ on: Bool) {
    calendarProblem = nil
    guard on else {
      showCalendar = false
      defaults.set(false, forKey: "notchCalendar")
      events = []
      busy = []
      return
    }
    Task {
      let allowed = await calendar.requestAccess()
      showCalendar = allowed
      defaults.set(allowed, forKey: "notchCalendar")
      readCalendar()
      if !allowed { calendarProblem = "Allow Sweetmac in System Settings → Privacy & Security → Calendars." }
    }
  }

  // MARK: Opening and closing

  /// Files held over the notch open the tray to take them.
  func drop(_ over: Bool) {
    dropping = over
    if over {
      hover?.cancel()
      visiting = .tray
      setExpanded(true)
    } else if !inside {
      hovering(false)
    }
  }

  func hovering(_ inside: Bool) {
    self.inside = inside
    hover?.cancel()
    if !inside && (pinned || typing || dropping || sliding) { return }
    // A short pause, so passing the pointer along the menu bar doesn't open it.
    let work = DispatchWorkItem { [weak self] in self?.setExpanded(inside) }
    hover = work
    DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? 0.18 : 0.3), execute: work)
  }

  func setExpanded(_ open: Bool) {
    guard open != expanded else { return }
    beat?.invalidate()
    beat = nil
    if open {
      readCalendar()
      NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
      tick()
      let beat = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
      RunLoop.main.add(beat, forMode: .common)
      self.beat = beat
    } else {
      typing = false
      slide = nil
      run = PrompterRun()
      visiting = nil
    }
    expanded = open
    layout()
  }

  /// Readings are only taken while there is someone to see them.
  private func tick() {
    for reading in sampler.sample() {
      guard let share = reading.fraction else { continue }
      if reading.metric == .cpu && reading.value != "–" { cpu = Array((cpu + [share]).suffix(30)) }
      if reading.metric == .battery { battery = Array((battery + [share]).suffix(30)) }
    }
    DockMedia.shared.refresh()
    if page == .plugins { PluginStore.shared.refresh() }
  }

  private func readCalendar() {
    events = showCalendar ? calendar.upcoming() : []
    busy = showCalendar ? calendar.busyDays() : []
  }

  /// The buttons on one side of the open notch.
  func actions(left: Bool) -> [NotchAction] {
    (left ? arrangement.leftActions : arrangement.rightActions).filter {
      $0.tool.map { UtilityStore.shared.isEnabled($0) } ?? true
    }
  }

  func perform(_ action: NotchAction) {
    // These stay on the notch; the rest open something else and get out of its way.
    switch action {
    case .mute:
      let muted = !volume.muted
      volume.set(muted: muted)
      return
    case .focus: return FocusController.shared.toggle()
    case .awake: return MacSwitches.shared.flip(.awake)
    default: break
    }
    setExpanded(false)
    switch action {
    case .settings: NotificationCenter.default.post(name: .openSuitePage, object: SuitePage.notch)
    case .studio: NotificationCenter.default.post(name: .openSuitePage, object: SuitePage.studio)
    case .screenshot: ScreenshotController.shared.run(.area)
    case .clipboard: NotificationCenter.default.post(name: .openClipboard, object: nil)
    case .notes: NotesController.shared.open()
    case .float: FloatController.shared.floatVideo()
    case .mute, .focus, .awake: break
    }
  }

  private func scroll(_ event: NSEvent) {
    if let slide { return slide(event) }
    // Elsewhere, sideways scrolling belongs to the page.
    guard page == .nook || page == .music else { return }
    if event.phase == .began {
      swipe = 0
      swiped = false
    }
    swipe += event.scrollingDeltaX
    guard expanded, !swiped, abs(swipe) > 60 else { return }
    swiped = true
    // Follows the fingers, whichever way scrolling is set.
    let left = (swipe < 0) == event.isDirectionInvertedFromDevice
    DockMedia.shared.skip(left ? .next : .previous)
  }

  // MARK: Window

  /// The black shape.
  var size: CGSize {
    if expanded {
      let body = page == .nook ? arrangement.nookSize : page.body
      let scale = arrangement.scale
      let room = (screen?.frame.width ?? 1440) - 24 - sides
      return CGSize(width: min((body.width + 72) * scale, room), height: metrics.height + (body.height + 18) * scale)
    }
    if banner != nil { return CGSize(width: max(380, metrics.width + 120), height: metrics.height + 56) }
    let wing: CGFloat =
      if flash != nil { 98 }
      else if timerText != nil { 68 }
      else if !agents.working.isEmpty { 46 }
      else if media.track?.playing == true { 46 }
      else { 0 }
    return CGSize(width: metrics.width + wing * 2, height: metrics.height)
  }

  /// Room for the side buttons, the same on both so the notch stays centred.
  var sides: CGFloat { actions(left: true).isEmpty && actions(left: false).isEmpty ? 0 : 104 }

  /// The window also holds the bar of pages and room for the shadow.
  private var frameSize: CGSize {
    let size = size
    if expanded { return CGSize(width: max(size.width + sides, 520) + 24, height: size.height + 8 + 38 + 22) }
    if banner != nil { return CGSize(width: size.width + 24, height: size.height + 22) }
    return size
  }

  /// Room for the largest page with its bar of pages.
  static let canvas: CGSize = {
    let bodies = NotchTab.allCases.map(\.body)
    let most = NotchScale.spacious.factor
    return CGSize(
      width: (max(bodies.map(\.width).max()!, NotchLayout.widest) + 72) * most + 160, height: bodies.map(\.height).max()! * most + 180)
  }()

  /// Nothing to show and no notch to sit behind.
  private var hidden: Bool {
    !metrics.physical && !expanded && flash == nil && timerText == nil && media.track?.playing != true
      && agents.working.isEmpty
  }

  private var screen: NSScreen? {
    NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
  }

  private func makePanel() {
    let panel = Panel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    let host = FirstClickHostingView(rootView: NotchView(controller: self, media: media, agents: agents, shelf: shelf))
    host.sizingOptions = []
    // The shape belongs in the area beside the notch that views normally keep clear of.
    host.safeAreaRegions = []
    // The view keeps one size and the window only shows as much of it as it needs. Resizing
    // the view along with the window made SwiftUI animate the jump, so the notch came loose.
    let canvas = Self.canvas
    host.frame = CGRect(origin: .zero, size: canvas)
    let holder = NSView(frame: host.frame)
    holder.clipsToBounds = true
    holder.addSubview(host)
    panel.contentView = holder
    self.panel = panel
    layout()
  }

  /// Publishers call out before the value is stored.
  private func scheduleLayout() {
    DispatchQueue.main.async { [weak self] in self?.layout() }
  }

  /// Grows at once and shrinks after the spring settles, so nothing is clipped on the way.
  private func layout() {
    guard let panel, let screen else { return }
    let metrics = NotchMetrics.of(screen)
    if metrics != self.metrics { self.metrics = metrics }
    shrink?.cancel()
    // Even sizes, so the view stays centred to the point as the window changes.
    let even = { (value: CGFloat) in (value / 2).rounded(.up) * 2 }
    let target = CGSize(width: even(frameSize.width), height: even(frameSize.height))
    let current = panel.frame.size
    let roomy = CGSize(width: max(target.width, current.width), height: max(target.height, current.height))
    let place = { [weak panel] (size: CGSize) in
      panel?.setFrame(
        NSRect(
          x: (screen.frame.midX - size.width / 2).rounded(), y: screen.frame.maxY - size.height,
          width: size.width, height: size.height), display: true)
      // The view stays put at the top centre while the window changes around it.
      let canvas = Self.canvas
      panel?.contentView?.subviews.first?.setFrameOrigin(
        CGPoint(x: (size.width - canvas.width) / 2, y: size.height - canvas.height))
    }
    if hidden {
      let work = DispatchWorkItem { [weak panel] in panel?.orderOut(nil) }
      shrink = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
      return
    }
    place(roomy)
    panel.orderFrontRegardless()
    if roomy != target {
      let work = DispatchWorkItem { place(target) }
      shrink = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }
  }
}

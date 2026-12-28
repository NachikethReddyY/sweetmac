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

/// News for the island, which `IslandStack` shows one at a time.
enum NotchFlash: Equatable {
  case level(SoundOrLight)
  case power(PowerState)
  case batteryNotice(BatteryNotice)
  /// A Bluetooth device that has come, gone or is running down.
  case device(DeviceAlert)
  /// An agent that has finished, and one that can't go on without an answer.
  case agent(AgentSession)
  case asks(AgentSession)
  /// Something started behind what the island is kept on.
  case joined(LiveKind)
}

@MainActor final class NotchController: ObservableObject {
  static let shared = NotchController()

  let media = NotchMedia()
  let agents = AgentMonitor()
  let shelf: NotchShelf
  private let defaults: UserDefaults

  @Published private(set) var expanded = false
  /// What is under way, and the one island that shows it.
  @Published private(set) var items: [LiveItem] = []
  @Published private(set) var stack = IslandStack()
  /// The activity on the island is open, on this side of the camera.
  @Published private(set) var card: IslandHover.Side?
  /// Counts the droplets that have rejoined, each with a ripple.
  @Published private(set) var merges = 0
  /// The pointer is on some news, which stays until it leaves.
  @Published private var holding = false
  private var pointing = IslandHover()
  /// Agents already known to be waiting for an answer.
  private var asked: Set<String> = []
  /// Stands in for what is really under way, for drawing and tests.
  var sample: (() -> [LiveItem])? { didSet { layout() } }
  var flash: NotchFlash? { stack.current?.flash }
  /// How the Mac is doing, sampled while the island is enabled.
  @Published private(set) var stats = NotchStats()
  /// More height for the list under the music player.
  @Published var musicRoom: CGFloat = 0 { didSet { if musicRoom != oldValue { layout() } } }
  /// Something in the notch is being written, so it stays open and takes the keys.
  @Published var typing = false
  @Published var pinned = false
  /// Takes two-finger scrolling while the pointer is on something that slides.
  var slide: ((NSEvent) -> Void)?
  /// Something in the notch is being dragged, so straying outside it must not close it.
  var sliding = false {
    didSet { if oldValue && !sliding && !inside { hovering(false) } }
  }
  /// Something is being dragged over the notch, or on its way there.
  @Published private(set) var dropping = false
  private var targeted = false
  private let drags = NotchDragWatch()
  /// Opens the shelf as soon as a drag comes near, not only once it is on the notch.
  @Published var shelfOnDrag: Bool {
    didSet {
      defaults.set(shelfOnDrag, forKey: "notchDragOpens")
      updateDrags()
    }
  }
  @Published var run = PrompterRun()
  @Published var nookExpanded = false { didSet { scheduleLayout() } }
  private var sampler: SystemSampler?
  private var statsTimer: Timer?
  private var beat: Timer?
  private var inside = false
  @Published private(set) var metrics = NotchMetrics()
  /// Volume and brightness.
  @Published var showVolume: Bool {
    didSet {
      defaults.set(showVolume, forKey: "notchVolume")
      updateKeys()
      if !showVolume {
        hud?.hide(immediately: true)
        clearIslandLevel()
      }
    }
  }
  /// Takes the volume and brightness keys, which keeps the macOS pop-ups away.
  @Published var replaceVolume: Bool {
    didSet {
      defaults.set(replaceVolume, forKey: "notchReplaceVolume")
      updateKeys()
      if enabled && replaceVolume && !replacingVolume { Permission.accessibility.request {} }
    }
  }
  @Published var showPower: Bool { didSet { defaults.set(showPower, forKey: "notchPower") } }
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
      updateDevices()
    }
  }
  @Published var showAgents: Bool {
    didSet {
      defaults.set(showAgents, forKey: "notchAgents")
      updateAgents()
    }
  }

  private let levels = LevelControl()
  private var volume: NotchVolume { levels.volume }
  private var hud: LevelHUD?
  /// Shown for a moment on an island that is already open.
  @Published private(set) var openLevel: SoundOrLight?
  private var openLevelExpiry: DispatchWorkItem?
  private let power = NotchPower()
  let bluetooth = BluetoothMonitor()
  private var enabled = false
  private var highlightPresented = false
  private var observation: AnyCancellable?
  private var changes: Set<AnyCancellable> = []
  private var screens: NSObjectProtocol?
  private var scrolls: Any?
  private var pointerMonitor: Any?
  private var localPointerMonitor: Any?
  private var activeDisplay: CGDirectDisplayID?
  @Published var followsDisplays: Bool {
    didSet {
      defaults.set(followsDisplays, forKey: "notchFollowsDisplays")
      if !followsDisplays { activeDisplay = nil }
      scheduleLayout()
    }
  }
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
    followsDisplays = defaults.object(forKey: "notchFollowsDisplays") as? Bool ?? true
    shelf = NotchShelf(defaults: defaults)
    showVolume = defaults.object(forKey: "notchVolume") as? Bool ?? true
    replaceVolume = defaults.object(forKey: "notchReplaceVolume") as? Bool ?? true
    showPower = defaults.object(forKey: "notchPower") as? Bool ?? true
    shelfOnDrag = defaults.object(forKey: "notchDragOpens") as? Bool ?? true
    tab = NotchTab(rawValue: defaults.string(forKey: "notchTab") ?? "") ?? .nook
    showAgents = defaults.object(forKey: "notchAgents") as? Bool ?? true
    arrangement = defaults.data(forKey: "notchLayout").flatMap { try? JSONDecoder().decode(NotchLayout.self, from: $0) }
      ?? NotchLayout()
  }

  var replacingVolume: Bool { levels.running }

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
      drags.stop()
      targeted = false
      dropping = false
      media.stop()
      agents.stop()
      Ambient.shared.stop()
      volume.stop()
      levels.takeKeys(false)
      hud?.panel.orderOut(nil)
      hud = nil
      power.stop()
      bluetooth.stop()
      if let screens { NotificationCenter.default.removeObserver(screens) }
      screens = nil
      if let scrolls { NSEvent.removeMonitor(scrolls) }
      scrolls = nil
      if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
      if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
      pointerMonitor = nil
      localPointerMonitor = nil
      activeDisplay = nil
      expiry?.cancel()
      openLevelExpiry?.cancel()
      openLevel = nil
      hover?.cancel()
      beat?.invalidate()
      beat = nil
      statsTimer?.invalidate()
      statsTimer = nil
      sampler = nil
      stats = NotchStats()
      expanded = false
      typing = false
      pinned = false
      stack = IslandStack()
      items = []
      card = nil
      holding = false
      pointing = IslandHover()
      asked = []
      panel?.orderOut(nil)
      panel = nil
      return
    }
    media.start()
    let statsTimer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.updateStats(periodic: true) }
    }
    statsTimer.tolerance = 0.2
    RunLoop.main.add(statsTimer, forMode: .common)
    self.statsTimer = statsTimer
    hud = LevelHUD()
    levels.show = { [weak self] level, screen in self?.show(level, on: screen) }
    levels.changed = { [weak self] in self?.objectWillChange.send() }
    levels.handledKey = { ShotRecorder.shared.noteHandledMediaKey($0) }
    volume.start()
    updateKeys()
    power.changed = { [weak self] state in
      guard let self, showPower else { return }
      present(.power(state))
    }
    power.start()
    bluetooth.watch.alert = { [weak self] in self?.heard($0) }
    updateDevices()
    FocusController.shared.$menuTitle.combineLatest(RemindersController.shared.$menuTitle)
      .sink { [weak self] _ in self?.scheduleLayout() }.store(in: &changes)
    let awake = KeepAwake.shared
    awake.$reason.map { _ in }.merge(with: awake.$minutesLeft.map { _ in }, awake.$lid.map { _ in })
      .sink { [weak self] in self?.scheduleLayout() }.store(in: &changes)
    DockMedia.shared.$sources.sink { [weak self] _ in self?.scheduleLayout() }.store(in: &changes)
    media.$track.removeDuplicates().sink { [weak self] _ in self?.scheduleLayout() }.store(in: &changes)
    screens = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.observeDisplayPointer(); self?.layout() } }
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
    agents.$sessions.removeDuplicates().sink { [weak self] sessions in
      self?.heed(sessions)
      self?.scheduleLayout()
    }.store(in: &changes)
    updateAgents()
    scrolls = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
      MainActor.assumeIsolated {
        guard let self, event.window === self.panel else { return }
        self.scroll(event)
      }
      return event
    }
    makePanel()
    if NSScreen.screens.count > 1 { observeDisplayPointer() }
    drags.zone = { [weak self] in self?.dragZone ?? .zero }
    drags.changed = { [weak self] _ in self?.redrop() }
    updateDrags()
  }

  private func updateDrags() {
    if enabled && shelfOnDrag { drags.start() } else { drags.stop() }
    redrop()
  }

  /// Around the notch, with room to spare, and the whole panel once it is open.
  private var dragZone: CGRect {
    guard let screen, pages.contains(.tray) else { return .zero }
    let width = metrics.width + 200
    let height = metrics.height + 64
    let near = CGRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
    guard dropping, expanded, let panel else { return near }
    return near.union(panel.frame)
  }

  private func updateDevices() {
    if enabled && arrangement.announces(.devices) {
      bluetooth.start()
    } else {
      bluetooth.stop()
      if case .device(let device)? = flash {
        stack.withdraw(source: NotchFlash.device(device).source, now: .now)
        layout()
        pace()
      }
    }
  }

  func heard(_ device: DeviceAlert) {
    guard arrangement.announces(.devices) else { return }
    present(.device(device))
  }

  private func updateAgents() {
    if enabled && showAgents { agents.start() } else { agents.stop() }
    scheduleLayout()
  }

  var pages: [NotchTab] {
    let shown = arrangement.orderedPages.filter {
      // Plugins stays while it is the page in use, to say why it is empty.
      !arrangement.hiddenPages.contains($0.rawValue) && ($0 != .agents || showAgents)
        && ($0 != .plugins || hasPlugins || tab == .plugins)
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
    if followsDisplays, let screen = NSScreen.underPointer, activeDisplay != screen.displayID {
      activeDisplay = screen.displayID
      layout()
    }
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

  // MARK: Volume, brightness and power

  private func updateKeys() {
    levels.takeKeys(enabled && showVolume && replaceVolume)
    objectWillChange.send()
  }

  /// The way in for every level: on the island if that screen has a notch, or else on glass
  /// under the menu bar.
  private func show(_ level: SoundOrLight, on screen: NSScreen) {
    guard enabled, showVolume else { return }
    let metrics = NotchMetrics.of(screen)
    let open = (expanded || card != nil) && screen == self.screen
    switch LevelRules.place(notch: metrics.physical, open: open) {
    case .island:
      hud?.hide(immediately: true)
      if followsDisplays && !expanded && screen != self.screen {
        activeDisplay = screen.displayID
        layout()
      }
      present(.level(level))
    case .openIsland:
      hud?.hide(immediately: true)
      showOpen(level)
    case .pill:
      clearIslandLevel()
      hud?.show(level, on: screen.frame, below: open ? frameSize.height : metrics.height)
    }
  }

  private func clearIslandLevel() {
    openLevelExpiry?.cancel()
    if openLevel != nil { openLevel = nil }
    let wasShowingLevel: Bool = if case .level = flash { true } else { false }
    stack.withdraw(source: "level", now: .now)
    if wasShowingLevel {
      layout()
      pace()
    }
  }

  func showOpen(_ level: SoundOrLight) {
    openLevel = level
    openLevelExpiry?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.openLevel = nil }
    openLevelExpiry = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
  }

  func setHighlightPresented(_ presented: Bool) {
    guard highlightPresented != presented else { return }
    highlightPresented = presented
    guard enabled else { return }
    if presented {
      hover?.cancel()
      if !expanded && card == nil { cover(true) }
      panel?.orderOut(nil)
    } else {
      if !expanded && card == nil { cover(false) }
      layout()
    }
  }

  /// Accept the notice even when the Island is busy. Its queue decides when to show it.
  func presentBatteryNotice(_ notice: BatteryNotice) -> Bool {
    guard enabled, showPower, panel != nil, screen != nil else { return false }
    present(.batteryNotice(notice))
    return true
  }

  func dismissBatteryNotice() {
    let wasShowing: Bool = if case .batteryNotice = flash { true } else { false }
    stack.withdraw(source: "battery-notice", now: .now)
    if wasShowing {
      holding = false
      layout()
      pace()
    }
  }

  /// The way in for all news. One thing is shown at a time; the rest waits its turn.
  func present(_ flash: NotchFlash) {
    // An open agent already shows its own news.
    if card != nil, let kind = flash.agent, stack.shown == .agent(kind) { return }
    guard stack.post(flash, now: .now) else { return }
    layout()
    pace()
  }

  // MARK: Opening and closing

  /// Something held over the notch opens the tray to take it.
  func drop(_ over: Bool) {
    targeted = over
    redrop()
  }

  private func redrop() {
    let over = (targeted || drags.near) && pages.contains(.tray)
    guard over != dropping else { return }
    dropping = over
    if over {
      hover?.cancel()
      visiting = .tray
      setExpanded(true)
    } else if !inside {
      hovering(false)
    }
  }

  /// Keeps what was dropped on the notch in the tray.
  func take(_ providers: [NSItemProvider]) -> Bool {
    guard pages.contains(.tray) else { return false }
    // Finder may advertise a text file's contents through the SwiftUI providers.
    // Read its original file URLs from the drag pasteboard before it is cleared.
    let originals = NotchDrop.fileURLs(from: NSPasteboard(name: .drag))
    if !originals.isEmpty {
      shelf.add(files: originals)
      return true
    }
    Task {
      var files: [URL] = []
      for provider in providers {
        if let file = await NotchDrop.file(from: provider) { files.append(file) }
      }
      guard !files.isEmpty else { return NSSound.beep() }
      shelf.add(files: files)
      NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }
    return true
  }

  /// Where the pointer is on the island, or nil once it is off it.
  func pointer(at point: CGPoint?) { self.point(to: point.flatMap(island.hit)) }

  private func hovering(_ inside: Bool) { point(to: inside ? .notch : nil, again: true) }

  private func point(to target: IslandHover.Target?, again: Bool = false) {
    inside = target != nil
    if !inside && (pinned || typing || dropping || sliding) {
      hover?.cancel()
      return
    }
    if holding != (target == .news) {
      holding.toggle()
      if holding { expiry?.cancel() } else { pace(after: 0.8) }
      layout()
    }
    switch pointing.move(to: target, again: again) {
    case .same: break
    case .settled: hover?.cancel()
    case .after(let seconds):
      hover?.cancel()
      let work = DispatchWorkItem { [weak self] in self?.settle() }
      hover = work
      DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
  }

  private func settle() {
    pointing.settle()
    switch pointing.open {
    case .panel: setExpanded(true)
    case .card(let side): setCard(side)
    case nil:
      setExpanded(false)
      setCard(nil)
    }
  }

  func setExpanded(_ open: Bool) {
    guard open != expanded else { return }
    pointing.set(open ? .panel : nil)
    cover(open)
    beat?.invalidate()
    beat = nil
    if open {
      CalendarController.shared.checkAccess()
      NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
      let beat = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
      beat.tolerance = 0.1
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
    if open { refreshPanels() }
  }

  private func tick() {
    refreshPanels()
  }

  private func updateStats(periodic: Bool = false) {
    guard enabled && !ScreenLock.shared.locked else { return }
    guard periodic || sampler == nil else { return }
    var next = sampler ?? SystemSampler()
    var history = stats
    history.take(next.sample())
    sampler = next
    stats = history
  }

  private func refreshPanels() {
    DockMedia.shared.refresh()
    if page == .plugins { PluginStore.shared.refresh() }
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
    guard expanded else { return turn(event) }
    if let slide { return slide(event) }
    // Elsewhere, sideways scrolling belongs to the page.
    guard page == .music else { return }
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

  // MARK: The island

  /// Where everything goes just now. The panel's window also holds the bar of pages.
  var island: IslandLayout {
    let item = shownItem
    let news = stack.current
    let face: IslandLayout.Face =
      if expanded {
        .panel(size, window: CGSize(width: max(size.width + sides, 520), height: size.height + 46))
      } else if card != nil {
        .tucked
      } else if let news, !news.flash.droplet, !news.flash.belowNotch {
        .banner
      } else if let item {
        .compact(wing: item.wing + (stack.order.count > 1 ? 7 : 0))
      } else {
        .bare
      }
    var layout = IslandLayout(metrics: metrics, screen: screen?.frame.width ?? 1440, face: face)
    layout.side = side
    layout.cardHeight = item?.cardHeight ?? 112
    if let news, news.flash.droplet, !stack.rejoining { layout.bead = holding ? .wide : .ball }
    if let news, news.flash.belowNotch {
      layout.pendant = news.flash.agent == nil ? .level : .completion
    }
    return layout
  }

  var shownItem: LiveItem? { items.first { $0.kind == stack.shown } }

  /// The side a card opened on, remembered while it closes.
  private var side = IslandHover.Side.left

  private func refreshItems() {
    let found = sample?() ?? liveItems()
    if found != items { items = found }
    if let kept = stack.kept, !found.contains(where: { $0.kind == kept }) { return setCard(nil) }
    var next = stack
    let joined = next.sync(
      found.filter { $0.active || $0.kind == stack.kept }.map { ($0.kind, $0.needsYou) }, now: .now)
    if next != stack { stack = next }
    joined.forEach { present(.joined($0)) }
  }

  func playerPlacementChanged() {
    if enabled { scheduleLayout() }
  }

  private func liveItems() -> [LiveItem] {
    var found = LiveItem.agents(agents.sessions)
    let focus = FocusController.shared
    if arrangement.announces(.focus), UtilityStore.shared.isEnabled(.focus), focus.store.clock.started {
      found.append(.focus(LiveTimer(
        title: focus.store.clock.phase.title, detail: "\(Int(focus.store.length / 60)) minutes",
        time: focus.menuTitle ?? focus.store.time(), left: focus.store.progress(), running: focus.menuTitle != nil)))
    }
    let reminders = RemindersController.shared
    if arrangement.announces(.reminders), let time = reminders.menuTitle, let next = reminders.store.active.first {
      found.append(.reminder(LiveTimer(
        title: next.title, detail: "\(next.minutes) minute timer", time: time, left: next.progress())))
    }
    let awake = KeepAwake.shared
    // Focus and the recorder show themselves.
    if arrangement.announces(.awake), let reason = awake.reason, reason != .focus, reason != .recording {
      found.append(.awake(LiveTimer(
        title: awake.lid == .on ? "Awake, lid may close" : "Keeping awake", detail: awake.status,
        time: awake.minutesLeft.map { $0 < 60 ? "\($0)m" : "\($0 / 60)h\($0 % 60)" } ?? "On",
        left: awake.minutesLeft == nil ? 1 : awake.share)))
    }
    guard arrangement.announces(.music), !DockPlayerController.shared.present else { return found }
    let track = media.track.map { LiveTrack(title: $0.title, artist: $0.artist, playing: $0.playing) }
    if let track, track.playing {
      found.append(.music(track))
    } else if watching, let source = DockMedia.shared.current, source.playing == true || track == nil {
      // A video in a browser, say, which only Dock Shelf looks for.
      found.append(.music(LiveTrack(
        title: source.title, artist: source.detail, playing: source.playing == true, source: source)))
    } else if let track {
      found.append(.music(track))
    }
    return found
  }

  /// Dock Shelf is keeping up with what plays. Otherwise what it last found may be long over.
  private var watching: Bool {
    let config = DockShelfStore.shared.config
    return UtilityStore.shared.isEnabled(.dockshelf) && (config.hasPlayer || config.showsDockPlayer)
  }

  /// Notices agents that have started or stopped waiting for an answer.
  private func heed(_ sessions: [AgentSession]) {
    let waiting = sessions.filter { $0.question != nil }
    let known = asked
    asked = Set(waiting.map(\.id))
    let answered = known.subtracting(asked)
    for id in answered { stack.withdraw(source: "agent-\(id)", now: .now) }
    if !answered.isEmpty { pace() }
    if !QuietTime.now { waiting.filter { !known.contains($0.id) }.forEach { present(.asks($0)) } }
  }

  /// Runs the clock for the news on show, unless the pointer is holding it.
  private func pace(after seconds: Double? = nil) {
    expiry?.cancel()
    guard !holding, let wait = stack.wait else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      if stack.expire(now: .now) { merges += 1 }
      layout()
      pace()
    }
    expiry = work
    DispatchQueue.main.asyncAfter(deadline: .now() + (seconds ?? wait), execute: work)
  }

  /// Something is open, so news waits until it has closed.
  private func cover(_ open: Bool) {
    openLevel = nil
    card = nil
    stack.kept = nil
    holding = false
    if open {
      expiry?.cancel()
      stack.cover()
    } else {
      stack.blocked = false
      stack.advance(now: .now)
      pace()
    }
  }

  /// Opens the activity on the island on one side of the camera, or closes it.
  func setCard(_ new: IslandHover.Side?) {
    guard new != card, !expanded else { return }
    let shown = stack.shown
    if new != nil && shownItem == nil { return }
    cover(new != nil)
    pointing.set(new.map { .card($0) })
    if let new {
      stack.kept = shown
      side = new
    }
    card = new
    layout()
  }

  /// The whole notch, on the page about what the island is showing.
  func openPage() {
    if case .batteryNotice = flash {
      dismissBatteryNotice()
      NotificationCenter.default.post(name: .openPage, object: SuitePage.battery)
      return
    }
    var kind = stack.shown
    switch flash {
    case .agent(let session), .asks(let session):
      kind = .agent(session.kind)
      agentPicked = session.id
    case .joined(let new): kind = new
    case .power, .batteryNotice, .device: kind = nil
    case .level, nil:
      if case .agent(_, let sessions)? = shownItem { agentPicked = sessions.first?.id }
    }
    // Clicking a notice has already shown its destination.
    if let flash { stack.withdraw(source: flash.source, now: .now) }
    visiting =
      switch kind {
      case .agent: .agents
      case .music: .music
      case .focus, .reminder, .awake: .nook
      case nil: nil
      }
    setExpanded(true)
  }

  func perform(_ action: LiveAction) {
    let video = if case .music(let track)? = shownItem { track.source != nil } else { false }
    switch action {
    case .previous: if video { DockMedia.shared.skip(.previous) } else { media.previous() }
    case .playPause: if video { DockMedia.shared.toggle() } else { media.playPause() }
    case .next: if video { DockMedia.shared.skip(.next) } else { media.next() }
    case .focusToggle: FocusController.shared.toggle()
    case .focusSkip: FocusController.shared.skip()
    case .focusStop: FocusController.shared.reset()
    case .awakeStop: KeepAwake.shared.stop()
    case .reminderCancel:
      if let next = RemindersController.shared.store.active.first { RemindersController.shared.delete(next.id) }
    }
    scheduleLayout()
  }

  /// Two fingers or a wheel over the closed island turn to the next thing in the stack.
  private func turn(_ event: NSEvent) {
    guard event.momentumPhase.isEmpty, flash == nil else { return }
    if event.phase == .began {
      swipe = 0
      swiped = false
    }
    let delta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
    if event.hasPreciseScrollingDeltas {
      swipe += delta
      guard !swiped, abs(swipe) > 24 else { return }
      swiped = true
    } else {
      swipe = delta
    }
    guard swipe != 0, stack.step(swipe < 0 ? 1 : -1) else { return }
    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    layout()
  }

  // MARK: Window

  /// The black shape.
  var size: CGSize {
    if expanded {
      var body = page == .nook ? arrangement.nookSize : page.body
      if page == .nook { body.height = nookExpanded ? 306 : 146 }
      if page == .music { body.height += musicRoom }
      let scale = arrangement.scale
      let room = (screen?.frame.width ?? 1440) - 24 - sides
      return CGSize(width: min((body.width + 72) * scale, room), height: metrics.height + (body.height + 18) * scale)
    }
    return island.body
  }

  /// Room for the side buttons, the same on both so the notch stays centred.
  var sides: CGFloat { actions(left: true).isEmpty && actions(left: false).isEmpty ? 0 : 104 }

  private var frameSize: CGSize { island.window }

  /// Room for the largest page with its bar of pages.
  static let canvas: CGSize = {
    let bodies = NotchTab.allCases.map(\.body)
    let most = NotchScale.spacious.factor
    return CGSize(
      width: (max(bodies.map(\.width).max()!, NotchLayout.widest) + 72) * most + 160, height: bodies.map(\.height).max()! * most + 180)
  }()

  /// Nothing to show and no notch to sit behind.
  private var hidden: Bool {
    let layout = island
    return !metrics.physical && !(followsDisplays && activeDisplay != nil) && layout.face == .bare && layout.bead == nil && layout.pendant == nil
  }

  private var screen: NSScreen? {
    NSScreen.screens.first { $0.displayID == activeDisplay }
      ?? NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
  }

  private func observeDisplayPointer() {
    guard NSScreen.screens.count > 1 else {
      if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
      if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
      pointerMonitor = nil
      localPointerMonitor = nil
      activeDisplay = nil
      return
    }
    guard pointerMonitor == nil, localPointerMonitor == nil else { return }
    pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
      MainActor.assumeIsolated { self?.followDisplayPointer() }
    }
    localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
      MainActor.assumeIsolated { self?.followDisplayPointer() }
      return event
    }
  }

  private func followDisplayPointer() {
    guard followsDisplays, !expanded, card == nil, !dropping, let next = NSScreen.underPointer,
      next.displayID != screen?.displayID else { return }
    let mouse = NSEvent.mouseLocation
    let metrics = NotchMetrics.of(next)
    let trigger = CGRect(x: next.frame.midX - metrics.width / 2, y: next.frame.maxY - metrics.height,
      width: metrics.width, height: metrics.height)
    guard trigger.insetBy(dx: 0, dy: -2).contains(mouse) else { return }
    activeDisplay = next.displayID
    layout()
    hovering(true)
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
    let holder = IslandTracker(frame: host.frame)
    holder.moved = { [weak self] in self?.pointer(at: $0) }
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
    refreshItems()
    updateStats()
    guard !highlightPresented, let panel, let screen else { return }
    let metrics = NotchMetrics.of(screen)
    if metrics != self.metrics { self.metrics = metrics }
    shrink?.cancel()
    // Even sizes, so the view stays centred to the point as the window changes.
    let even = { (value: CGFloat) in (value / 2).rounded(.up) * 2 }
    let target = CGSize(width: even(frameSize.width), height: even(frameSize.height))
    let current = panel.frame.size
    let roomy = CGSize(width: max(target.width, current.width), height: max(target.height, current.height))
    let place = { [weak panel] (size: CGSize) in
      let frame = NSRect(
          x: (screen.frame.midX - size.width / 2).rounded(), y: screen.frame.maxY - size.height,
          width: size.width, height: size.height)
      guard let panel, panel.frame != frame else { return }
      panel.setFrame(frame, display: true)
      // The view stays put at the top centre while the window changes around it.
      let canvas = Self.canvas
      panel.contentView?.subviews.first?.setFrameOrigin(
        CGPoint(x: (size.width - canvas.width) / 2, y: size.height - canvas.height))
    }
    if hidden {
      let work = DispatchWorkItem { [weak panel] in panel?.orderOut(nil) }
      shrink = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
      return
    }
    place(roomy)
    if !panel.isVisible { panel.orderFrontRegardless() }
    if roomy != target {
      let work = DispatchWorkItem { place(target) }
      shrink = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }
  }
}

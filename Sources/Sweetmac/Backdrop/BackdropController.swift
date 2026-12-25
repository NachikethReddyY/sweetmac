import ApplicationServices
import Carbon.HIToolbox
import Combine
import SwiftUI

/// Softens everything except the window in use. One see-through panel per screen lies directly
/// behind that window and moves when another one takes over. Nothing on screen is captured.
@MainActor final class BackdropController: ObservableObject {
  static let shared = BackdropController()
  static let ids: ClosedRange<UInt32> = 70...73

  let store: BackdropStore
  /// ⌃⌥⌘ is free: Sweetmac's other shortcuts use ⌃⌥, ⌃⌥⇧ or ⇧⌘.
  let shortcuts: [(title: String, keys: GlobalShortcut)]

  @Published private(set) var on = false
  /// The app in use before Sweetmac, for "Ignore this app".
  @Published private(set) var recent: (id: String, name: String)?
  @Published private(set) var trusted = AXIsProcessTrusted()

  private var enabled = false
  private var peek: Timer?
  private var held = false
  private let shake = ShakeWatcher()
  private var covers: [CGDirectDisplayID: BackdropCover] = [:]
  private var patches: [Int: BackdropPanel] = [:]
  private var apps: [pid_t: String] = [:]
  private var installation: AnyCancellable?
  private var settings: AnyCancellable?
  private var front: NSObjectProtocol?
  private var watching: [(NotificationCenter, NSObjectProtocol)] = []
  private var monitors: [Any] = []
  private var follower: BackdropFollower?
  private var check: Timer?
  private var settling: Task<Void, Never>?

  init(store: BackdropStore? = nil, defaults: UserDefaults = .standard) {
    self.store = store ?? BackdropStore(defaults: defaults)
    func keys(_ id: UInt32, _ name: String, _ key: Int, _ letter: String) -> GlobalShortcut {
      GlobalShortcut(
        id: id, name: name,
        standard: NoteShortcut(key: UInt32(key), flags: UInt32(controlKey | optionKey | cmdKey), label: "⌃⌥⌘\(letter)"),
        defaults: defaults)
    }
    shortcuts = [
      ("Turn on or off", keys(70, "backdropToggleShortcut", kVK_ANSI_F, "F")),
      ("Next mode", keys(71, "backdropModeShortcut", kVK_ANSI_M, "M")),
      ("Ignore the app in front", keys(72, "backdropIgnoreShortcut", kVK_ANSI_E, "E")),
      ("Open these settings", keys(73, "backdropControlsShortcut", kVK_ANSI_C, "C")),
    ]
  }

  // MARK: Lifecycle

  func observe() {
    installation = UtilityStore.shared.$installations
      .map { $0["backdrop"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] on in self?.setEnabled(on) }
  }

  private func setEnabled(_ value: Bool) {
    guard value != enabled else { return }
    enabled = value
    for shortcut in shortcuts { shortcut.keys.setEnabled(value) }
    guard value else {
      set(false, at: 0)
      shake.stop()
      if let front { NSWorkspace.shared.notificationCenter.removeObserver(front) }
      front = nil
      return settings = nil
    }
    shake.shaken = { [weak self] in self?.shaken() }
    front = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] note in
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      MainActor.assumeIsolated { self?.activated(app) }
    }
    remember(NSWorkspace.shared.frontmostApplication)
    // Published values arrive before they are stored, so look on the next turn.
    settings = store.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in
      MainActor.assumeIsolated { self?.changed() }
    }
    changed()
  }

  /// A setting changed.
  private func changed() {
    if store.shakes { shake.start(sensitivity: store.sensitivity) } else { shake.stop() }
    guard on else { return }
    watchEscape()
    refresh()
    let paint = paint
    covers.values.forEach { $0.repaint(paint) }
    patches.values.forEach { $0.apply(paint, corner: Self.corner) }
  }

  func suspendShortcuts() { shortcuts.forEach { $0.keys.suspend() } }
  func resumeShortcuts() { shortcuts.forEach { $0.keys.resume() } }

  func handle(_ id: UInt32) {
    switch id {
    case 70: toggle()
    case 71:
      store.mode = store.mode.next
      ScreenshotController.shared.notify("Backdrop: \(store.mode.rawValue)")
    case 72: ignoreFront()
    default: NotificationCenter.default.post(name: .openPage, object: SuitePage.backdrop)
    }
  }

  // MARK: Turning on and off

  func toggle() {
    endPeek()
    set(!on)
  }

  /// A focus session turns this on, and off again if it was the one that did.
  func hold(_ value: Bool) {
    if value, enabled, !on {
      held = true
      set(true)
    } else if !value, held {
      set(false)
    }
  }

  private func set(_ value: Bool, at fade: TimeInterval? = nil) {
    if !value {
      held = false
      endPeek()
    }
    guard value != on, enabled || !value, !(value && ScreenLock.shared.locked) else { return }
    on = value
    if value {
      watch()
      refresh()
    } else {
      unwatch()
      clear(fade: fade ?? self.fade)
    }
  }

  private var fade: TimeInterval {
    store.reveal == .none || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : store.duration
  }

  private var paint: BackdropPaint {
    let paint = BackdropPaint(look: store.look, tint: store.tint, blur: store.blur, muted: store.muted)
    return NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? paint.reduced() : paint
  }

  // MARK: Shaking

  /// Orbit can answer every plain shake. It asks here first, so one shake never does two things.
  var takesShake: Bool { enabled && store.shakes && meaning != nil }

  /// A plain shake is Orbit's while it is set to answer every one.
  var orbitTakesPlain: Bool { UtilityStore.shared.isEnabled(.orbit) && OrbitController.shared.shake == .always }

  private var meaning: ShakeMeaning? {
    ShakeDetector.meaning(
      held: NSEvent.modifierFlags, toggle: store.toggleKey, peek: store.peekKey, orbitTakesPlain: orbitTakesPlain)
  }

  private func shaken() {
    switch meaning {
    case .toggle: toggle()
    case .peek: startPeek()
    case nil: break
    }
  }

  /// The other state for as long as the key is down. Reading the key needs no permission, and this
  /// only runs while it is held.
  private func startPeek() {
    guard peek == nil else { return }
    let before = on, key = store.peekKey.flag
    set(!before)
    guard on != before else { return }
    let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, !NSEvent.modifierFlags.contains(key) else { return }
        self.endPeek()
        self.set(before)
      }
    }
    timer.tolerance = 0.03
    RunLoop.main.add(timer, forMode: .common)
    peek = timer
  }

  private func endPeek() {
    peek?.invalidate()
    peek = nil
  }

  // MARK: Ignoring

  func ignoreFront() {
    guard let recent else { return NSSound.beep() }
    let ignored = store.toggleIgnored(recent.id)
    ScreenshotController.shared.notify(ignored ? "Ignoring \(recent.name)" : "No longer ignoring \(recent.name)")
  }

  private func remember(_ app: NSRunningApplication?) {
    guard let app, app.processIdentifier != getpid(), app.activationPolicy == .regular, let id = app.bundleIdentifier
    else { return }
    recent = (id, app.localizedName ?? id)
  }

  private func activated(_ app: NSRunningApplication?) {
    remember(app)
    if on { changedWindow(app) }
  }

  // MARK: Following windows, only while on

  private func watch() {
    trusted = AXIsProcessTrusted()
    let space = NSWorkspace.shared.notificationCenter
    func on(_ center: NotificationCenter, _ names: [Notification.Name], _ work: @escaping @MainActor (BackdropController) -> Void) {
      for name in names {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { if let self { work(self) } }
        }
        watching.append((center, token))
      }
    }
    on(space, [
      NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification,
    ]) { $0.set(false, at: 0) }
    on(DistributedNotificationCenter.default(), [Notification.Name("com.apple.screenIsLocked")]) { $0.set(false, at: 0) }
    on(space, [
      NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
      NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
    ]) { $0.refreshSoon() }
    on(space, [NSWorkspace.didTerminateApplicationNotification]) {
      $0.apps = [:]
      $0.refreshSoon()
    }
    // The covers belong to the old Space or the old screens, so they start over.
    on(space, [NSWorkspace.activeSpaceDidChangeNotification]) {
      $0.clear(fade: 0)
      $0.refreshSoon()
    }
    on(.default, [NSApplication.didChangeScreenParametersNotification]) {
      $0.clear(fade: 0)
      $0.covers = [:]
      $0.refreshSoon()
    }
    let press = NSEvent.EventTypeMask.leftMouseDown
    let elsewhere = NSEvent.addGlobalMonitorForEvents(matching: press) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshSoon() }
    }
    let here = NSEvent.addLocalMonitorForEvents(matching: press) { [weak self] event in
      MainActor.assumeIsolated { self?.refreshSoon() }
      return event
    }
    monitors = [elsewhere, here].compactMap { $0 }
    watchEscape()
    follow(NSWorkspace.shared.frontmostApplication)
  }

  private var escapeMonitors: [Any] = []

  /// Esc is only noticed, never taken, so the app in front gets it too. macOS tells other apps'
  /// key presses only to apps allowed under Accessibility.
  private func watchEscape() {
    guard store.escape, on else {
      escapeMonitors.forEach { NSEvent.removeMonitor($0) }
      return escapeMonitors = []
    }
    guard escapeMonitors.isEmpty else { return }
    let elsewhere = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard event.keyCode == UInt16(kVK_Escape) else { return }
      MainActor.assumeIsolated { self?.set(false) }
    }
    let here = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      if event.keyCode == UInt16(kVK_Escape) { MainActor.assumeIsolated { self?.set(false) } }
      return event
    }
    escapeMonitors = [elsewhere, here].compactMap { $0 }
  }

  private func unwatch() {
    for (center, token) in watching { center.removeObserver(token) }
    watching = []
    (monitors + escapeMonitors).forEach { NSEvent.removeMonitor($0) }
    monitors = []
    escapeMonitors = []
    follower = nil
    check?.invalidate()
    check = nil
    settling?.cancel()
    settling = nil
    apps = [:]
  }

  private func changedWindow(_ app: NSRunningApplication?) {
    follow(app)
    refreshSoon()
  }

  private func follow(_ app: NSRunningApplication?) {
    trusted = AXIsProcessTrusted()
    follower = nil
    guard trusted, let app, app.processIdentifier != getpid() else { return }
    follower = BackdropFollower(pid: app.processIdentifier) { [weak self] in self?.refreshSoon() }
  }

  /// Now, and again once the window server has caught up with the app.
  private func refreshSoon() {
    settling?.cancel()
    refresh()
    settling = Task { [weak self] in
      for wait in [0.08, 0.3] {
        do { try await Task.sleep(for: .seconds(wait)) } catch { return }
        self?.refresh()
      }
    }
  }

  // MARK: Covering

  private static let corner: CGFloat = 16

  /// Window numbers, owners and frames only. This needs no permission.
  private func look() -> (windows: [BackdropRules.Seen], order: [Int], covers: Set<Int>) {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let own = Set(covers.values.flatMap(\.numbers) + patches.values.map(\.windowNumber))
    var windows: [BackdropRules.Seen] = [], order: [Int] = []
    for info in list {
      guard let id = info[kCGWindowNumber as String] as? Int, let layer = info[kCGWindowLayer as String] as? Int,
        let pid = info[kCGWindowOwnerPID as String] as? pid_t
      else { continue }
      if own.contains(id) {
        order.append(id)
        continue
      }
      let strip = info[kCGWindowOwnerName as String] as? String == "WindowManager"
      guard layer == 0 || (strip && layer > 0), info[kCGWindowAlpha as String] as? Double ?? 1 > 0.01,
        let bounds = info[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
        frame.width > 40, frame.height > 40
      else { continue }
      let app = apps[pid] ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
      apps[pid] = app
      windows.append(.init(id: id, pid: pid, app: app.isEmpty ? nil : app, frame: frame, layer: layer, strip: strip))
      order.append(id)
    }
    return (windows, order, own)
  }

  private func refresh() {
    guard on else { return }
    let screens = NSScreen.screens
    guard let main = screens.first, let app = NSWorkspace.shared.frontmostApplication else { return clear(fade: 0) }
    let height = main.frame.height
    let (windows, order, own) = look()
    let decision = BackdropRules.decide(
      windows, pid: app.processIdentifier,
      screens: screens.map {
        .init(
          frame: WindowController.flipped($0.frame, mainHeight: height),
          top: max($0.safeAreaInsets.top, $0.frame.maxY - $0.visibleFrame.maxY))
      }, each: store.screens == .each, options: store.options)
    let paint = paint, fade = fade
    for (index, screen) in screens.enumerated() {
      guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
      guard let cover = decision.covers[index] else {
        covers[id]?.hide(fade: fade)
        continue
      }
      let panel = covers[id] ?? BackdropCover()
      covers[id] = panel
      panel.place(
        WindowController.flipped(cover.frame, mainHeight: height), below: cover.below, paint: paint, order: order, covers: own,
        fade: fade)
    }
    patch(decision.patches, windows, height: height, paint: paint, fade: fade)
    // Without Accessibility, a window opened from the keyboard goes unannounced, and so does one
    // that moves under its patch or on another screen.
    keepChecking(!trusted || !decision.patches.isEmpty || (store.screens == .each && screens.count > 1))
  }

  private func patch(_ ids: [Int], _ windows: [BackdropRules.Seen], height: CGFloat, paint: BackdropPaint, fade: TimeInterval) {
    for (id, panel) in patches where !ids.contains(id) {
      panel.orderOut(nil)
      patches[id] = nil
    }
    for id in ids {
      guard let window = windows.first(where: { $0.id == id }) else { continue }
      let new = patches[id] == nil
      let panel = patches[id] ?? BackdropPanel()
      patches[id] = panel
      let frame = WindowController.flipped(window.frame, mainHeight: height)
      if panel.frame != frame { panel.setFrame(frame, display: false) }
      panel.level = NSWindow.Level(rawValue: window.layer)
      if new { panel.alphaValue = 0 }
      panel.order(.above, relativeTo: id)
      guard new else { continue }
      panel.apply(paint, corner: Self.corner)
      BackdropCover.fade(panel, to: 1, over: fade)
    }
  }

  private func keepChecking(_ value: Bool) {
    guard value else {
      check?.invalidate()
      return check = nil
    }
    guard check == nil else { return }
    let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
    timer.tolerance = 0.4
    RunLoop.main.add(timer, forMode: .common)
    check = timer
  }

  private func clear(fade: TimeInterval) {
    covers.values.forEach { $0.hide(fade: fade) }
    patches.values.forEach { $0.orderOut(nil) }
    patches = [:]
  }
}

/// Hears from the app in front when another of its windows takes over.
@MainActor private final class BackdropFollower {
  private var observer: AXObserver?
  private let changed: () -> Void

  init(pid: pid_t, changed: @escaping () -> Void) {
    self.changed = changed
    let callback: AXObserverCallback = { _, _, _, context in
      guard let context else { return }
      let follower = Unmanaged<BackdropFollower>.fromOpaque(context).takeUnretainedValue()
      MainActor.assumeIsolated { follower.changed() }
    }
    guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return }
    let app = AXUIElementCreateApplication(pid)
    // An app that has stopped responding must not hold this one up.
    AXUIElementSetMessagingTimeout(app, 0.2)
    let own = Unmanaged.passUnretained(self).toOpaque()
    for name in [
      kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowCreatedNotification,
      kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ] {
      if AXObserverAddNotification(observer, app, name as CFString, own) == .cannotComplete { break }
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
  }

  deinit {
    if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
  }
}

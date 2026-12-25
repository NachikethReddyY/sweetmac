import UniformTypeIdentifiers
import SwiftUI
import AppKit
import Combine

/// Switches desktops by hiding the apps that have nothing on the one you go to, and showing the
/// rest. An app with windows on several stays, with those that belong elsewhere tucked past the edge
/// of the screen. Moving single windows needs Accessibility; without it whole apps go together.
@MainActor final class DesktopController: ObservableObject {
  static let shared = DesktopController()

  let store: DesktopStore
  private let own = OwnWindows()
  private var changes: AnyCancellable?
  /// Hidden here, so that nothing is stranded when desktops are turned off.
  private var hidden: Set<pid_t> = []
  private var last: UUID?
  private var label: Panel?
  private var watchers: [NSObjectProtocol] = []

  /// Accessibility's side of each window, to move it without asking its app again.
  private var elements: [CGWindowID: AXUIElement] = [:]
  /// Windows on their way back, with the order that sent them. They count as tucked until they arrive.
  private var returning: [CGWindowID: Int] = [:]
  private var orders = 0
  /// Orders still being carried out, and apps being shown by them.
  private var pending = 0
  private var appearing: Set<pid_t> = []
  /// Hiding apps makes macOS bring others forward for a moment, which is nobody choosing them.
  private var quiet = Date.distantPast
  private var before: [DesktopRules.Seen]?
  private var spaceChanged = false
  /// Nil until every window has been looked at once.
  private var scanned: Date?
  private var knownApps: Set<pid_t> = []
  /// How often Accessibility had nothing to say about a window. After a few it is left alone.
  private var unread: [CGWindowID: Int] = [:]
  /// How often a tucked window came back by itself. After a few it is left where it is.
  private var loose: [CGWindowID: Int] = [:]

  init(store: DesktopStore? = nil) {
    let store = store ?? DesktopStore()
    self.store = store
    changes = store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
  }

  /// Whether each window can have its own desktop, rather than each app.
  var movesWindows: Bool { WindowMover.works }

  func requestAccess() {
    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
  }

  // MARK: What is there

  private static func regular() -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter {
      $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier
        && $0.processIdentifier != getpid()
    }
  }

  /// The windows on screen, frontmost first. This needs no permission and asks no app anything.
  private static func seen(_ apps: [NSRunningApplication]) -> [DesktopRules.Seen] {
    let windows =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
      ?? []
    let ids = Dictionary(
      apps.filter { !$0.isHidden }.map { ($0.processIdentifier, $0.bundleIdentifier) }, uniquingKeysWith: { first, _ in first })
    return windows.compactMap { window in
      guard window[kCGWindowLayer as String] as? Int == 0, window[kCGWindowAlpha as String] as? Double != 0,
        let pid = window[kCGWindowOwnerPID as String] as? pid_t, let app = ids[pid] ?? nil,
        let id = window[kCGWindowNumber as String] as? CGWindowID, let bounds = window[kCGWindowBounds as String],
        let frame = CGRect(dictionaryRepresentation: bounds as! CFDictionary)
      else { return nil }
      return DesktopRules.Seen(id: id, pid: pid, app: app, frame: frame, title: window[kCGWindowName as String] as? String)
    }
  }

  /// Screens and the parts of them windows go in, counted down from the top of the main one.
  private static func screens() -> (whole: [CGRect], areas: [CGRect]) {
    let height = NSScreen.screens.first?.frame.height ?? 0
    return (
      NSScreen.screens.map { WindowController.flipped($0.frame, mainHeight: height) },
      NSScreen.screens.map { WindowController.flipped($0.visibleFrame, mainHeight: height) }
    )
  }

  private static func order<T: Hashable>(_ all: [T]) -> [T] {
    var found: Set<T> = []
    return all.filter { found.insert($0).inserted }
  }

  // MARK: Choosing

  /// Choosing an app that lives on another desktop, with ⌘Tab or the Dock, takes you to it
  /// instead of bringing it here. One that has a window here stays.
  private func follow(_ app: NSRunningApplication) {
    let pid = app.processIdentifier
    guard pending == 0, Date() >= quiet else {
      // Perhaps chosen just after a switch. If it still has the keyboard once things settle, it was.
      let wait = max(0.1, quiet.timeIntervalSinceNow + 0.05)
      DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
        guard let self, !self.watchers.isEmpty, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
          pid == getpid() || !app.isHidden
        else { return }
        self.follow(app)
      }
      return
    }
    if pid == getpid() {
      if let home = own.elsewhere { go(to: home) }
      return
    }
    guard let id = app.bundleIdentifier else { return }
    let mine = scanned == nil ? [] : store.windows.filter { $0.pid == pid }
    if mine.isEmpty {
      guard hidden.contains(pid), store.active?.apps.contains(id) != true, !store.everywhere.contains(id),
        let home = store.desktops.first(where: { $0.id != store.current && $0.apps.contains(id) })
      else { return }
      go(to: home.id, bringing: id)
    } else if let home = DesktopRules.home(
      of: pid, app: id, windows: mine, current: store.current, last: last, everywhere: store.everywhere)
    {
      go(to: home, bringing: id)
    } else if mine.contains(where: { $0.tucked && $0.desktop != store.current }) {
      // Its tucked windows may have come back on screen as it did, or have the keyboard.
      let first = Self.seen([app]).first
      let away = first.map { first in mine.contains { $0.id == first.id && $0.desktop != store.current } } ?? true
      settle([app], leading: away ? mine.first { $0.desktop == store.current }.map { .window($0.id) } : nil, appeared: true)
    }
  }

  /// Goes to the desktop a window is on, if that is another one. For choosing one in a list.
  func choose(_ window: AXUIElement) {
    var pid: pid_t = 0
    guard AXUIElementGetPid(window, &pid) == .success, let id = WindowMover.id(of: window),
      let record = store.windows.first(where: { $0.id == id && $0.pid == pid }),
      record.desktop != store.current, !store.everywhere.contains(record.app)
    else { return }
    go(to: record.desktop, window: id)
  }

  /// The desktop a window is on, or its app if single windows aren't known.
  func home(of window: CGWindowID, app: NSRunningApplication) -> UUID {
    let id = app.bundleIdentifier ?? ""
    if store.everywhere.contains(id) { return store.current }
    if window != 0, let record = store.windows.first(where: { $0.id == window && $0.pid == app.processIdentifier }) {
      return record.desktop
    }
    return SwitcherRules.home(of: id, desktops: store.desktops, current: store.current, hidden: app.isHidden)
  }

  /// Whether a window is past the edge of the screen, where the tiler must leave it.
  func isTucked(_ window: CGWindowID) -> Bool { store.windows.contains { $0.id == window && $0.tucked } }

  /// Changes where a tucked window will be put back. False if it isn't tucked.
  func putBack(_ window: AXUIElement, to frame: CGRect) -> Bool {
    guard let id = WindowMover.id(of: window), let at = store.windows.firstIndex(where: { $0.id == id && $0.tucked }),
      let main = NSScreen.screens.first
    else { return false }
    store.windows[at].frame = WindowController.flipped(frame, mainHeight: main.frame.height)
    return true
  }

  // MARK: Switching

  private enum Lead {
    case window(CGWindowID), app(String)
  }

  func go(to id: UUID, bringing: String? = nil, window: CGWindowID? = nil) {
    guard id != store.current, store.desktops.contains(where: { $0.id == id }) else { return }
    let from = store.current
    let apps = Self.regular()
    own.look(on: from)
    let active = store.active
    if pending > 0 {
      // Still arriving here, so there is nothing new to remember.
      _ = store.go(to: id, showing: active?.apps ?? [], front: active?.front, window: active?.frontWindow)
    } else if scanned != nil, movesWindows {
      let now = Self.seen(apps)
      look(at: now)
      // Ones that opened since the last tick are asked about here, as they are about to be tucked.
      let new = unknown(in: now).filter { $0.app != bringing }
      let pids = Self.order(new.map(\.pid))
      if !pids.isEmpty {
        for (pid, found) in zip(pids, Switcher.find(in: pids)) {
          adopt(found, of: pid, only: Set(new.map(\.id)), on: from)
        }
      }
      remember(now, apps, bringing: bringing)
      let left = store.active
      _ = store.go(to: id, showing: left?.apps ?? [], front: left?.front, window: left?.frontWindow)
    } else {
      // What is being followed belongs where you are going, not where you are.
      let showing = Self.order(Self.seen(apps).map(\.app)).filter { $0 != bringing }
      let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
      _ = store.go(to: id, showing: showing, front: front)
    }
    last = from
    loose = [:]
    settle(leading: lead(bringing: bringing, window: window), switching: true)
  }

  func back() {
    if let last { go(to: last) }
  }

  /// What gets the keyboard on the desktop you are on now.
  private func lead(bringing: String? = nil, window: CGWindowID? = nil) -> Lead? {
    guard let target = store.active else { return nil }
    let here = scanned == nil ? [] : store.windows.filter { $0.pid != 0 && $0.desktop == target.id }
    if let window, here.contains(where: { $0.id == window }) { return .window(window) }
    if let bringing {
      let mine = here.filter { $0.app == bringing }
      return (mine.first { $0.id == target.frontWindow } ?? mine.first { $0.shown } ?? mine.first).map { .window($0.id) }
        ?? .app(bringing)
    }
    if let front = target.frontWindow, here.contains(where: { $0.id == front }) || own.window(Int(front)) != nil {
      return .window(front)
    }
    let app = target.front ?? target.apps.first { id in Self.regular().contains { $0.bundleIdentifier == id } }
    return (here.first { $0.app == app && $0.shown } ?? here.first { $0.shown }).map { .window($0.id) } ?? app.map { .app($0) }
  }

  /// Makes what shows match the desktop you are on. Everything is decided here, in one go, and then
  /// carried out off the main thread. `appeared` is for an app that was just shown by macOS.
  private func settle(
    _ only: [NSRunningApplication]? = nil, leading lead: Lead? = nil, switching: Bool = false, appeared: Bool = false
  ) {
    let apps = only ?? Self.regular()
    let (whole, areas) = Self.screens()
    let known = scanned != nil && movesWindows
    let plan = DesktopRules.plan(
      for: store.current, desktops: store.desktops, windows: known ? store.windows : [],
      apps: apps.compactMap { app in
        app.bundleIdentifier.map {
          .init(
            pid: app.processIdentifier, id: $0,
            hidden: appeared || app.isHidden || hidden.contains(app.processIdentifier))
        }
      }, everywhere: store.everywhere)
    if only == nil { own.show(only: store.current) }

    orders += 1
    let order = orders
    var jobs: [pid_t: WindowMover.Job] = [:]
    let byPID = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
    func change(_ pid: pid_t, _ edit: (inout WindowMover.Job) -> Void) {
      guard let app = byPID[pid] else { return }
      edit(&jobs[pid, default: .init(app: app)])
    }
    for pid in plan.hide {
      guard let app = byPID[pid] else { continue }
      // One you hid yourself stays that way when you come back.
      if app.isHidden, !hidden.contains(pid), !appearing.contains(pid) { continue }
      hidden.insert(pid)
      appearing.remove(pid)
      change(pid) { $0.hide = true }
    }
    for pid in plan.show where hidden.remove(pid) != nil || appeared {
      appearing.insert(pid)
      change(pid) { $0.show = true }
    }
    var changed = false
    let place = Dictionary(store.windows.indices.map { (store.windows[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
    for id in plan.tuck where loose[id, default: 0] <= 3 {
      guard let at = place[id] else { continue }
      let window = store.windows[at]
      if !window.tucked { store.windows[at].tucked = true }
      returning[id] = nil
      changed = true
      let corner = DesktopRules.corner(for: window.frame, screens: whole)
      change(window.pid) {
        $0.moves.append(
          .init(id: id, element: elements[id], to: CGRect(origin: corner, size: window.frame.size), away: true))
      }
    }
    for id in plan.restore {
      guard let at = place[id] else { continue }
      let window = store.windows[at]
      returning[id] = order
      let frame = DesktopRules.reachable(window.frame, screens: whole, areas: areas)
      change(window.pid) { $0.moves.append(.init(id: id, element: elements[id], to: frame, away: false)) }
    }
    switch lead {
    case .window(let id):
      if let window = own.window(Int(id)) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
      } else if let window = store.windows.first(where: { $0.id == id }) {
        give(window.pid, front: id)
      }
    case .app(let id):
      if let app = apps.first(where: { $0.bundleIdentifier == id }) { give(app.processIdentifier, front: nil) }
    case nil: break
    }
    func give(_ pid: pid_t, front: CGWindowID?) {
      guard movesWindows else {
        // After it has been shown.
        byPID[pid]?.unhide()
        byPID[pid]?.activate()
        return
      }
      change(pid) {
        $0.leads = true
        $0.front = front.map { ($0, elements[$0]) }
      }
    }
    guard !jobs.isEmpty else { return }
    // Written down before anything moves, so that a crash can't strand a window.
    if changed { store.saveWindows(now: true) }
    if switching { quiet = .distantFuture }
    pending += 1
    // What shows comes before what goes, so that the screen is never bare in between.
    let work = jobs.values.sorted { !$0.hide && $1.hide }
    WindowMover.queue.async { [weak self] in
      let outcomes = WindowMover.run(work, screens: whole)
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.finished(order, outcomes) }
      }
    }
  }

  private func finished(_ order: Int, _ outcomes: [CGWindowID: WindowMover.Outcome]) {
    pending -= 1
    arrived(order, outcomes)
    guard pending == 0 else { return }
    appearing = []
    before = nil
    if quiet == .distantFuture { quiet = Date().addingTimeInterval(0.4) }
    store.saveWindows()
    // Stopped, but an app was too busy to put its windows back. Nothing else would try again.
    if watchers.isEmpty, movesWindows, store.windows.contains(where: \.tucked) {
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
        if let self, self.watchers.isEmpty { self.stop() }
      }
    }
  }

  private func arrived(_ order: Int, _ outcomes: [CGWindowID: WindowMover.Outcome]) {
    for (id, outcome) in outcomes {
      if outcome == .gone {
        store.windows.removeAll { $0.id == id }
        elements[id] = nil
        returning[id] = nil
      } else if returning[id] == order {
        returning[id] = nil
        if outcome == .done, let at = store.windows.firstIndex(where: { $0.id == id }) { store.windows[at].tucked = false }
      }
    }
  }

  /// Names a desktop and its apps above the shelf while the pointer is on its icon, as the Dock
  /// names what you point at.
  func hover(_ desktop: Desktop?) {
    label?.orderOut(nil)
    label = nil
    guard let desktop else { return }
    let pointer = NSEvent.mouseLocation
    let number = store.desktops.firstIndex { $0.id == desktop.id }.map { $0 + 1 }
    let host = NSHostingView(
      rootView: DesktopLabel(name: desktop.name, apps: apps(of: desktop), keys: number.map { "⌃⌥\($0)" }))
    let size = host.fittingSize
    host.sizingOptions = []
    let top = DockShelfController.shared.top(at: pointer) ?? pointer.y + 30
    let screen = NSScreen.screens.first { $0.frame.contains(pointer) }?.visibleFrame ?? .zero
    let x = min(max(pointer.x - size.width / 2, screen.minX + 4), screen.maxX - size.width - 4)
    let panel = Panel(
      contentRect: CGRect(x: x, y: top + 6, width: size.width, height: size.height),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    // Under menus, so that it never covers the one a right-click opens.
    panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
    panel.ignoresMouseEvents = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.contentView = host
    panel.orderFrontRegardless()
    label = panel
  }

  func setAlerts(_ on: Bool, of id: UUID) {
    if on { requestAccess() }
    store.setAlerts(on, of: id)
    ShelfAlerts.shared.update(active: store.desktops.contains { $0.alerts == true })
    objectWillChange.send()
  }

  /// Puts an app on a desktop without it having to be open first.
  func addApp(to id: UUID) {
    let picker = NSOpenPanel()
    picker.directoryURL = URL(fileURLWithPath: "/Applications")
    picker.allowedContentTypes = [.applicationBundle]
    picker.allowsMultipleSelection = true
    picker.prompt = "Add"
    NSApp.activate(ignoringOtherApps: true)
    guard picker.runModal() == .OK else { return }
    for url in picker.urls {
      if let app = Bundle(url: url)?.bundleIdentifier { store.move(app, to: id) }
    }
    settle(switching: true)
    objectWillChange.send()
  }

  /// The app in front, which is the one a menu on the shelf would move.
  var frontApp: NSRunningApplication? {
    let front = NSWorkspace.shared.frontmostApplication
    return Self.regular().first { $0.processIdentifier == front?.processIdentifier }
  }

  private enum FrontWindow {
    case own(NSWindow), other(CGWindowID)
  }

  private var frontWindow: FrontWindow? {
    if let window = own.front { return .own(window) }
    guard movesWindows, scanned != nil, let app = frontApp, !store.everywhere.contains(app.bundleIdentifier ?? ""),
      let first = Self.seen([app]).first(where: { seen in store.windows.contains { $0.id == seen.id && !$0.tucked } })
    else { return nil }
    return .other(first.id)
  }

  var hasFrontWindow: Bool { frontWindow != nil }

  /// Puts just the window in front on a desktop.
  func moveWindow(to id: UUID) {
    guard id != store.current, store.desktops.contains(where: { $0.id == id }), let window = frontWindow else { return }
    var skip: CGWindowID = 0
    switch window {
    case .own(let window):
      own.look(on: store.current)
      own.move(window, to: id)
    case .other(let number):
      look(at: Self.seen(Self.regular()))
      store.move(window: number, to: id)
      skip = number
    }
    // The next window here gets the keyboard, not one of the same app that is out of sight.
    let next = Self.seen(Self.regular()).first { seen in
      seen.id != skip && store.windows.contains { $0.id == seen.id && $0.desktop == store.current }
    }
    settle(leading: next.map { .window($0.id) }, switching: true)
    objectWillChange.send()
  }

  /// Puts an app, with all its windows, on a desktop.
  func move(_ app: NSRunningApplication, to id: UUID) {
    guard let bundle = app.bundleIdentifier else { return }
    store.move(bundle, to: id)
    settle(leading: id == store.current ? .app(bundle) : nil, switching: true)
  }

  func setEverywhere(_ on: Bool, _ app: NSRunningApplication) {
    guard let bundle = app.bundleIdentifier else { return }
    store.setEverywhere(on, bundle)
    // All its windows are here now, so here is where they stay once it is turned off.
    if !on {
      for at in store.windows.indices where store.windows[at].app == bundle { store.windows[at].desktop = store.current }
    }
    settle()
  }

  func rename(_ desktop: Desktop) {
    let alert = NSAlert()
    alert.messageText = "Rename Desktop"
    alert.addButton(withTitle: "Rename")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
    field.stringValue = desktop.name
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    NSApp.activate(ignoringOtherApps: true)
    let name = alert.runModal() == .alertFirstButtonReturn ? field.stringValue.trimmingCharacters(in: .whitespaces) : ""
    if !name.isEmpty { store.rename(desktop.id, to: name) }
  }

  func remove(_ id: UUID) {
    // Its button goes, so the pointer never leaves it.
    hover(nil)
    if id == store.current { tick() }
    guard let target = store.remove(id) else { return }
    if last == id || last == target.id { last = nil }
    own.replace(id, with: target.id)
    settle(switching: true)
    objectWillChange.send()
  }

  /// A new desktop starts empty, so go to it.
  func add() {
    if let next = store.add() { go(to: next.id) }
  }

  /// The apps to picture on a desktop: what is on screen for the current one.
  func apps(of desktop: Desktop) -> [String] {
    desktop.apps.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
  }

  // MARK: Keeping up

  private func start() {
    guard watchers.isEmpty else { return }
    let center = NSWorkspace.shared.notificationCenter
    watchers = [
      center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        MainActor.assumeIsolated {
          if let app { self?.follow(app) }
        }
      },
      center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.spaceChanged = true }
      },
    ]
    // Those left hidden from last time count too.
    let elsewhere = Set(store.desktops.filter { $0.id != store.current }.flatMap(\.apps))
    for app in Self.regular() where app.isHidden && elsewhere.contains(app.bundleIdentifier ?? "") {
      hidden.insert(app.processIdentifier)
    }
    // Quitting showed everything, so what belongs elsewhere goes back there.
    if !movesWindows { settle(switching: true) }
  }

  /// Keeps the current desktop's record up to date. It looks at the window server's list, and asks
  /// an app only when it has a window not seen before.
  func tick() {
    start()
    guard pending == 0, Date() >= quiet else { return }
    own.look(on: store.current)
    let apps = Self.regular()
    guard movesWindows else {
      scanned = nil
      before = nil
      return remember(Self.seen(apps), apps)
    }
    guard let scanned else { return scan(apps) }
    let now = Self.seen(apps)
    // Mission Control and full screen leave nothing to see for a moment.
    guard !now.isEmpty else { return }
    let look = look(at: now)
    prune(now, apps)
    remember(now, apps)
    before = now
    spaceChanged = false

    for id in look.loose { loose[id, default: 0] += 1 }
    for id in look.loose where loose[id] == 4 {
      // It won't stay away, so let it be. Its app still hides along with it when nothing else is here.
      if let at = store.windows.firstIndex(where: { $0.id == id }) { store.windows[at].tucked = false }
    }
    switch look.step {
    case .go(let home, let window): return go(to: home, window: window)
    case .raise(let window): settle(leading: .window(window))
    case .settle: settle()
    case .hide(let pid):
      if let app = apps.first(where: { $0.processIdentifier == pid }) {
        hidden.insert(pid)
        app.hide()
      }
    case .stay:
      let pids = Set(now.filter { look.loose.contains($0.id) && loose[$0.id, default: 0] < 4 }.map(\.pid))
      if !pids.isEmpty { settle(apps.filter { pids.contains($0.processIdentifier) }, appeared: true) }
    }
    greet(unknown(in: now), scanned: scanned)
    if Int(Date().timeIntervalSince(scanned)) % 5 == 0 { store.saveWindows() }
  }

  @discardableResult private func look(at now: [DesktopRules.Seen]) -> DesktopRules.Look {
    let away = Self.regular().filter(\.isHidden).map(\.processIdentifier)
    let look = DesktopRules.look(
      at: now, before: before, windows: store.windows, current: store.current,
      front: NSWorkspace.shared.frontmostApplication?.processIdentifier, hidden: hidden.union(away), spaceChanged: spaceChanged,
      screens: Self.screens().whole, everywhere: store.everywhere)
    store.windows = look.windows
    return look
  }

  private func prune(_ now: [DesktopRules.Seen], _ apps: [NSRunningApplication]) {
    var open = Dictionary(now.map { ($0.id, $0.pid) }, uniquingKeysWith: { first, _ in first })
    let missing = store.windows.filter { $0.pid != 0 && open[$0.id] == nil }.map(\.id)
    for (id, window) in WindowMover.open(missing) { open[id] = window.pid }
    let running = Dictionary(apps.map { ($0.processIdentifier, $0.bundleIdentifier ?? "") }, uniquingKeysWith: { first, _ in first })
    store.windows = DesktopRules.prune(store.windows, open: open, running: running)
    elements = elements.filter { open[$0.key] != nil }
    unread = unread.filter { open[$0.key] != nil }
    knownApps.formIntersection(running.keys)
    hidden.formIntersection(running.keys)
  }

  private func unknown(in now: [DesktopRules.Seen]) -> [DesktopRules.Seen] {
    let known = Set(store.windows.map(\.id))
    return now.filter { !known.contains($0.id) && unread[$0.id, default: 0] < 3 }
  }

  /// Asks about windows that have just appeared, and gives each a desktop.
  private func greet(_ new: [DesktopRules.Seen], scanned: Date) {
    let pids = Self.order(new.map(\.pid)), ids = Set(new.map(\.id)), desktop = store.current
    guard !pids.isEmpty else { return }
    WindowMover.queue.async { [weak self] in
      let found = Switcher.find(in: pids)
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, self.scanned == scanned else { return }
          var fresh: [DesktopWindow] = []
          for (pid, found) in zip(pids, found) { fresh += self.adopt(found, of: pid, only: ids, on: desktop) }
          for id in ids where !self.store.windows.contains(where: { $0.id == id }) { self.unread[id, default: 0] += 1 }
          self.store.saveWindows()
          let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
          let chosen = fresh.first { $0.pid == front && $0.desktop != self.store.current && !self.store.everywhere.contains($0.app) }
          // Apps that open as you log in shouldn't drag you from desktop to desktop.
          if let chosen, desktop == self.store.current, Date().timeIntervalSince(scanned) > 30 {
            self.go(to: chosen.desktop, window: chosen.id)
          } else if fresh.contains(where: { $0.tucked == ($0.desktop == self.store.current) }) {
            self.settle(switching: true)
          }
        }
      }
    }
  }

  /// Records an app's windows, and returns the ones that are new.
  @discardableResult private func adopt(
    _ found: [Switcher.Found], of pid: pid_t, only: Set<CGWindowID>? = nil, on desktop: UUID
  ) -> [DesktopWindow] {
    guard let app = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return [] }
    let whole = Self.screens().whole
    // Being put on a desktop decides where an app opens, not where its later windows do.
    let pin = knownApps.insert(pid).inserted ? store.pins[app] : nil
    var fresh: [CGWindowID] = []
    for window in found where window.id != 0 {
      elements[window.id] = window.window
      guard only?.contains(window.id) != false, !store.windows.contains(where: { $0.id == window.id && $0.pid == pid })
      else { continue }
      DesktopRules.adopt(
        .init(
          id: window.id, pid: pid, app: app, title: window.title, frame: window.frame, desktop: desktop,
          shown: !window.minimized),
        into: &store.windows, current: desktop, desktops: store.desktops, pin: pin, screens: whole)
      fresh.append(window.id)
    }
    return store.windows.filter { fresh.contains($0.id) }
  }

  /// Looks at every window once, as desktops start. Those not known from last time go by the
  /// apps each desktop remembers.
  private func scan(_ apps: [NSRunningApplication]) {
    prune([], apps)
    let pids = apps.map(\.processIdentifier)
    let away = Dictionary(apps.map { ($0.processIdentifier, $0.isHidden) }, uniquingKeysWith: { first, _ in first })
    pending += 1
    WindowMover.queue.async { [weak self] in
      let found = Switcher.find(in: pids)
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self else { return }
          self.pending -= 1
          guard !self.watchers.isEmpty else { return }
          for (pid, found) in zip(pids, found) {
            let app = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            let lists = self.store.desktops.filter { $0.apps.contains(app) }.map(\.id)
            let here = lists.isEmpty || lists.contains(self.store.current)
            self.adopt(found, of: pid, on: here ? self.store.current : lists[0])
            if away[pid] == true, !here { self.hidden.insert(pid) }
          }
          self.scanned = Date()
          self.store.saveWindows()
          self.settle(switching: true)
        }
      }
    }
  }

  /// Notes the apps on the current desktop, and what is in front.
  private func remember(_ now: [DesktopRules.Seen], _ apps: [NSRunningApplication], bringing: String? = nil) {
    let current = store.active?.apps ?? []
    let records = Dictionary(store.windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    // One just unhidden from another desktop is not yet part of this one.
    let claimed = Set(apps.filter { hidden.contains($0.processIdentifier) }.compactMap(\.bundleIdentifier)).subtracting(current)
    let here = now.filter { seen in
      guard scanned != nil, let window = records[seen.id] else {
        return !claimed.contains(seen.app) && seen.app != bringing && (scanned == nil || unread[seen.id, default: 0] >= 3)
      }
      return window.desktop == store.current || store.everywhere.contains(seen.app)
    }
    // Mission Control and full screen leave nothing to see for a moment.
    guard !here.isEmpty || own.front != nil else { return }
    let belong = scanned == nil ? [] : store.windows.filter { $0.pid != 0 && $0.desktop == store.current }.map(\.app)
    let showing = Self.order(here.map(\.app) + belong)
    // Order follows the screen, which would reshuffle the icons at every click.
    let next = current.filter(showing.contains) + showing.filter { !current.contains($0) }
    let mine = own.front.map { CGWindowID($0.windowNumber) }
    store.remember(
      apps: next, front: mine == nil ? here.first?.app : nil, window: mine ?? (scanned == nil ? nil : here.first?.id))
  }

  // MARK: Stopping

  /// Puts every window back and shows every app, so nothing is left where you can't reach it. Which
  /// desktop each belongs to is kept. Quitting waits for it to be done.
  func stop(quitting: Bool = false) {
    hover(nil)
    watchers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    let ran = !watchers.isEmpty
    watchers = []
    scanned = nil
    before = nil
    knownApps = []
    unread = [:]
    loose = [:]
    if ran { own.stop() }
    // Some may be left from a crash, so this doesn't depend on having run.
    let waiting = !hidden.isEmpty || store.windows.contains(where: \.tucked)
    guard waiting, quitting || ran || pending == 0 else { return }
    let apps = Self.regular()
    prune([], apps)
    let (whole, areas) = Self.screens()
    orders += 1
    let order = orders
    var jobs: [WindowMover.Job] = []
    for app in apps {
      let pid = app.processIdentifier
      var job = WindowMover.Job(app: app)
      job.show = hidden.contains(pid)
      for window in store.windows where window.pid == pid && window.tucked {
        returning[window.id] = order
        let frame = DesktopRules.reachable(window.frame, screens: whole, areas: areas)
        job.moves.append(.init(id: window.id, element: elements[window.id], to: frame, away: false))
      }
      if job.show || !job.moves.isEmpty { jobs.append(job) }
    }
    hidden = []
    if quitting {
      arrived(order, WindowMover.queue.sync { WindowMover.run(jobs, screens: whole) })
      store.saveWindows(now: true)
      return
    }
    pending += 1
    WindowMover.queue.async { [weak self] in
      let outcomes = WindowMover.run(jobs, screens: whole)
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.finished(order, outcomes) }
      }
    }
  }
}

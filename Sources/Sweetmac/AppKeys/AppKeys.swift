import ApplicationServices
import Carbon.HIToolbox
import Combine
import Dictation
import Observation
import SwiftUI

/// Hold one key and press a letter to go to an app.
@MainActor final class AppKeys: ObservableObject {
  static let shared = AppKeys()

  struct Open: Identifiable, Equatable {
    let id: String
    let name: String
    let pid: pid_t
  }

  @Published var key: AppKey { didSet { defaults.set(key.rawValue, forKey: "appKeys.key"); check() } }
  @Published var again: AppAgain { didSet { defaults.set(again.rawValue, forKey: "appKeys.again") } }
  @Published var searches: Bool { didSet { defaults.set(searches, forKey: "appKeys.search") } }
  @Published var hints: Bool { didSet { defaults.set(hints, forKey: "appKeys.hints") } }
  /// Letters picked by hand, by app. Empty for none.
  @Published private(set) var chosen: [String: String]
  @Published private(set) var letters: [String: String] = [:]
  @Published private(set) var open: [Open] = []
  @Published private(set) var clash: AppKey.Clash?
  @Published private(set) var needsAccess = false
  @Published private(set) var hasLearned: Bool

  /// Set by the app, which owns Quick Find.
  var find: () -> Void = {}

  private let defaults: UserDefaults
  private var machine = AppKeysMachine()
  private var search: AppSearch
  private var before: [String: String]
  private var icons: [String: NSImage] = [:]
  private var front: String?
  private var enabled = false
  private var suspended = false
  private var observation: AnyCancellable?
  private var watchers: [NSObjectProtocol] = []
  private var retry: Timer?
  private var guardian: Timer?
  private var hint: Task<Void, Never>?
  private var repeating: Task<Void, Never>?
  private var looking: Task<Void, Never>?
  private var looked = Date.distantPast
  /// Modifier changes only. The other listens to letters, and only while the key is held.
  private var modifiers: Tap?
  private var keys: Tap?
  private var withheld: CGEvent?

  private struct Tap {
    let port: CFMachPort
    let source: CFRunLoopSource
  }

  /// Marks events sent from here, so they aren't handled twice.
  private static let stamp: Int64 = 0x5357_414B
  /// Asking other apps for their windows and raising them, one thing at a time.
  private static let queue = DispatchQueue(label: "Sweetmac.AppKeys", qos: .userInteractive)

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    key = defaults.string(forKey: "appKeys.key").flatMap(AppKey.init) ?? .rightOption
    again = defaults.string(forKey: "appKeys.again").flatMap(AppAgain.init) ?? .window
    searches = defaults.object(forKey: "appKeys.search") as? Bool ?? true
    hints = defaults.object(forKey: "appKeys.hints") as? Bool ?? true
    chosen = defaults.dictionary(forKey: "appKeys.chosen") as? [String: String] ?? [:]
    before = defaults.dictionary(forKey: "appKeys.letters") as? [String: String] ?? [:]
    search = AppSearch(learned: defaults.dictionary(forKey: "appKeys.learned") as? [String: String] ?? [:])
    hasLearned = !search.learned.isEmpty
  }

  func observe() {
    observation = UtilityStore.shared.$installations
      .combineLatest(WindowController.shared.$trigger, HyperController.shared.$trigger)
      // Delivered after the change, so everything asked about it has the new answer.
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
    followDictation()
  }

  private func followDictation() {
    withObservationTracking { _ = Dictation.shared.heldKeys } onChange: { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          self?.check()
          self?.followDictation()
        }
      }
    }
  }

  func suspend() {
    suspended = true
    check()
  }

  func resume() {
    suspended = false
    check()
  }

  func requestAccess() {
    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
  }

  // MARK: Sharing keys

  private var dictationKeys: [Int64] { UtilityStore.shared.isEnabled(.dictation) ? Dictation.shared.heldKeys.map(Int64.init) : [] }
  private var hyperKey: HyperTrigger? { UtilityStore.shared.isEnabled(.hyperkey) ? HyperController.shared.trigger : nil }

  /// Keys the dial can't have.
  private var taken: Set<Int64> { Set(key.codes + dictationKeys + (hyperKey.map { [$0.code] } ?? [])) }

  /// Where the dial could go instead.
  var freeDialKey: WindowTrigger? { .free(besides: taken) }

  func moveDial() {
    if let free = freeDialKey { WindowController.shared.trigger = free }
  }

  /// Works out whether the key can be used, and starts or stops to match.
  private func check() {
    // Only the shared one runs. Others are for drawing and tests.
    guard observation != nil else { return }
    let on = UtilityStore.shared.isEnabled(.appkeys)
    let windows = WindowController.shared
    windows.makeWay(for: on ? taken : [])
    let next = on
      ? key.clash(dial: UtilityStore.shared.isEnabled(.windows) ? windows.trigger.key : nil, dictation: dictationKeys, hyper: hyperKey) : nil
    if clash != next { clash = next }
    if on != enabled { setEnabled(on) }
    listen()
  }

  /// For drawing the page.
  func pretend(_ value: AppKey.Clash?) { clash = value }

  private func setEnabled(_ on: Bool) {
    enabled = on
    retry?.invalidate()
    retry = nil
    let center = NSWorkspace.shared.notificationCenter
    watchers.forEach(center.removeObserver)
    watchers = []
    guard on else {
      open = []
      icons = [:]
      search.apps = []
      looked = .distantPast
      return
    }
    front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    AppRing.shared.onChoose = { [weak self] in self?.chooseInRing($0.id) }
    func watch(_ name: Notification.Name, _ act: @escaping @MainActor (AppKeys, NSRunningApplication?) -> Void) {
      watchers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        MainActor.assumeIsolated { if let self { act(self, app) } }
      })
    }
    watch(NSWorkspace.didLaunchApplicationNotification) { keys, _ in keys.look() }
    watch(NSWorkspace.didTerminateApplicationNotification) { keys, app in keys.look(without: app?.processIdentifier) }
    watch(NSWorkspace.didActivateApplicationNotification) { keys, app in
      keys.front = app?.bundleIdentifier
      // Some apps only get a Dock icon a while after they open.
      if let app, app.activationPolicy == .regular, !keys.open.contains(where: { $0.pid == app.processIdentifier }) { keys.look() }
    }
    watch(NSWorkspace.didWakeNotification) { keys, _ in keys.reset() }
    look()
    index()
    // Permission can be given or taken away at any time.
    let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.listen() } }
    timer.tolerance = 1
    RunLoop.main.add(timer, forMode: .common)
    retry = timer
  }

  // MARK: Apps

  /// Reads which apps are open. Called when one opens or quits, never while a key waits.
  private func look(without gone: pid_t? = nil) {
    var seen: Set<String> = []
    let apps = NSWorkspace.shared.runningApplications.filter {
      $0.activationPolicy == .regular && $0.processIdentifier != getpid() && $0.processIdentifier != gone && !$0.isTerminated
    }.sorted { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }
    show(apps.compactMap { app in
      guard let id = app.bundleIdentifier, seen.insert(id).inserted else { return nil }
      return Open(id: id, name: app.localizedName ?? id, pid: app.processIdentifier)
    })
  }

  func show(_ apps: [Open]) {
    if apps != open { open = apps }
    search.running = Set(apps.map(\.id))
    arrange()
  }

  /// Hands out the letters again, which leaves those already given as they were.
  private func arrange() {
    let next = AppLetters.assign(open.map { ($0.id, $0.name) }, chosen: chosen, before: before)
    if next != letters { letters = next }
    let kept = before.merging(next) { _, new in new }
    if kept != before {
      before = kept
      defaults.set(before, forKey: "appKeys.letters")
    }
  }

  /// Nil puts it back to automatic, and empty means no letter.
  func choose(_ letter: String?, for id: String) {
    if let letter, !letter.isEmpty {
      for other in chosen.keys where chosen[other] == letter { chosen[other] = nil }
    }
    chosen[id] = letter
    if letter == nil { before[id] = nil }
    defaults.set(chosen, forKey: "appKeys.chosen")
    arrange()
  }

  /// Gives an app that may not be open its first free letter.
  func add(_ url: URL) {
    guard let id = Bundle(url: url)?.bundleIdentifier, chosen[id] == nil else { return }
    let used = Set(letters.values)
    let name = Self.name(of: url)
    choose(letters[id] ?? AppLetters.letters(name).first { !used.contains($0) } ?? "", for: id)
  }

  func forgetLearned() {
    search.forget()
    hasLearned = false
    defaults.removeObject(forKey: "appKeys.learned")
  }

  /// Open apps and those with a letter of their own, in the order of their letters.
  var items: [AppRing.Item] {
    let away = chosen.keys.filter { id in !open.contains { $0.id == id } }.compactMap { item($0) }
    return (open.compactMap { item($0.id) } + away).sorted {
      ($0.letter ?? "~", $0.name.lowercased()) < ($1.letter ?? "~", $1.name.lowercased())
    }
  }

  private func item(_ id: String) -> AppRing.Item? {
    let now = open.first { $0.id == id }
    let known = search.apps.first { $0.id == id }
    let url = known?.url ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    guard now != nil || url != nil else { return nil }
    let icon = icons[id] ?? url.map { NSWorkspace.shared.icon(forFile: $0.path) }
      ?? now.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.icon } ?? NSImage()
    icons[id] = icon
    return AppRing.Item(
      id: id, name: now?.name ?? known?.name ?? url.map(Self.name) ?? id, icon: icon, letter: letters[id], running: now != nil)
  }

  private nonisolated static func name(of url: URL) -> String {
    let name = FileManager.default.displayName(atPath: url.path)
    return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
  }

  /// Reads which apps are installed, off the main thread and at most every ten minutes.
  private func index() {
    guard looking == nil, Date().timeIntervalSince(looked) > 600 else { return }
    looking = Task {
      let found = await Task.detached(priority: .utility) {
        var seen: Set<String> = []
        return AppIndex.installed().compactMap { entry -> AppSearch.App? in
          guard let id = Bundle(url: entry.url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier, seen.insert(id).inserted
          else { return nil }
          return AppSearch.App(id: id, name: entry.name, url: entry.url)
        }
      }.value
      looking = nil
      guard enabled else { return }
      looked = Date()
      search.apps = found
    }
  }

  // MARK: Listening

  private func listen() {
    let trusted = AXIsProcessTrusted()
    if needsAccess != (enabled && !trusted) { needsAccess = enabled && !trusted }
    guard enabled, trusted, clash == nil, !suspended else { return stop() }
    if machine.key != key {
      reset()
      machine.key = key
    }
    if modifiers == nil { modifiers = tap([.flagsChanged]) }
    if keys == nil {
      keys = tap([.keyDown, .keyUp])
      // Off until the key is held, so ordinary typing never comes by here.
      if let keys { CGEvent.tapEnable(tap: keys.port, enable: machine.needsKeys) }
    }
    listenToKeys()
  }

  private func stop() {
    guard modifiers != nil || keys != nil else { return }
    reset()
    for tap in [modifiers, keys].compactMap({ $0 }) {
      CGEvent.tapEnable(tap: tap.port, enable: false)
      CFMachPortInvalidate(tap.port)
      CFRunLoopRemoveSource(CFRunLoopGetMain(), tap.source, .commonModes)
    }
    modifiers = nil
    keys = nil
  }

  private func tap(_ types: [CGEventType]) -> Tap? {
    // At the HID level, ahead of the shortcuts and the features that share these keys.
    guard
      let port = CGEvent.tapCreate(
        tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
        eventsOfInterest: types.reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue },
        callback: { proxy, type, event, context in
          let same = Unmanaged.passUnretained(event)
          guard let context else { return same }
          let keys = Unmanaged<AppKeys>.fromOpaque(context).takeUnretainedValue()
          return MainActor.assumeIsolated { keys.swallows(proxy, type, event) } ? nil : same
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
      let source = CFMachPortCreateRunLoopSource(nil, port, 0)
    else { return nil }
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    return Tap(port: port, source: source)
  }

  private func listenToKeys() {
    guard let keys, CGEvent.tapIsEnabled(tap: keys.port) != machine.needsKeys else { return }
    CGEvent.tapEnable(tap: keys.port, enable: machine.needsKeys)
  }

  private func swallows(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      // It also says so when it was turned off from here, which is no trouble.
      let lost = modifiers.map { !CGEvent.tapIsEnabled(tap: $0.port) } ?? false
      if let modifiers, lost { CGEvent.tapEnable(tap: modifiers.port, enable: true) }
      if lost || (machine.held && keys.map { !CGEvent.tapIsEnabled(tap: $0.port) } ?? false) { reset() }
      listenToKeys()
      return false
    }
    guard event.getIntegerValueField(.eventSourceUserData) != Self.stamp else { return false }
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    if !machine.held, key.codes.contains(code) { prepare() }
    let reply: AppKeysMachine.Reply
    switch type {
    case .flagsChanged: reply = machine.modifiers(code: code, flags: event.flags)
    case .keyUp: reply = machine.up(Int(code))
    case .keyDown:
      let press = AppKeysMachine.Press(
        code: Int(code), letter: machine.held ? Self.letter(event) : nil, flags: event.flags,
        repeats: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
        opensAppRing: machine.held && GlobalShortcut.appRing.claims(key: Int(code), flags: event.flags))
      reply = machine.down(press, at: ProcessInfo.processInfo.systemUptime)
    default: return false
    }
    if reply.effects.contains(.began), IsSecureEventInputEnabled() {
      // Letters typed into a password field never come by, so neither would the end of this.
      machine.forget()
      return false
    }
    if let both = reply.replay, let letter = withheld { replay(letter, up: both, proxy) }
    if reply.way == .swallow, type == .keyDown { withheld = event.copy() }
    if reply.way == .relay || reply.effects.contains(.letGo) { relay(event, over: reply.way == .pass) }
    if reply.way != .pass, key == .capsLock { HyperController.shared.markUsed() }
    listenToKeys()
    if !reply.effects.isEmpty {
      // The key is answered first and the work follows.
      DispatchQueue.main.async { MainActor.assumeIsolated { reply.effects.forEach(self.perform) } }
    }
    return reply.way != .pass
  }

  /// What can change between one press and the next.
  private func prepare() {
    machine.letters = Set(letters.values.compactMap(\.first))
    let store = UtilityStore.shared
    machine.desktops = store.isEnabled(.dockshelf) && DockShelfStore.shared.config.hasDesktops
      ? DesktopController.shared.store.desktops.count : 0
    machine.switcher = store.isEnabled(.windows) && Switcher.shared.on
    machine.searches = searches
    machine.matches = { [search] in search.matches($0, strict: $1) }
  }

  /// a to z for the key, as the keyboard has it. Keyboards for other scripts go by position.
  private static func letter(_ event: CGEvent) -> Character? {
    guard let text = NSEvent(cgEvent: event)?.charactersIgnoringModifiers?.lowercased(), let first = text.first, text.count == 1
    else { return nil }
    if first.isASCII { return first.isLetter ? first : nil }
    return first.isLetter ? positions[Int(event.getIntegerValueField(.keyboardEventKeycode))] : nil
  }

  private static let positions: [Int: Character] = [
    kVK_ANSI_A: "a", kVK_ANSI_B: "b", kVK_ANSI_C: "c", kVK_ANSI_D: "d", kVK_ANSI_E: "e", kVK_ANSI_F: "f",
    kVK_ANSI_G: "g", kVK_ANSI_H: "h", kVK_ANSI_I: "i", kVK_ANSI_J: "j", kVK_ANSI_K: "k", kVK_ANSI_L: "l",
    kVK_ANSI_M: "m", kVK_ANSI_N: "n", kVK_ANSI_O: "o", kVK_ANSI_P: "p", kVK_ANSI_Q: "q", kVK_ANSI_R: "r",
    kVK_ANSI_S: "s", kVK_ANSI_T: "t", kVK_ANSI_U: "u", kVK_ANSI_V: "v", kVK_ANSI_W: "w", kVK_ANSI_X: "x",
    kVK_ANSI_Y: "y", kVK_ANSI_Z: "z",
  ]

  /// Gives a letter that was held back to the app in front, ahead of what comes next.
  private func replay(_ event: CGEvent, up: Bool, _ proxy: CGEventTapProxy) {
    withheld = nil
    event.setIntegerValueField(.eventSourceUserData, value: Self.stamp)
    event.tapPostEvent(proxy)
    guard up, let release = event.copy() else { return }
    release.type = .keyUp
    release.tapPostEvent(proxy)
  }

  /// The switcher opens on ⌥Tab, so that is what it gets whichever key is held. Sent from the start,
  /// as its own listener may be ahead of this one.
  private func relay(_ event: CGEvent, over: Bool) {
    guard let copy = event.copy() else { return }
    copy.setIntegerValueField(.eventSourceUserData, value: Self.stamp)
    if !over { copy.flags = event.flags.intersection(.maskShift).union(.maskAlternate) }
    copy.post(tap: .cghidEventTap)
  }

  /// Lets go of everything, for when the key's release can't be counted on.
  private func reset() {
    machine.forget()
    withheld = nil
    repeating?.cancel()
    repeating = nil
    ended()
    listenToKeys()
  }

  /// A release goes missing when a password field takes the keyboard or the Mac is busy.
  private func watchOver() {
    guardian?.invalidate()
    let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let up = self.key != .capsLock && !self.machine.isSwitching
          && !CGEventSource.flagsState(.hidSystemState).contains(self.key.flags)
        if !self.machine.held || up || IsSecureEventInputEnabled() || !AXIsProcessTrusted() { self.reset() }
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    guardian = timer
  }

  // MARK: Doing it

  private func perform(_ effect: AppKeysMachine.Effect) {
    switch effect {
    case .began:
      guard machine.held else { return }
      watchOver()
      index()
      guard hints else { return }
      hint = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled, let self, self.machine.held, !self.machine.used else { return }
        self.machine.hinted = true
        AppRing.shared.show(self.items.filter { $0.letter != nil }, near: NSEvent.mouseLocation)
      }
    case .ended:
      // A letter still waiting to see if it was a word wasn't one.
      ended()
    case .jump(let letter): jump(letter)
    case .assign(let letter):
      guard let front, let app = open.first(where: { $0.id == front }) else { return NSSound.beep() }
      choose(letter, for: front)
      ScreenshotController.shared.notify("\(letter.uppercased()) now goes to \(app.name)")
    case .found(let ids, let pick):
      repeating?.cancel()
      repeating = nil
      if pick == 0 {
        hint?.cancel()
        AppRing.shared.hide()
        let found = ids.compactMap { item($0) }
        if !found.isEmpty { AppRing.shared.show(found, near: NSEvent.mouseLocation) }
      }
      if ids.indices.contains(pick) { AppRing.shared.highlight(ids[pick]) }
    case .open(let id, let query, let top):
      learn(id, query, top: top)
      focus(id)
    case .find:
      AppRing.shared.hide()
      find()
    case .desktop(let index), .take(let index):
      AppRing.shared.hide()
      let desktops = DesktopController.shared
      guard desktops.store.desktops.indices.contains(index) else { return }
      let id = desktops.store.desktops[index].id
      guard case .take = effect else { return desktops.go(to: id) }
      if desktops.hasFrontWindow { desktops.moveWindow(to: id) } else if let app = desktops.frontApp { desktops.move(app, to: id) }
    case .step(let by):
      AppRing.shared.hide()
      let desktops = DesktopController.shared, all = desktops.store.desktops
      guard let at = all.firstIndex(where: { $0.id == desktops.store.current }) else { return }
      desktops.go(to: all[(at + by + all.count) % all.count].id)
    case .letGo: break
    }
  }

  private func ended() {
    guardian?.invalidate()
    guardian = nil
    hint?.cancel()
    hint = nil
    AppRing.shared.hide()
    if repeating != nil { repeatLetter() }
  }

  private func learn(_ id: String, _ query: String, top: Bool) {
    let old = search.learned
    search.chose(id, for: query, top: top, at: ProcessInfo.processInfo.systemUptime)
    guard search.learned != old else { return }
    hasLearned = true
    defaults.set(search.learned, forKey: "appKeys.learned")
  }

  private func chooseInRing(_ id: String) {
    let query = machine.query
    if query.count > 1 { learn(id, query, top: search.matches(query).first == id) }
    machine.finish()
    AppRing.shared.hide()
    focus(id)
  }

  private var pressed = ""

  private func jump(_ letter: String) {
    if repeating != nil { repeatLetter() }
    guard let id = letters.first(where: { $0.value == letter })?.key else { return }
    pressed = letter
    let here = front == id || (again == .app && group.contains(front ?? ""))
    guard here else {
      AppRing.shared.highlight(id)
      return focus(id)
    }
    guard searches else { return repeatLetter() }
    // This may be the start of a word, and hiding an app on the way to another would be a nuisance.
    // Letting go does it at once.
    guard machine.held else { return repeatLetter() }
    repeating = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled else { return }
      self?.repeatLetter()
    }
  }

  private var group: [String] {
    AppLetters.group(pressed, open.map { ($0.id, $0.name) }, letters: letters, chosen: chosen)
  }

  /// The letter of the app already in front.
  private func repeatLetter() {
    repeating?.cancel()
    repeating = nil
    guard let front, let app = open.first(where: { $0.id == front }) else { return }
    let mode = again, group = group, letter = pressed
    switch mode.step(front: front, windows: 0, group: group) {
    case .app(let next):
      AppRing.shared.highlight(next)
      return focus(next)
    case .hide where mode == .hide: return hide(app)
    default: break
    }
    Task {
      let found = await Self.windows(of: app.pid)
      // A different app or shortcut can take over while Accessibility answers.
      guard enabled, !suspended, self.front == front, pressed == letter, again == mode,
        open.contains(where: { $0.pid == app.pid })
      else { return }
      // Those on other desktops wait past the edge of the screen.
      let here = found.filter { !$0.minimized && !DesktopController.shared.isTucked($0.id) }
      guard mode.step(front: front, windows: here.count, group: group) == .window, let next = here.last else { return hide(app) }
      // They come front to back, so raising the last goes through them all.
      Self.queue.async { WindowMover.raise(next.window, of: app.pid) }
    }
  }

  private func hide(_ app: Open) {
    NSRunningApplication(processIdentifier: app.pid)?.hide()
  }

  private struct Found: @unchecked Sendable { let list: [Switcher.Found] }

  private static func windows(of pid: pid_t) async -> [Switcher.Found] {
    await withCheckedContinuation { done in
      queue.async { done.resume(returning: Found(list: Switcher.find(pid))) }
    }.list
  }

  /// Brings an app forward, or opens it. One on another desktop takes you there, as from the Dock.
  private func focus(_ id: String) {
    guard let app = open.first(where: { $0.id == id }), let running = NSRunningApplication(processIdentifier: app.pid),
      !running.isTerminated
    else {
      let url = search.apps.first { $0.id == id }?.url ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
      guard let url else { return NSSound.beep() }
      return AppIndex.open(url)
    }
    // The news that it came forward takes a moment, and the next press shouldn't wait for it.
    front = id
    if running.isHidden { running.unhide() }
    let url = running.bundleURL
    Self.queue.async {
      WindowMover.raise(nil, of: app.pid)
      let windows = Switcher.find(app.pid)
      if windows.isEmpty {
        // Nothing to show, or it is on another space. Opening it again does what the Dock would.
        if let url { DispatchQueue.main.async { MainActor.assumeIsolated { AppIndex.open(url) } } }
      } else if windows.allSatisfy(\.minimized), let first = windows.first {
        AXUIElementSetAttributeValue(first.window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        WindowMover.raise(first.window, of: app.pid)
      }
    }
  }
}

import Carbon.HIToolbox
import Combine
import SwiftUI

enum FocusStyle {
  static let tint = Color(red: 0.86, green: 0.55, blue: 0.32)
}

/// While someone is focusing or recording the screen, the other utilities keep out of the way.
@MainActor enum QuietTime {
  static var now: Bool {
    ShotRecorder.shared.isActive || (FocusController.shared.quiet && FocusController.shared.focusing)
  }
}

@MainActor final class FocusController: ObservableObject {
  static let shared = FocusController()
  static let hotKeyID: UInt32 = 4
  static let standardShortcut = NoteShortcut(
    key: UInt32(kVK_ANSI_F), flags: UInt32(controlKey | optionKey), label: "⌃⌥F")

  let store: FocusStore
  private let defaults: UserDefaults
  private let site = FocusGuard()

  var plan: FocusPlan {
    get { store.plan }
    set {
      objectWillChange.send()
      store.plan = newValue
      defaults.set(try? JSONEncoder().encode(newValue), forKey: "focusPlan")
      refresh()
    }
  }
  @Published var autoBreak: Bool { didSet { defaults.set(autoBreak, forKey: "focusAutoBreak") } }
  @Published var autoFocus: Bool { didSet { defaults.set(autoFocus, forKey: "focusAutoFocus") } }
  @Published var fullScreen: Bool { didSet { defaults.set(fullScreen, forKey: "focusFullScreen") } }
  /// Empty means silent.
  @Published var sound: String { didSet { defaults.set(sound, forKey: "focusSound") } }
  @Published var guardOn: Bool {
    didSet {
      defaults.set(guardOn, forKey: "focusGuard")
      updateGuard()
    }
  }
  /// What the other utilities do during a focus session.
  @Published var keepAwake: Bool {
    didSet {
      defaults.set(keepAwake, forKey: "focusKeepAwake")
      updateCompanions()
    }
  }
  /// Softens everything behind the front window, when Backdrop is on.
  @Published var backdrop: Bool {
    didSet {
      defaults.set(backdrop, forKey: "focusBackdrop")
      updateCompanions()
    }
  }
  @Published var quiet: Bool { didSet { defaults.set(quiet, forKey: "focusQuiet") } }
  @Published var ambience: Ambient.Kind? {
    didSet {
      defaults.set(ambience?.rawValue, forKey: "focusAmbience")
      updateCompanions()
    }
  }
  /// The sound this session started, so one chosen by hand is left alone.
  private var started: Ambient.Kind?
  private var softening = false
  @Published private(set) var blockedApps: [String]
  @Published private(set) var blockedSites: [String]
  @Published private(set) var browserRefused = false
  @Published private(set) var shortcut: NoteShortcut
  @Published private(set) var shortcutProblem: String?
  /// Time left in a running session, shown beside the menu bar icon.
  @Published private(set) var menuTitle: String?

  private var enabled = false
  private var observation: AnyCancellable?
  private var timer: Timer?
  private var wake: NSObjectProtocol?
  private var hotKey: EventHotKeyRef?
  private var ticks = 0
  private lazy var alerts = FocusAlerts()

  init(store: FocusStore? = nil, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let plan =
      defaults.data(forKey: "focusPlan").flatMap { try? JSONDecoder().decode(FocusPlan.self, from: $0) }
      ?? FocusPlan()
    self.store = store ?? FocusStore()
    self.store.plan = plan
    autoBreak = defaults.object(forKey: "focusAutoBreak") as? Bool ?? true
    autoFocus = defaults.bool(forKey: "focusAutoFocus")
    fullScreen = defaults.bool(forKey: "focusFullScreen")
    sound = defaults.string(forKey: "focusSound") ?? "Glass"
    guardOn = defaults.bool(forKey: "focusGuard")
    keepAwake = defaults.bool(forKey: "focusKeepAwake")
    backdrop = defaults.bool(forKey: "focusBackdrop")
    quiet = defaults.bool(forKey: "focusQuiet")
    ambience = defaults.string(forKey: "focusAmbience").flatMap(Ambient.Kind.init)
    blockedApps = defaults.stringArray(forKey: "focusBlockedApps") ?? []
    blockedSites = defaults.stringArray(forKey: "focusBlockedSites") ?? []
    shortcut =
      defaults.data(forKey: "focusShortcut").flatMap {
        try? JSONDecoder().decode(NoteShortcut.self, from: $0)
      } ?? Self.standardShortcut
    site.denied = { [weak self] refused in
      if self?.browserRefused != refused { self?.browserRefused = refused }
    }
    site.pause = { [weak self] in self?.pause() }
  }

  // MARK: Lifecycle

  func observe() {
    observation = UtilityStore.shared.$installations
      .map { $0["focus"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] enabled in self?.setEnabled(enabled) }
  }

  private func setEnabled(_ on: Bool) {
    guard on != enabled else { return }
    enabled = on
    guard on else {
      // A session left running would finish unseen, so hold it.
      store.pause()
      timer?.invalidate()
      timer = nil
      if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
      wake = nil
      unregister()
      alerts.dismiss()
      refresh()
      return
    }
    register(shortcut)
    let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    wake = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    tick()
  }

  func tick(now: Date = Date()) {
    if let finished = store.finishIfDue(now: now) {
      // After sleep or a relaunch, don't start a phase nobody is there for.
      let fresh = now.timeIntervalSince(finished.ended) < 60
      let next = store.clock.phase
      if fresh && (next == .focus ? autoFocus : autoBreak) { store.start(now: now) }
      alerts.present(
        finished: finished.phase, next: next, minutes: Int(plan.seconds(next) / 60),
        started: store.clock.running, fullScreen: fullScreen && !ShotRecorder.shared.isActive, sound: sound,
        start: { [weak self] in self?.start() })
    }
    refresh()
    ticks += 1
    if ticks.isMultiple(of: 4) { site.check() }
  }

  private func refresh() {
    let title = enabled && store.clock.running ? store.time() : nil
    if menuTitle != title { menuTitle = title }
    updateGuard()
    updateCompanions()
  }

  /// A focus phase is running, not a break.
  var focusing: Bool { enabled && store.clock.running && store.clock.phase == .focus }

  private func updateCompanions() {
    KeepAwake.shared.hold(.focus, focusing && keepAwake)
    let softens = focusing && backdrop
    if softens != softening {
      softening = softens
      BackdropController.shared.hold(softens)
    }
    let wanted = focusing ? ambience : nil
    guard wanted != started else { return }
    if let started, Ambient.shared.playing == started { Ambient.shared.stop() }
    if let wanted, Ambient.shared.playing == nil { Ambient.shared.toggle(wanted) }
    started = wanted
  }

  private func updateGuard() {
    site.update(
      active: focusing && guardOn,
      apps: Set(blockedApps), domains: blockedSites)
  }

  // MARK: Controls

  func start() {
    guard enabled else { return }
    alerts.dismiss()
    store.start()
    refresh()
  }

  func pause() {
    store.pause()
    refresh()
  }

  func toggle() {
    if store.clock.running { pause() } else { start() }
  }

  func extend(minutes: Int = 5) {
    store.extend(minutes: minutes)
    refresh()
  }

  func skip() {
    store.skip()
    refresh()
  }

  func reset() {
    store.reset()
    refresh()
  }

  // MARK: Blocking

  func block(app id: String) {
    // Blocking Sweetmac itself would leave no way to stop a session.
    guard id != Bundle.main.bundleIdentifier, !blockedApps.contains(id) else { return }
    saveApps(blockedApps + [id])
  }

  func unblock(app id: String) { saveApps(blockedApps.filter { $0 != id }) }

  /// Returns false when the text isn't a website.
  @discardableResult
  func block(site text: String) -> Bool {
    guard let domain = FocusGuard.domain(text) else { return false }
    if !blockedSites.contains(domain) { saveSites(blockedSites + [domain]) }
    return true
  }

  func unblock(site domain: String) { saveSites(blockedSites.filter { $0 != domain }) }

  private func saveApps(_ apps: [String]) {
    blockedApps = apps
    defaults.set(apps, forKey: "focusBlockedApps")
    updateGuard()
  }

  private func saveSites(_ sites: [String]) {
    blockedSites = sites
    defaults.set(sites, forKey: "focusBlockedSites")
    updateGuard()
  }

  // MARK: Shortcut

  func register(_ value: NoteShortcut) {
    var ref: EventHotKeyRef?
    if value == shortcut && hotKey != nil {
      shortcutProblem = nil
      return
    }
    if enabled {
      guard
        RegisterEventHotKey(
          value.key, value.flags, EventHotKeyID(signature: 0x5357_4D43, id: Self.hotKeyID),
          GetApplicationEventTarget(), 0, &ref) == noErr
      else {
        shortcutProblem = "\(value.label) is already in use. Choose another shortcut."
        return
      }
      unregister()
      hotKey = ref
    }
    shortcut = value
    shortcutProblem = nil
    defaults.set(try? JSONEncoder().encode(value), forKey: "focusShortcut")
  }

  /// Lets the shortcut field see the current keys.
  func suspendShortcut() { unregister() }
  func resumeShortcut() {
    if enabled && hotKey == nil { register(shortcut) }
  }

  private func unregister() {
    if let hotKey { UnregisterEventHotKey(hotKey) }
    hotKey = nil
  }
}

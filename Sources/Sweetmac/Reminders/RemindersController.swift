import Carbon.HIToolbox
import Combine
import SwiftUI

@MainActor final class RemindersController: NSObject, ObservableObject, NSWindowDelegate {
  static let shared = RemindersController()
  static let hotKeyID: UInt32 = 3
  static let standardShortcut = NoteShortcut(
    key: UInt32(kVK_ANSI_R), flags: UInt32(controlKey | optionKey), label: "⌃⌥R")
  static let sounds = [
    "Glass", "Ping", "Hero", "Submarine", "Funk", "Blow", "Bottle", "Frog", "Morse", "Pop",
    "Purr", "Sosumi", "Basso", "Tink",
  ]

  static let snoozeChoices = [1, 5, 7, 10, 15, 30]

  let store: ReminderStore
  private let defaults: UserDefaults

  @Published var fullScreen: Bool { didSet { defaults.set(fullScreen, forKey: "reminderFullScreen") } }
  @Published var snoozeMinutes: Int { didSet { defaults.set(snoozeMinutes, forKey: "reminderSnooze") } }
  /// Empty means silent.
  @Published var sound: String { didSet { defaults.set(sound, forKey: "reminderSound") } }
  @Published var feedback: Bool { didSet { defaults.set(feedback, forKey: "reminderFeedback") } }
  /// Off by default: the widget is an overlay that appears when asked for.
  @Published var showWidget: Bool {
    didSet {
      defaults.set(showWidget, forKey: "reminderWidget")
      if showWidget { presentWidget() } else { hideWidget() }
    }
  }
  @Published private(set) var sync: Bool
  @Published private(set) var wantsSync: Bool
  private var syncRequest: Task<Void, Never>?
  @Published private(set) var syncProblem: String?
  @Published private(set) var shortcut: NoteShortcut
  @Published private(set) var shortcutProblem: String?

  private var enabled = false
  private var observation: AnyCancellable?
  private var changes: AnyCancellable?
  private var clock: Timer?
  private var wake: NSObjectProtocol?
  private var hotKey: EventHotKeyRef?
  /// Time left on the next timer, shown beside the menu bar icon.
  @Published private(set) var menuTitle: String?
  private var pendingHide: DispatchWorkItem?
  private var widget: Panel?
  private var anchorMoved = false
  let widgetModel = ReminderWidgetModel()
  private lazy var alerts = ReminderAlerts(controller: self)

  init(store: ReminderStore = ReminderStore(), defaults: UserDefaults = .standard) {
    self.store = store
    self.defaults = defaults
    fullScreen = defaults.object(forKey: "reminderFullScreen") as? Bool ?? true
    sound = defaults.string(forKey: "reminderSound") ?? "Glass"
    snoozeMinutes = defaults.object(forKey: "reminderSnooze") as? Int ?? 5
    feedback = defaults.object(forKey: "reminderFeedback") as? Bool ?? true
    showWidget = defaults.bool(forKey: "reminderWidget")
    let preference = defaults.bool(forKey: "reminderSync")
    wantsSync = preference
    sync = preference && AppleReminders.allowed
    shortcut =
      defaults.data(forKey: "reminderShortcut").flatMap {
        try? JSONDecoder().decode(NoteShortcut.self, from: $0)
      } ?? Self.standardShortcut
    super.init()
    widgetModel.finished = { [weak self] created in
      MainActor.assumeIsolated { self?.dismissOverlay(after: created ? 1.4 : 0) }
    }
  }

  // MARK: Lifecycle

  func observe() {
    observation = UtilityStore.shared.$installations
      .map { $0["reminders"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] enabled in self?.setEnabled(enabled) }
  }

  private func setEnabled(_ on: Bool) {
    guard on != enabled else { return }
    enabled = on
    guard on else {
      clock?.invalidate()
      clock = nil
      if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
      wake = nil
      changes = nil
      unregister()
      menuTitle = nil
      hideWidget()
      alerts.dismiss()
      return
    }
    register(shortcut)
    let clock = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    RunLoop.main.add(clock, forMode: .common)
    self.clock = clock
    wake = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    changes = store.$reminders.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.updateStatus()
    }
    if showWidget { presentWidget() }
    tick()
  }

  private func tick() {
    let due = store.finishDue()
    if !due.isEmpty { alerts.present(due, fullScreen: fullScreen && !QuietTime.now, sound: sound) }
    updateStatus()
  }

  private func updateStatus() {
    let title = store.active.first?.clock()
    if menuTitle != title { menuTitle = title }
  }

  // MARK: Timers

  func add(_ title: String, minutes: Int, kind: Reminder.Kind = .reminder) {
    let reminder = store.add(title, minutes: minutes, kind: kind)
    perform(.levelChange)
    guard sync else { return }
    if let id = AppleReminders.shared.add(reminder) {
      store.link(reminder.id, to: id)
      syncProblem = nil
    } else {
      syncProblem = "Couldn’t add “\(reminder.title)” to Apple Reminders."
    }
  }

  func delete(_ id: Reminder.ID) {
    guard let removed = store.delete(id) else { return }
    perform(.generic)
    if let external = removed.externalID { AppleReminders.shared.remove(external) }
  }

  /// Dismissing an alert ticks it off on the other devices too.
  func complete(_ reminders: [Reminder]) {
    reminders.compactMap(\.externalID).forEach(AppleReminders.shared.complete)
  }

  func snooze(_ reminders: [Reminder]) {
    complete(reminders)
    reminders.forEach { add($0.title, minutes: snoozeMinutes, kind: $0.kind ?? .reminder) }
  }

  func setSync(_ on: Bool) {
    syncRequest?.cancel()
    syncRequest = nil
    wantsSync = on
    defaults.set(on, forKey: "reminderSync")
    syncProblem = nil
    guard on else { sync = false; return }
    if AppleReminders.allowed {
      refreshSyncAccess()
      return
    }
    syncRequest = Task {
      _ = await AppleReminders.shared.requestAccess()
      guard !Task.isCancelled else { return }
      syncRequest = nil
      refreshSyncAccess()
    }
  }

  func refreshSyncAccess() {
    guard syncRequest == nil else { return }
    sync = wantsSync && AppleReminders.allowed
    syncProblem = wantsSync && !sync
      ? "Allow Sweetmac in System Settings → Privacy & Security → Reminders."
      : nil
  }

  // MARK: Feedback

  func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
    guard feedback else { return }
    NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
  }

  /// A tap and a quiet click for each step of the minute drag.
  func step() {
    guard feedback else { return }
    perform(.alignment)
    guard let tick = NSSound(named: "Tink")?.copy() as? NSSound else { return }
    tick.volume = 0.08
    tick.play()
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
    defaults.set(try? JSONEncoder().encode(value), forKey: "reminderShortcut")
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

  // MARK: Widget

  var widgetVisible: Bool { widget?.isVisible == true }

  /// The shortcut brings up the widget ready for a new timer, and puts it away again.
  func toggleWidget() {
    guard enabled else { return }
    if showWidget {
      if widgetVisible { hideWidget() } else { presentWidget() }
    } else if widgetVisible {
      hideWidget()
    } else {
      newReminder()
    }
  }

  func newReminder(title: String = "") {
    guard enabled else { return }
    closeMenu?()
    presentWidget()
    widget?.makeKeyAndOrderFront(nil)
    // The + shows first, so the pill is seen growing out of it.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
      guard let self, widgetVisible else { return }
      widgetModel.compose(title: title)
    }
  }

  /// A new timer shows its ring for a moment before the overlay leaves.
  private func dismissOverlay(after delay: TimeInterval) {
    guard !showWidget else {
      // It stays on screen, but hands the keyboard back to your app.
      if widget?.isKeyWindow == true {
        widget?.orderOut(nil)
        widget?.orderFrontRegardless()
      }
      return
    }
    let work = DispatchWorkItem { [weak self] in
      guard let self, !showWidget, widgetModel.stage == .idle else { return }
      widget?.orderOut(nil)
    }
    pendingHide?.cancel()
    pendingHide = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  private func presentWidget() {
    guard enabled else { return }
    pendingHide?.cancel()
    if widget == nil {
      let panel = Panel(
        contentRect: NSRect(x: 0, y: 0, width: 60, height: 80),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.hasShadow = false
      panel.level = .floating
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
      panel.hidesOnDeactivate = false
      panel.isReleasedWhenClosed = false
      panel.delegate = self
      let host = FirstClickHostingView(rootView: ReminderWidget(controller: self, model: widgetModel))
      host.sizingOptions = []
      panel.contentView = host
      widget = panel
      place(size: panel.frame.size)
    }
    widget?.orderFrontRegardless()
  }

  private func hideWidget() {
    widgetModel.collapse()
    widget?.orderOut(nil)
  }

  /// The widget's top center, which stays put while it grows and shrinks.
  private var anchor: CGPoint {
    get {
      if let saved = defaults.array(forKey: "reminderAnchor") as? [Double], saved.count == 2 {
        let point = CGPoint(x: saved[0], y: saved[1])
        if NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }) {
          return point
        }
      }
      let screen = NSScreen.main?.visibleFrame ?? .zero
      return CGPoint(x: screen.midX, y: screen.maxY - 12)
    }
    set { defaults.set([newValue.x, newValue.y], forKey: "reminderAnchor") }
  }

  private var shrink: DispatchWorkItem?

  /// Grows at once. Shrinks after the spring settles, so nothing is clipped on the way.
  func place(size: CGSize) {
    guard let widget, size.width > 0, size.height > 0 else { return }
    shrink?.cancel()
    let current = widget.frame.size
    let roomy = CGSize(width: max(size.width, current.width), height: max(size.height, current.height))
    if roomy != size, widget.isVisible {
      let work = DispatchWorkItem { [weak self] in self?.setFrame(size) }
      shrink = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
      setFrame(roomy)
    } else {
      setFrame(size)
    }
  }

  private func setFrame(_ size: CGSize) {
    guard let widget else { return }
    let top = anchor
    var frame = NSRect(
      x: (top.x - size.width / 2).rounded(), y: (top.y - size.height).rounded(),
      width: size.width.rounded(.up), height: size.height.rounded(.up))
    if let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(top) }) {
      let visible = screen.visibleFrame
      frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.width)
      frame.origin.y = min(max(frame.origin.y, visible.minY), visible.maxY - frame.height)
    }
    widget.setFrame(frame, display: true)
  }

  func moveWidget(to origin: CGPoint) {
    guard let widget else { return }
    widget.setFrameOrigin(origin)
    anchor = CGPoint(x: widget.frame.midX, y: widget.frame.maxY)
  }

  var widgetOrigin: CGPoint { widget?.frame.origin ?? .zero }

  func resetPosition() {
    defaults.removeObject(forKey: "reminderAnchor")
    if let widget { place(size: widget.frame.size) }
  }

  func windowDidResignKey(_ notification: Notification) { widgetModel.collapse() }

  // MARK: Menu bar

  /// Set by the app, which owns the menu bar item and its panel.
  var closeMenu: (() -> Void)?

  var openPage: (() -> Void)?

  func showPage() {
    closeMenu?()
    openPage?()
  }
}

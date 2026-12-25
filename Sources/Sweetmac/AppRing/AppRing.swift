import Carbon.HIToolbox
import Combine
import SwiftUI

enum RingMotion: String, CaseIterable { case deal = "Deal", bloom = "Bloom", fade = "Fade" }
enum RingOrder: String, CaseIterable { case mostUsed = "Most used first", name = "Alphabetical" }
enum RingHold: String, CaseIterable { case hold = "Hold, point and let go", press = "Press, then choose" }

/// The ring of app icons around the pointer. It works by itself, and for App Keys, which shows it
/// with its own apps. The panel is built once and kept, so it opens at once.
@MainActor final class AppRing: ObservableObject {
  static let shared = AppRing()

  /// One app in the ring.
  struct Item: Identifiable {
    /// The app's bundle id.
    let id: String
    let name: String
    let icon: NSImage
    let letter: String?
    let running: Bool
  }

  // MARK: Settings

  @Published var style: RingStyle { didSet { defaults.set(style.rawValue, forKey: "ringStyle") } }
  @Published var motion: RingMotion { didSet { defaults.set(motion.rawValue, forKey: "ringMotion") } }
  /// 1 is normal, 2 is twice as fast.
  @Published var speed: Double { didSet { defaults.set(speed, forKey: "ringSpeed") } }
  @Published var scale: Double { didSet { defaults.set(scale, forKey: "ringScale") } }
  @Published var order: RingOrder { didSet { defaults.set(order.rawValue, forKey: "ringOrder") } }
  @Published var hold: RingHold { didSet { defaults.set(hold.rawValue, forKey: "ringHold") } }
  /// 2 is the middle button. Nil is none.
  @Published var button: Int? {
    didSet {
      defaults.set(button, forKey: "ringButton")
      refreshButton()
    }
  }
  /// Always shown, open or not.
  @Published var pinned: [String] { didSet { defaults.set(pinned, forKey: "ringPinned") } }
  @Published var hidden: [String] { didSet { defaults.set(hidden, forKey: "ringHidden") } }
  @Published private(set) var needsAccessibility = false

  // MARK: What is on screen

  @Published private(set) var shown: [Item] = []
  @Published private(set) var layout = RingLayout(style: .ring, count: 0, of: 0, scale: 1, room: CGSize(width: 1000, height: 1000))
  @Published private(set) var highlighted: String?
  @Published private(set) var query = ""
  /// False puts every tile back in the hand, ready to be dealt.
  @Published private(set) var dealt = false

  /// Called with the app clicked in a ring another utility is showing.
  var onChoose: ((Item) -> Void)?

  let shortcut: GlobalShortcut
  let apps = RingApps()
  private let defaults: UserDefaults
  private let mouse = RingButton()
  private(set) var panel: RingPanel?
  /// Tests open it without anyone seeing it.
  var unseen = false
  private var all: [Item] = []
  private var room = CGSize.zero
  /// Another utility is showing it, and does the keys itself.
  private var guest = false
  private var enabled = false
  private var uses: [String: Int]
  private var observation: AnyCancellable?
  private var observers: [(NotificationCenter, NSObjectProtocol)] = []
  private var outside: Any?
  private var timer: Timer?
  /// What opened it, while letting go can still select an app.
  private enum HoldSource { case shortcut(NoteShortcut), mouse }
  private var holding: HoldSource?
  private var opened = ContinuousClock.now
  private var start = CGPoint.zero
  private var last = CGPoint.zero
  private var moved = false

  var isOpen: Bool { timer != nil }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    shortcut = .appRing
    func load<T: RawRepresentable>(_ key: String, _ standard: T) -> T where T.RawValue == String {
      defaults.string(forKey: key).flatMap(T.init) ?? standard
    }
    style = load("ringStyle", .ring)
    motion = load("ringMotion", .deal)
    order = load("ringOrder", .mostUsed)
    hold = load("ringHold", .hold)
    speed = defaults.object(forKey: "ringSpeed") as? Double ?? 1
    scale = defaults.object(forKey: "ringScale") as? Double ?? 1
    button = defaults.object(forKey: "ringButton") as? Int
    pinned = defaults.stringArray(forKey: "ringPinned") ?? []
    hidden = defaults.stringArray(forKey: "ringHidden") ?? []
    uses = defaults.dictionary(forKey: "ringUses") as? [String: Int] ?? [:]
    mouse.onPress = { [weak self] down in self?.pressed(down) }
  }

  func observe() {
    observation = UtilityStore.shared.$installations
      .map { $0["appring"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] on in MainActor.assumeIsolated { self?.setEnabled(on) } }
  }

  private func setEnabled(_ on: Bool) {
    enabled = on
    shortcut.setEnabled(on)
    observers.forEach { $0.removeObserver($1) }
    observers = []
    if on {
      let workspace = NSWorkspace.shared.notificationCenter
      observers = [
        (workspace, workspace.addObserver(
          forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
          let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
          guard let id = app?.bundleIdentifier, app?.activationPolicy == .regular else { return }
          MainActor.assumeIsolated { self?.count(id) }
        }),
        // Sent when any app's Accessibility permission changes, a moment before the answer does.
        (DistributedNotificationCenter.default(), DistributedNotificationCenter.default().addObserver(
          forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { self?.refreshButton() } }
        }),
      ]
      // Once the rest of Sweetmac has started.
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in MainActor.assumeIsolated { self?.warm() } }
    } else if !guest {
      close()
    }
    refreshButton()
  }

  private func count(_ id: String) {
    uses = RingRules.counted(id, in: uses)
    defaults.set(uses, forKey: "ringUses")
  }

  func refreshButton() {
    let target = enabled ? button : nil
    let changed = mouse.number != target
    mouse.listen(for: target)
    if changed || !mouse.isListening, case .mouse? = holding { close() }
    needsAccessibility = enabled && button != nil && !mouse.isListening
  }

  // MARK: Opening by itself

  /// The apps to show now.
  func items() -> [Item] {
    let running = Dictionary(RingApps.running().map { ($0.bundleIdentifier!, $0) }, uniquingKeysWith: { first, _ in first })
    let order = RingRules.order(
      running: running.map { ($0.key, $0.value.localizedName ?? $0.key) }, pinned: pinned, hidden: Set(hidden), uses: uses,
      mostUsed: order == .mostUsed)
    return order.compactMap { apps.item($0, app: running[$0]) }
  }

  /// The shortcut opens it, or closes it when it was left open.
  func toggle() {
    if isOpen, !guest { return close() }
    open(from: .shortcut(shortcut.key))
  }

  private static func holds(_ shortcut: NoteShortcut) -> Bool {
    guard let key = CGKeyCode(exactly: shortcut.key), CGEventSource.keyState(.combinedSessionState, key: key) else { return false }
    let now = CGEventSource.flagsState(.combinedSessionState)
    let wanted: [(Int, CGEventFlags)] = [
      (cmdKey, .maskCommand), (optionKey, .maskAlternate), (controlKey, .maskControl), (shiftKey, .maskShift),
    ]
    return wanted.allSatisfy { shortcut.flags & UInt32($0.0) == 0 || now.contains($0.1) }
  }

  private func pressed(_ down: Bool) {
    guard down else {
      if case .mouse? = holding { released() }
      return
    }
    if isOpen, !guest { return close() }
    open(from: .mouse)
  }

  /// Opens at the pointer, and takes the keyboard for letters without activating Sweetmac.
  func open() { open(from: nil) }

  private func open(from source: HoldSource?) {
    guard enabled else { return }
    let list = items()
    guard !list.isEmpty else { return NSSound.beep() }
    guest = false
    present(list, near: NSEvent.mouseLocation)
    guard isOpen else { return }
    holding = hold == .hold ? source : nil
    panel?.makeKey()
    outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
      MainActor.assumeIsolated { self?.close() }
    }
  }

  // MARK: Opening for another utility

  /// Shows a ring for another utility: it takes no focus and reads no keys.
  func show(_ items: [Item], near point: CGPoint) {
    guard !items.isEmpty else { return hide() }
    guest = true
    present(items, near: point)
  }

  /// Lifts one tile, or none. A ring opened by its own shortcut is left alone.
  func highlight(_ id: String?) { if guest { lift(id) } }

  func hide() { if guest { close() } }

  // MARK: The panel

  private func present(_ items: [Item], near point: CGPoint) {
    if isOpen {
      let mine = guest
      close()
      guest = mine
    }
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
    let area = screen.visibleFrame
    all = items
    room = area.size
    query = ""
    let panel = panel ?? build()
    lay(items)
    panel.takesKeys = !guest
    panel.setFrame(RingLayout.frame(layout.size, near: point, in: area), display: false)
    panel.alphaValue = unseen ? 0 : 1
    panel.ignoresMouseEvents = unseen
    deal()
    if !unseen { panel.orderFrontRegardless() }
    opened = .now
    start = NSEvent.mouseLocation
    last = start
    moved = false
    // Only while it is open. Read rather than listened for, so it also follows the pointer past the edge.
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  private func build() -> RingPanel {
    let made = RingPanel(ring: self)
    panel = made
    return made
  }

  private func lay(_ items: [Item]) {
    highlighted = nil
    shown = items
    layout = RingLayout(style: style, count: items.count, of: all.count, scale: scale, room: room)
  }

  /// Every tile is put back first, without being seen, and then goes to its place. Choosing doesn't wait for it.
  private func deal() {
    dealt = false
    panel?.contentView?.layoutSubtreeIfNeeded()
    dealt = true
  }

  /// Sets out tiles without the panel, for drawing them in a test.
  func preview(_ items: [Item], count: Int, room: CGSize, dealt: Bool = false, lifted: Int? = nil) {
    all = items
    self.room = room
    lay(Array(items.prefix(count)))
    self.dealt = dealt
    highlighted = lifted.map { items[$0].id }
  }

  /// Draws it once where nobody sees, because the first time takes a quarter of a second.
  func warm() {
    guard enabled, panel == nil else { return }
    let list = items()
    guard !list.isEmpty, let area = NSScreen.main?.visibleFrame else { return }
    let panel = build()
    all = list
    room = area.size
    lay(list)
    dealt = true
    panel.alphaValue = 0
    panel.ignoresMouseEvents = true
    panel.setFrame(RingLayout.frame(layout.size, near: CGPoint(x: area.midX, y: area.midY), in: area), display: true)
    panel.orderFrontRegardless()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
      MainActor.assumeIsolated { if !self.isOpen { panel.orderOut(nil) } }
    }
  }

  func close() {
    guard isOpen else { return }
    timer?.invalidate()
    timer = nil
    holding = nil
    if let outside { NSEvent.removeMonitor(outside) }
    outside = nil
    panel?.takesKeys = false
    panel?.orderOut(nil)
    guest = false
  }

  // MARK: Choosing

  private func lift(_ id: String?) { if highlighted != id { highlighted = id } }

  private func index(at point: CGPoint, anywhere: Bool = false) -> Int? {
    guard let frame = panel?.frame else { return nil }
    return layout.index(at: CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y), anywhere: anywhere)
  }

  private func tick() {
    tickPointer()
    if case .shortcut(let shortcut)? = holding, !Self.holds(shortcut) { released() }
  }

  /// The pointer may have moved since it was last looked at.
  private func tickPointer() {
    let now = NSEvent.mouseLocation
    if now != last {
      last = now
      // Near an edge the ring opens beside the pointer, which mustn't count as pointing at something.
      if !moved { moved = hypot(now.x - start.x, now.y - start.y) > 3 }
      if moved { lift(index(at: now, anywhere: holding != nil).map { shown[$0].id }) }
    }
  }

  /// What opened it was let go: the app pointed at opens, and the centre closes it. A quick tap leaves it open.
  private func released() {
    guard isOpen, !guest, holding != nil else { return }
    tickPointer()
    if let item = chosen { return choose(item) }
    if !moved, opened.duration(to: .now) < .milliseconds(300) { holding = nil } else { close() }
  }

  private var chosen: Item? { shown.first { $0.id == highlighted } }

  func click(at point: CGPoint) {
    guard isOpen else { return }
    if let at = index(at: point) { choose(shown[at]) } else if !guest { close() }
  }

  func choose(_ item: Item) {
    let forOther = guest
    close()
    if forOther { onChoose?(item) } else { activate(item) }
  }

  private func activate(_ item: Item) {
    let url = apps.url(item.id)
    let app = RingApps.running().first { $0.bundleIdentifier == item.id }
    // An app that isn't in front may not bring others forward, unless Accessibility allows it.
    guard let app, app.processIdentifier != getpid(), AXIsProcessTrusted() else { return reopen(url) }
    let pid = app.processIdentifier
    if app.isHidden { app.unhide() }
    WindowMover.queue.async {
      WindowMover.raise(nil, of: pid)
      let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
      let has = list?.contains { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }
      // With every window closed or minimised, this brings one back as the Dock does.
      if has == false { DispatchQueue.main.async { MainActor.assumeIsolated { self.reopen(url) } } }
    }
  }

  private func reopen(_ url: URL?) { if let url { AppIndex.open(url) } else { NSSound.beep() } }

  // MARK: Keys

  /// True when the key was used.
  func key(_ code: Int, _ characters: String) -> Bool {
    guard isOpen, !guest else { return false }
    switch code {
    case kVK_Escape: close()
    case kVK_Return, kVK_ANSI_KeypadEnter: if let item = chosen { choose(item) }
    case kVK_RightArrow, kVK_DownArrow: step(1)
    case kVK_LeftArrow, kVK_UpArrow: step(-1)
    case kVK_Tab: step(NSEvent.modifierFlags.contains(.shift) ? -1 : 1)
    case kVK_Delete: narrow(String(query.dropLast()))
    default:
      guard characters.count == 1, let letter = characters.first, letter.isLetter || letter.isNumber else { return false }
      narrow(query + characters)
    }
    return true
  }

  private func step(_ by: Int) {
    guard !shown.isEmpty else { return }
    let at = shown.firstIndex { $0.id == highlighted }
    lift(shown[at.map { ($0 + by + shown.count) % shown.count } ?? (by > 0 ? 0 : shown.count - 1)].id)
    if NSWorkspace.shared.isVoiceOverEnabled, let name = chosen?.name, let panel {
      NSAccessibility.post(
        element: panel, notification: .announcementRequested,
        userInfo: [.announcement: name, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
  }

  /// Letters that match nothing are ignored. Down to one, it opens.
  private func narrow(_ text: String) {
    guard text != query else { return }
    let found = RingRules.matches(text, in: all.map(\.name)).map { all[$0] }
    guard !found.isEmpty else { return }
    query = text
    if found.count == 1, !text.isEmpty { return choose(found[0]) }
    guard found.map(\.id) != shown.map(\.id) else { return }
    lay(found)
    if !text.isEmpty { highlighted = found[0].id }
    moved = false
    start = NSEvent.mouseLocation
    deal()
  }
}

/// Stays out of the way of the app in front, and takes the keyboard only when asked to.
final class RingPanel: NSPanel {
  var takesKeys = false
  private weak var ring: AppRing?

  init(ring: AppRing) {
    self.ring = ring
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    level = .popUpMenu
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    animationBehavior = .none
    title = "App Ring"
    let host = RingHost(rootView: RingView(ring: ring))
    host.sizingOptions = []
    host.click = { [weak ring] in ring?.click(at: $0) }
    host.cancel = { [weak ring] in ring?.close() }
    contentView = host
  }

  override var canBecomeKey: Bool { takesKeys }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

  override func keyDown(with event: NSEvent) {
    if event.modifierFlags.contains(.command) || ring?.key(Int(event.keyCode), event.charactersIgnoringModifiers ?? "") != true {
      NSSound.beep()
    }
  }

  override func resignKey() {
    super.resignKey()
    if takesKeys { ring?.close() }
  }
}

/// The whole panel is one target, because it is the direction of a click that counts.
private final class RingHost: NSHostingView<RingView> {
  var click: ((CGPoint) -> Void)?
  var cancel: (() -> Void)?
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
  override func mouseDown(with event: NSEvent) { click?(NSEvent.mouseLocation) }
  override func rightMouseDown(with event: NSEvent) { cancel?() }
}

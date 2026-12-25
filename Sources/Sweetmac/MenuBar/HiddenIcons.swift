import AppKit

/// Hides the menu bar icons left of a divider by making the divider so long that they no longer fit.
/// A chevron beside it shows them again. Off until turned on.
@MainActor final class HiddenIcons: ObservableObject {
  static let shared = HiddenIcons()
  nonisolated static let delays = [0, 5, 10, 30]
  /// macOS 27 drops an item wider than about half the display, so there the length is shared out.
  nonisolated static let inPieces = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27

  private let defaults: UserDefaults
  @Published private(set) var on: Bool
  /// Seconds until the icons hide again by themselves. 0 is never.
  @Published var hideAfter: Int {
    didSet {
      defaults.set(hideAfter, forKey: "hiddenIconsHideAfter")
      shownAt = Date()
      waitToHide()
    }
  }
  @Published var startHidden: Bool {
    didSet { defaults.set(startHidden, forKey: "hiddenIconsStartHidden") }
  }
  @Published private(set) var hidden = false
  /// Why the icons could not be hidden, and what to do about it.
  @Published private(set) var problem: MenuBarOrder?

  private var chevron: NSStatusItem?
  private var divider: NSStatusItem?
  private var spacers: [NSStatusItem] = []
  /// Sweetmac's own menu bar item, which must stay in reach.
  private weak var own: NSStatusItem?
  private var work: Task<Void, Never>?
  private var timer: Timer?
  private var shownAt = Date()
  /// Hidden icons were brought out, so they go back by themselves.
  private var revealed = false
  /// Icons are about to hide, once macOS has placed the items.
  private var hidesSoon = false
  private var screens: NSObjectProtocol?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    on = defaults.bool(forKey: "hiddenIcons")
    hideAfter = defaults.object(forKey: "hiddenIconsHideAfter") as? Int ?? 10
    startHidden = defaults.object(forKey: "hiddenIconsStartHidden") as? Bool ?? true
  }

  func observe(own: NSStatusItem? = nil) {
    self.own = own
    if on { start(hide: startHidden) }
  }

  func set(_ on: Bool) {
    guard on != self.on else { return }
    self.on = on
    defaults.set(on, forKey: "hiddenIcons")
    // Nothing hides when it is first turned on: the divider has to be seen to be used.
    if on { start(hide: false) } else { stop() }
  }

  func toggle() {
    if hidden { show() } else { hide() }
  }

  // MARK: The items

  private func start(hide: Bool) {
    guard chevron == nil else { return }
    // Each new item goes to the left of the ones before it.
    chevron = item("SweetmacHiddenIconsChevron", length: NSStatusItem.squareLength)
    if Self.inPieces { spacers = (1..<MenuBarFit.pieces).map { item("SweetmacHiddenIconsSpacer\($0)", length: 0) } }
    divider = item("SweetmacHiddenIconsDivider", length: MenuBarFit.shown)
    chevron?.button?.target = self
    chevron?.button?.action = #selector(clicked)
    chevron?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    divider?.button?.toolTip = "Hold ⌘ and drag icons to the left of this line to hide them"
    divider?.button?.setAccessibilityLabel("Hidden icons divider")
    screens = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.screensChanged() } }
    set(hidden: false)
    if hide { hideSoon() }
  }

  private func item(_ name: String, length: CGFloat) -> NSStatusItem {
    let item = NSStatusBar.system.statusItem(withLength: length)
    item.autosaveName = name
    item.isVisible = true
    return item
  }

  /// Taking the items away is what brings every icon back, whatever state they were in.
  private func stop() {
    show()
    timer?.invalidate()
    timer = nil
    screens.map(NotificationCenter.default.removeObserver)
    screens = nil
    ([chevron, divider] + spacers).compactMap { $0 }.forEach(NSStatusBar.system.removeStatusItem)
    (chevron, divider, spacers) = (nil, nil, [])
    revealed = false
    problem = nil
  }

  // MARK: Showing and hiding

  func show() {
    work?.cancel()
    hidesSoon = false
    stretch([])
    if hidden { revealed = true }
    set(hidden: false)
    shownAt = Date()
    waitToHide()
  }

  func hide() {
    guard chevron != nil, !hidden else { return }
    work?.cancel()
    hidesSoon = false
    work = Task { [weak self] in _ = await self?.collapse() }
  }

  /// macOS needs a moment to place items after launch or a change of screens.
  private func hideSoon() {
    work?.cancel()
    hidesSoon = true
    work = Task { [weak self] in
      for _ in 0..<5 {
        try? await Task.sleep(for: .seconds(1.5))
        guard !Task.isCancelled, let self else { return }
        if await self.collapse() { break }
      }
      if !Task.isCancelled { self?.hidesSoon = false }
    }
  }

  /// Leaves the icons alone unless every item is where it should be, and brings them back if the
  /// chevron did not survive. False means it is worth trying again later.
  private func collapse() async -> Bool {
    guard !Task.isCancelled, chevron != nil else { return false }
    let order = MenuBarOrder.check(
      divider: frame(divider), spacers: spacers.map(frame), chevron: frame(chevron), own: frame(own))
    problem = order == .ready ? nil : order
    guard order == .ready, let edge = frame(chevron), let screen = chevron?.button?.window?.screen else { return false }

    set(hidden: true)
    if Self.inPieces {
      let bars = NSScreen.screens.map {
        // What is right of the notch, measured from the right edge.
        MenuBarFit.Bar(width: $0.frame.width, start: $0.auxiliaryTopRightArea.map { [w = $0.frame.width] in w - $0.width } ?? 0)
      }
      let target = MenuBarFit.target(right: screen.frame.maxX - edge.minX, bars: bars)
      let limit = MenuBarFit.limit(bars)
      var length = MenuBarFit.shown
      // Small steps: macOS 27 does not move the neighbors along for a big one.
      while length < target {
        length = min(target, length + MenuBarFit.step)
        stretch(MenuBarFit.split(length, limit: limit))
        try? await Task.sleep(for: .milliseconds(30))
        guard !Task.isCancelled else { return false }
        guard frame(chevron) != nil else { return giveUp() }
        // The divider ran out of room, so everything left of it has too.
        if frame(divider) == nil {
          stretch(MenuBarFit.split(max(MenuBarFit.shown, length - 2 * MenuBarFit.step), limit: limit))
          break
        }
      }
    } else {
      stretch([MenuBarFit.length(for: NSScreen.screens.map(\.frame.width))])
    }
    try? await Task.sleep(for: .milliseconds(400))
    guard !Task.isCancelled else { return false }
    guard frame(chevron) != nil else { return giveUp() }
    return true
  }

  /// For drawing the settings in a test.
  func show(problem: MenuBarOrder) { self.problem = problem }

  private func giveUp() -> Bool {
    stretch([])
    set(hidden: false)
    // Trying again by itself would only make the menu bar flicker.
    revealed = false
    problem = .noRoom
    return true
  }

  /// Lengths for the divider and then the spacers. None puts them back to normal.
  private func stretch(_ lengths: [CGFloat]) {
    divider?.length = lengths.first ?? MenuBarFit.shown
    for (index, spacer) in spacers.enumerated() {
      spacer.length = index + 1 < lengths.count ? lengths[index + 1] : 0
    }
  }

  private func set(hidden: Bool) {
    if hidden { timer?.invalidate() }
    if self.hidden != hidden { self.hidden = hidden }
    let label = hidden ? "Show hidden icons" : "Hide icons"
    chevron?.button?.image = NSImage(
      systemSymbolName: hidden ? "chevron.left" : "chevron.right", accessibilityDescription: label)
    chevron?.button?.toolTip = "\(label) · Right-click for options"
    chevron?.button?.setAccessibilityLabel(label)
    divider?.button?.image = hidden ? nil : Self.line
    // A long blank button must not light up when clicked.
    divider?.button?.isEnabled = !hidden
  }

  private static let line: NSImage = {
    let image = NSImage(size: NSSize(width: 2, height: 16), flipped: false) { rect in
      NSColor.black.withAlphaComponent(0.6).setFill()
      NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
      return true
    }
    image.isTemplate = true
    return image
  }()

  /// Where an item is in the menu bar, or nil when it isn't on any screen.
  private func frame(_ item: NSStatusItem?) -> CGRect? {
    guard let window = item?.button?.window, let screen = window.screen else { return nil }
    let frame = window.frame
    guard frame.midX > screen.frame.minX, frame.midX < screen.frame.maxX else { return nil }
    // macOS 27 keeps an item that did not fit under its own « button, on screen but not visible.
    if Self.inPieces && !window.occlusionState.contains(.visible) { return nil }
    return frame
  }

  // MARK: Hiding again

  private func waitToHide() {
    timer?.invalidate()
    timer = nil
    guard chevron != nil, !hidden, revealed,
      let wait = MenuBarFit.wait(hideAfter, since: shownAt, now: Date(), busy: Self.pointerIsBusy)
    else { return }
    if wait == 0 { return hideAgain() }
    let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.waitToHide() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  private func hideAgain() {
    work?.cancel()
    work = Task { [weak self] in
      guard let self, await !self.collapse(), !Task.isCancelled else { return }
      // A full-screen app may be covering the menu bar. Try again later.
      self.shownAt = Date()
      self.waitToHide()
    }
  }

  /// The pointer is on the menu bar or in a menu, so an icon is probably in use.
  private static var pointerIsBusy: Bool {
    let mouse = NSEvent.mouseLocation
    let bar = NSScreen.screens.contains {
      mouse.x >= $0.frame.minX && mouse.x <= $0.frame.maxX && mouse.y <= $0.frame.maxY
        && mouse.y >= $0.frame.maxY - max(NSStatusBar.system.thickness, $0.safeAreaInsets.top)
    }
    guard !bar, let primary = NSScreen.screens.first else { return bar }
    let point = CGPoint(x: mouse.x, y: primary.frame.maxY - mouse.y)
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return windows.contains {
      guard $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)),
        let bounds = $0[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds)
      else { return false }
      return rect.contains(point)
    }
  }

  private func screensChanged() {
    // Start over: the lengths and the order both depend on the screens.
    guard hidden || hidesSoon else { return }
    show()
    hideSoon()
  }

  // MARK: The chevron

  @objc private func clicked() {
    if NSApp.currentEvent?.type == .rightMouseUp { return openMenu() }
    if hidden { return show() }
    work?.cancel()
    hidesSoon = false
    work = Task { [weak self] in
      _ = await self?.collapse()
      if !Task.isCancelled, self?.problem != nil { self?.openMenu() }
    }
  }

  private func openMenu() {
    guard let button = chevron?.button else { return }
    let menu = NSMenu()
    func add(_ title: String, _ action: Selector?) {
      menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
    }
    if let problem {
      add(problem.title, nil)
      add("How to Fix It…", #selector(openSettings))
      menu.addItem(.separator())
    }
    add(hidden ? "Show Hidden Icons" : "Hide Icons", #selector(clickedMenu))
    add("Settings…", #selector(openSettings))
    menu.addItem(.separator())
    add("Turn Off Hidden Icons", #selector(turnOff))
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 5), in: button)
  }

  @objc private func clickedMenu() { toggle() }
  @objc private func turnOff() { set(false) }
  @objc private func openSettings() {
    NotificationCenter.default.post(name: .openSuitePage, object: SuitePage.general)
  }
}

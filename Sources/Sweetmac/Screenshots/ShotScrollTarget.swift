import AppKit

/// The window auto scroll was pointed at. Scrolling goes nowhere else.
struct ShotScrollTarget: Equatable {
  struct Window: Equatable {
    let id: CGWindowID
    let layer: Int
    var alpha = 1.0
    /// Measured from the top left of the main display.
    let frame: CGRect
  }

  let id: CGWindowID
  /// Overlays that were already there, such as another app's invisible full-screen panel.
  private let overlays: Set<CGWindowID>

  /// Takes the frontmost ordinary window in the middle of the region. `windows` run front to back.
  init?(region: CGRect, windows: [Window], own: Set<CGWindowID>) {
    let middle = CGPoint(x: region.midX, y: region.midY)
    guard
      let window = windows.first(where: {
        !own.contains($0.id) && Self.ordinary.contains($0.layer) && $0.alpha > 0.05
          && $0.frame.contains(middle)
      })
    else { return nil }
    id = window.id
    overlays = Set(windows.filter { !Self.ordinary.contains($0.layer) }.map(\.id))
  }

  /// Whether a scroll at this point would reach the chosen window.
  func isHit(at point: CGPoint, windows: [Window], own: Set<CGWindowID>) -> Bool {
    windows.first {
      $0.frame.contains(point) && !own.contains($0.id) && !overlays.contains($0.id)
        && $0.alpha > 0.05
    }?.id == id
  }

  /// Below the Dock and the menu bar.
  private static let ordinary = 0..<20

  static func onScreen() -> [Window] {
    let list =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[CFString: Any]] ?? []
    return list.compactMap { info in
      guard let id = info[kCGWindowNumber] as? CGWindowID,
        let bounds = info[kCGWindowBounds] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: bounds)
      else { return nil }
      return Window(
        id: id, layer: info[kCGWindowLayer] as? Int ?? 0,
        alpha: info[kCGWindowAlpha] as? Double ?? 1, frame: frame)
    }
  }
}

/// Scrolls the real page and watches for anything the person does. Needs Accessibility.
@MainActor final class ShotScrollScreen: ShotScrollStage {
  let scale: CGFloat
  private let capture: () async throws -> CGImage
  private let stopped: () -> Bool
  private let turnedOff: () -> Bool
  let region: NSRect
  private let own: Set<CGWindowID>
  /// Sweetmac's bar, when it has to sit on top of the region.
  private let bar: NSRect
  private let target: ShotScrollTarget?
  private let source = CGEventSource(stateID: .privateState)
  private var monitor: Any?
  private var input: ShotScrollInterruption?
  private var app: pid_t?
  private var over: TimeInterval?

  private static let stamp: Int64 = 0x5357_5343

  init(
    region: NSRect, bar: NSRect, own: Set<CGWindowID>, scale: CGFloat,
    capture: @escaping () async throws -> CGImage, stopped: @escaping () -> Bool,
    turnedOff: @escaping () -> Bool
  ) {
    self.region = region
    self.bar = bar
    self.own = own
    self.scale = scale
    self.capture = capture
    self.stopped = stopped
    self.turnedOff = turnedOff
    target = ShotScrollTarget(
      region: Self.flip(region), windows: ShotScrollTarget.onScreen(), own: own)
    source?.userData = Self.stamp
    // Otherwise the person's own mouse would freeze for a moment after each event.
    source?.localEventsSuppressionInterval = 0
  }

  var hasTarget: Bool { target != nil }

  // MARK: Watching

  /// True once the pointer has rested over the page, so a scroll doesn't start as it passes by.
  func pointerIsReady() -> Bool {
    let pointer = NSEvent.mouseLocation
    guard NSEvent.pressedMouseButtons == 0, isOverRegion(pointer), reachesTarget(pointer) else {
      over = nil
      return false
    }
    let since = over ?? now
    over = since
    return now - since >= 0.35
  }

  func begin() {
    input = nil
    over = nil
    app = NSWorkspace.shared.frontmostApplication?.processIdentifier
    guard monitor == nil else { return }
    // Clicks on Sweetmac's own bar don't arrive here.
    monitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
    ) { [weak self] event in
      MainActor.assumeIsolated { self?.noticed(event) }
    }
  }

  func end() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }

  private func noticed(_ event: NSEvent) {
    switch event.type {
    case .scrollWheel:
      // Glide left over from a scroll that began earlier is not a new one.
      guard event.momentumPhase.isEmpty, !Self.isOwn(event.cgEvent) else { return }
      input = .scrolled
    case .keyDown: input = .typed
    default: input = .clicked
    }
  }

  static func isOwn(_ event: CGEvent?) -> Bool {
    guard let event else { return false }
    return event.getIntegerValueField(.eventSourceUserData) == stamp
      || event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid())
  }

  func interruption() -> ShotScrollInterruption? {
    if stopped() { return .stopped }
    if turnedOff() { return .turnedOff }
    if let input { return input }
    if appChanged { return .appChanged }
    if !isOverRegion(NSEvent.mouseLocation) { return .pointerLeft }
    return nil
  }

  /// Compared with when scrolling last began.
  var appChanged: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier != app }

  private func isOverRegion(_ point: NSPoint) -> Bool {
    region.contains(point) && !bar.contains(point)
  }

  private func reachesTarget(_ point: NSPoint) -> Bool {
    let pointer = Self.flip(NSRect(origin: point, size: .zero)).origin
    return target?.isHit(at: pointer, windows: ShotScrollTarget.onScreen(), own: own) ?? false
  }

  /// AppKit measures up from the bottom of the main display, Core Graphics down from its top.
  static func flip(_ rect: NSRect) -> CGRect {
    let height = NSScreen.screens.first?.frame.height ?? 0
    return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
  }

  // MARK: Acting

  var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
  func wait(_ seconds: TimeInterval) async { try? await Task.sleep(for: .seconds(seconds)) }
  func frame() async throws -> CGImage { try await capture() }

  func scroll(by points: Int) {
    guard interruption() == nil else { return }
    let pointer = NSEvent.mouseLocation
    guard isOverRegion(pointer), reachesTarget(pointer) else {
      input = .covered
      return
    }
    guard let event = Self.event(points, source: source) else { return }
    event.location = Self.flip(NSRect(origin: pointer, size: .zero)).origin
    event.post(tap: .cghidEventTap)
  }

  /// A scroll at the pointer, with no keys held, in pixels.
  static func event(_ points: Int, source: CGEventSource?) -> CGEvent? {
    let event = CGEvent(
      scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: Int32(-points),
      wheel2: 0, wheel3: 0)
    event?.flags = []
    event?.setIntegerValueField(.eventSourceUserData, value: stamp)
    return event
  }
}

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
}

@MainActor final class NotchController: ObservableObject {
  static let shared = NotchController()

  let media = NotchMedia()
  private let defaults: UserDefaults

  @Published private(set) var expanded = false
  @Published private(set) var flash: NotchFlash?
  @Published private(set) var timerText: String?
  @Published private(set) var events: [NotchEvent] = []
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
  private var hover: DispatchWorkItem?
  private var shrink: DispatchWorkItem?
  private var swipe: CGFloat = 0
  private var swiped = false

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    showVolume = defaults.object(forKey: "notchVolume") as? Bool ?? true
    replaceVolume = defaults.bool(forKey: "notchReplaceVolume")
    showPower = defaults.object(forKey: "notchPower") as? Bool ?? true
    showCalendar = defaults.bool(forKey: "notchCalendar")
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
      media.stop()
      volume.stop()
      keys.stop()
      power.stop()
      if let screens { NotificationCenter.default.removeObserver(screens) }
      screens = nil
      if let scrolls { NSEvent.removeMonitor(scrolls) }
      scrolls = nil
      expiry?.cancel()
      hover?.cancel()
      expanded = false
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
    scrolls = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
      MainActor.assumeIsolated {
        guard let self, event.window === self.panel else { return }
        self.scroll(event)
      }
      return event
    }
    makePanel()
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
    let seconds: Double = if case .power = flash { 3 } else { 1.4 }
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
  }

  // MARK: Calendar

  func setCalendar(_ on: Bool) {
    calendarProblem = nil
    guard on else {
      showCalendar = false
      defaults.set(false, forKey: "notchCalendar")
      events = []
      return
    }
    Task {
      let allowed = await calendar.requestAccess()
      showCalendar = allowed
      defaults.set(allowed, forKey: "notchCalendar")
      if !allowed { calendarProblem = "Allow Sweetmac in System Settings → Privacy & Security → Calendars." }
    }
  }

  // MARK: Opening and closing

  func hovering(_ inside: Bool) {
    hover?.cancel()
    // A short pause, so passing the pointer along the menu bar doesn't open it.
    let work = DispatchWorkItem { [weak self] in self?.setExpanded(inside) }
    hover = work
    DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? 0.18 : 0.3), execute: work)
  }

  func setExpanded(_ open: Bool) {
    guard open != expanded else { return }
    if open {
      events = showCalendar ? calendar.upcoming() : []
      NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
    expanded = open
    layout()
  }

  private func scroll(_ event: NSEvent) {
    if event.phase == .began {
      swipe = 0
      swiped = false
    }
    swipe += event.scrollingDeltaX
    guard expanded, !swiped, abs(swipe) > 60 else { return }
    swiped = true
    // Follows the fingers, whichever way scrolling is set.
    let left = (swipe < 0) == event.isDirectionInvertedFromDevice
    if left { media.next() } else { media.previous() }
  }

  // MARK: Window

  var size: CGSize {
    if expanded {
      return CGSize(width: 440, height: metrics.height + 96 + CGFloat(events.count) * 20)
    }
    let wing: CGFloat =
      if case .volume = flash { 92 } else if flash != nil { 92 }
      else if timerText != nil { 62 }
      else if media.track?.playing == true { 40 }
      else { 0 }
    return CGSize(width: metrics.width + wing * 2, height: metrics.height)
  }

  /// Nothing to show and no notch to sit behind.
  private var hidden: Bool {
    !metrics.physical && !expanded && flash == nil && timerText == nil && media.track?.playing != true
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
    let host = FirstClickHostingView(rootView: NotchView(controller: self, media: media))
    host.sizingOptions = []
    // The shape belongs in the area beside the notch that views normally keep clear of.
    host.safeAreaRegions = []
    panel.contentView = host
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
    let target = size
    let current = panel.frame.size
    let roomy = CGSize(width: max(target.width, current.width), height: max(target.height, current.height))
    let place = { [weak panel] (size: CGSize) in
      panel?.setFrame(
        NSRect(
          x: (screen.frame.midX - size.width / 2).rounded(), y: screen.frame.maxY - size.height,
          width: size.width, height: size.height), display: true)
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

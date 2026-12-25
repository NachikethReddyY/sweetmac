import Combine
import IOKit.ps
import SwiftUI

/// Follows the battery. While nothing is on screen it only listens for macOS’s own notices; it reads
/// every two seconds only while the panel or page can be seen.
@MainActor final class BatteryController: NSObject, ObservableObject {
  static let shared = BatteryController()

  private let defaults: UserDefaults
  private let read: () -> BatteryReading?
  private let readLimit: () async -> Int?

  @Published private(set) var reading: BatteryReading?
  @Published private(set) var history: BatteryHistory
  @Published var rules: BatteryRules {
    didSet { if rules != oldValue { defaults.set(try? JSONEncoder().encode(rules), forKey: "batteryRules") } }
  }
  @Published var showsInMenuBar: Bool {
    didSet {
      defaults.set(showsInMenuBar, forKey: "batteryMenuBar")
      updateItem()
    }
  }
  @Published var showsPercent: Bool {
    didSet {
      defaults.set(showsPercent, forKey: "batteryPercent")
      updateItem()
    }
  }

  private var enabled = false
  private var watch = BatteryWatch()
  private var macLimit: Int?
  private var limitRead = Date.distantPast
  private var notices: CFRunLoopSource?
  private var lowPower: NSObjectProtocol?
  private var clock: Timer?
  private var fullTimer: Timer?
  /// The places the battery can be seen right now.
  private var viewers: Set<String> = []
  private var item: NSStatusItem?
  private var shownItem = ""
  private let banner = BatteryBanner()
  private lazy var panel = BatteryPanel(controller: self)
  private var observation: AnyCancellable?

  init(
    defaults: UserDefaults = .standard, history: BatteryHistory = BatteryHistory(),
    read: @escaping () -> BatteryReading? = BatteryReading.read,
    readLimit: @escaping () async -> Int? = MacChargeLimit.read
  ) {
    self.defaults = defaults
    self.history = history
    self.read = read
    self.readLimit = readLimit
    rules = defaults.data(forKey: "batteryRules").flatMap { try? JSONDecoder().decode(BatteryRules.self, from: $0) }
      ?? BatteryRules()
    showsInMenuBar = defaults.object(forKey: "batteryMenuBar") as? Bool ?? true
    showsPercent = defaults.object(forKey: "batteryPercent") as? Bool ?? true
  }

  func observe() {
    observation = UtilityStore.shared.$installations
      .map { $0["battery"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] on in MainActor.assumeIsolated { self?.setEnabled(on) } }
  }

  func setEnabled(_ on: Bool) {
    guard on != enabled else { return }
    enabled = on
    if on {
      listen()
      refresh()
    } else {
      panel.close()
      banner.dismiss()
      stopListening()
      setVisible(false, "panel")
      fullTimer?.invalidate()
      fullTimer = nil
      watch = BatteryWatch()
    }
    updateItem()
  }

  private func listen() {
    // Macs without a battery have nothing to say.
    guard read() != nil else { return }
    let context = Unmanaged.passUnretained(self).toOpaque()
    if let source = IOPSNotificationCreateRunLoopSource(
      { context in
        guard let context else { return }
        let battery = Unmanaged<BatteryController>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { battery.refresh() }
      }, context)?.takeRetainedValue()
    {
      CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
      notices = source
    }
    lowPower = NotificationCenter.default.addObserver(
      forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
  }

  private func stopListening() {
    if let notices { CFRunLoopRemoveSource(CFRunLoopGetMain(), notices, .commonModes) }
    notices = nil
    lowPower.map(NotificationCenter.default.removeObserver)
    lowPower = nil
  }

  // MARK: Reading

  /// Called by whatever shows the battery, as it appears and goes.
  func setVisible(_ visible: Bool, _ viewer: String) {
    guard viewers.contains(viewer) != visible else { return }
    if visible { viewers.insert(viewer) } else { viewers.remove(viewer) }
    if viewers.isEmpty {
      clock?.invalidate()
      clock = nil
    } else if clock == nil {
      let clock = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
      clock.tolerance = 0.5
      RunLoop.main.add(clock, forMode: .common)
      self.clock = clock
      limitRead = .distantPast
      refresh()
    }
  }

  var isSampling: Bool { clock != nil }

  func refresh(now: Date = Date()) {
    guard let next = read()?.limited(to: macLimit) else {
      if reading != nil {
        reading = nil
        panel.close()
        fullTimer?.invalidate()
        fullTimer = nil
        watch = BatteryWatch()
        updateItem()
      }
      return
    }
    // The limit matters while plugged in, or while someone is looking.
    let changed = next.pluggedIn != reading?.pluggedIn || next.charging != reading?.charging
    if (changed && next.pluggedIn) || (!viewers.isEmpty && now.timeIntervalSince(limitRead) >= 30) {
      limitRead = now
      Task { [weak self, readLimit] in
        let limit = await readLimit()
        guard let self, limit != self.macLimit else { return }
        self.macLimit = limit
        self.refresh()
      }
    }
    if next != reading { reading = next }
    guard enabled else { return }
    if history.add(next, now: now) { history.save() }
    watch.notices(next, rules: rules, now: now).last.map(banner.show)
    waitForFull(now)
    updateItem()
  }

  /// Nothing changes while a full battery sits plugged in, so one timer marks when it has been long.
  private func waitForFull(_ now: Date) {
    guard rules.warnsWhenFull, let since = watch.fullSince, now.timeIntervalSince(since) < BatteryWatch.long else {
      fullTimer?.invalidate()
      fullTimer = nil
      return
    }
    guard fullTimer == nil else { return }
    let timer = Timer(fire: since.addingTimeInterval(BatteryWatch.long + 1), interval: 0, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.fullTimer = nil
        self?.refresh()
      }
    }
    timer.tolerance = 60
    RunLoop.main.add(timer, forMode: .common)
    fullTimer = timer
  }

  // MARK: The menu bar

  private func updateItem() {
    guard enabled, showsInMenuBar, let reading else {
      if let item { NSStatusBar.system.removeStatusItem(item) }
      item = nil
      shownItem = ""
      return
    }
    if item == nil {
      let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
      item.autosaveName = "SweetmacBattery"
      item.button?.target = self
      item.button?.action = #selector(clicked)
      item.button?.imagePosition = .imageTrailing
      self.item = item
    }
    let title = BatteryStory.title(reading)
    // Drawing it is the costly part, so only when it would look different.
    let next = "\(reading.percent) \(showsPercent) \(reading.pluggedIn) \(title)"
    guard next != shownItem else { return }
    shownItem = next
    item?.button?.title = showsPercent ? "\(reading.percent)%" : ""
    item?.button?.image = Self.icon(reading)
    item?.button?.toolTip = title
    item?.button?.setAccessibilityLabel("Battery, \(reading.percent)%, \(title)")
  }

  /// A battery filled to the percent, with a plug beside it on the adapter.
  static func icon(_ reading: BatteryReading) -> NSImage {
    let image = NSImage(size: NSSize(width: 27, height: 14), flipped: false) { _ in
      NSColor.black.setStroke()
      NSColor.black.setFill()
      let body = NSBezierPath(roundedRect: NSRect(x: 1, y: 1.5, width: 21, height: 11), xRadius: 3.4, yRadius: 3.4)
      body.lineWidth = 1.1
      body.stroke()
      NSBezierPath(roundedRect: NSRect(x: 23.4, y: 5, width: 1.7, height: 4), xRadius: 0.8, yRadius: 0.8).fill()
      let inside = NSRect(x: 2.8, y: 3.3, width: 17.4, height: 7.4)
      NSGraphicsContext.saveGraphicsState()
      NSBezierPath(roundedRect: inside, xRadius: 1.9, yRadius: 1.9).addClip()
      NSRect(x: inside.minX, y: inside.minY, width: max(1.5, inside.width * CGFloat(reading.percent) / 100), height: inside.height).fill()
      NSGraphicsContext.restoreGraphicsState()
      let mark = reading.charging ? "bolt.fill" : reading.pluggedIn ? "powerplug.fill" : nil
      if let mark, let glyph = NSImage(systemSymbolName: mark, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 9, weight: .black))
      {
        // Cut out of the fill with a little room around it, so it reads at any level.
        let spot = NSRect(x: 11.5 - glyph.size.width / 2, y: 7 - glyph.size.height / 2, width: glyph.size.width, height: glyph.size.height)
        for (x, y) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
          glyph.draw(in: spot.offsetBy(dx: CGFloat(x), dy: CGFloat(y)), from: .zero, operation: .destinationOut, fraction: 1)
        }
        glyph.draw(in: spot)
      }
      return true
    }
    image.isTemplate = true
    return image
  }

  @objc private func clicked() { togglePanel() }

  /// The panel hangs from the menu bar item. Without one the page does the same job.
  func togglePanel() {
    if let button = item?.button { panel.toggle(from: button) } else { openPage() }
  }

  func openPage() {
    panel.close()
    NotificationCenter.default.post(name: .openPage, object: SuitePage.battery)
  }

  /// Battery in System Settings, where macOS keeps its charge limit.
  func openSystemSettings() {
    panel.close()
    if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") { NSWorkspace.shared.open(url) }
  }
}

/// The panel under the menu bar item. It never activates Sweetmac, and is thrown away when closed.
@MainActor final class BatteryPanel {
  private unowned let controller: BatteryController
  private var panel: Panel?
  private var monitors: [Any] = []
  private var switching: NSObjectProtocol?

  init(controller: BatteryController) { self.controller = controller }

  func toggle(from button: NSStatusBarButton) {
    if panel != nil { return close() }
    guard let item = button.window else { return }
    let top = CGPoint(x: item.frame.midX, y: item.frame.minY - 4)
    let screen = (item.screen ?? NSScreen.main)?.visibleFrame ?? item.frame
    controller.setVisible(true, "panel")

    let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    let place: (CGSize) -> Void = { [weak panel] size in
      guard let panel, size.width > 0, size.height > 0 else { return }
      let x = min(max(top.x - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)
      panel.setFrame(NSRect(x: x.rounded(), y: top.y - size.height, width: size.width, height: size.height), display: true)
      panel.invalidateShadow()
    }
    let host = FirstClickHostingView(rootView: BatteryPanelView(battery: controller, resize: place))
    let size = host.fittingSize
    host.sizingOptions = []
    panel.contentView = host
    self.panel = panel
    place(size)
    panel.makeKeyAndOrderFront(nil)

    let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
    monitors = [
      NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in MainActor.assumeIsolated { self?.close() } },
      NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
        MainActor.assumeIsolated {
          // The menu bar item closes the panel through its own action.
          if let self, event.window !== self.panel, event.window !== item { self.close() }
        }
        return event
      },
      NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard event.keyCode == 53 else { return event }
        return MainActor.assumeIsolated {
          guard let self, event.window === self.panel else { return event }
          self.close()
          return nil
        }
      },
    ].compactMap { $0 }
    switching = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
  }

  func close() {
    guard panel != nil else { return }
    monitors.forEach(NSEvent.removeMonitor)
    monitors = []
    switching.map(NSWorkspace.shared.notificationCenter.removeObserver)
    switching = nil
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
    controller.setVisible(false, "panel")
  }
}

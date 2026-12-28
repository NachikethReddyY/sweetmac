import ApplicationServices
import Combine
import SwiftUI

enum DockGeometry {
  /// The height the shelves' contents are drawn for. Other heights scale them.
  static let designHeight: CGFloat = 64
  /// How far the Dock's glass floats above the bottom edge, whatever its size.
  static let inset: CGFloat = 5

  /// As tall as the Dock: measured when possible, otherwise from the room the screen keeps for
  /// it, and from its icon size while it is hidden.
  static func height(dock: CGFloat?, reserved: CGFloat, tileSize: CGFloat) -> CGFloat {
    let height = dock ?? (reserved > 30 ? reserved - 6 : tileSize + 14)
    return min(180, max(28, height)).rounded()
  }

  static func cornerRadius(height: CGFloat) -> CGFloat { (height * 0.34).rounded() }

  /// Panels hug the two ends of a bottom Dock, giving way as it grows. `dock` is its left and
  /// right edges; nil means it is on a side, and the panels sit in the bottom corners.
  static func frames(
    screen: CGRect, visible: CGRect, dock: ClosedRange<CGFloat>?, gap: CGFloat, height: CGFloat,
    wanted: [DockSide: CGFloat] = [:]
  ) -> [DockSide: CGRect] {
    let scale = height / designHeight
    let margin: CGFloat = 8
    var frames: [DockSide: CGRect] = [:]
    func add(_ side: DockSide, _ room: CGFloat, _ x: (CGFloat) -> CGFloat) {
      // A small Dock leaves plenty of room, so take what the contents ask for.
      let usual = max(560, 640 * scale, (wanted[side] ?? 0) * scale)
      let width = min(room, dock == nil ? 360 * scale : usual).rounded(.down)
      // Below this there is nothing worth showing.
      guard width >= 56 * scale else { return }
      frames[side] = CGRect(x: x(width).rounded(), y: screen.minY + inset, width: width, height: height)
    }
    if let dock {
      add(.left, dock.lowerBound - gap - screen.minX - margin) { dock.lowerBound - gap - $0 }
      add(.right, screen.maxX - margin - dock.upperBound - gap) { _ in dock.upperBound + gap }
    } else {
      let room = visible.width / 2 - margin * 1.5
      add(.left, room) { _ in visible.minX + margin }
      add(.right, room) { visible.maxX - margin - $0 }
    }
    return frames
  }

  /// Full screen windows fill the width down to the bottom edge, stopping at most short of the
  /// notch. A zoomed window stops above the Dock. Both rects use the same coordinates, y down.
  static func covers(_ window: CGRect, screen: CGRect) -> Bool {
    window.minX <= screen.minX + 1 && window.maxX >= screen.maxX - 1
      && window.maxY >= screen.maxY - 1 && window.height >= screen.height * 0.9
  }

  /// A hidden Dock comes back when the pointer hits the bottom edge, and stays while it is over it.
  static func revealed(pointer: CGPoint, screen: CGRect, shelfHeight: CGFloat, showing: Bool) -> Bool {
    guard pointer.x >= screen.minX, pointer.x <= screen.maxX, pointer.y >= screen.minY - 1 else { return false }
    return pointer.y <= screen.minY + (showing ? shelfHeight + 14 : 2)
  }

  /// How much of the Dock has slid onto the screen, from 0 to 1. `dock` and `screenBottom` count
  /// down from the top of the primary screen.
  static func shown(dock: CGRect, screenBottom: CGFloat) -> CGFloat {
    guard dock.height > 0 else { return 0 }
    // At rest the Dock stops a few points short of the edge.
    let share = (screenBottom - dock.minY) / dock.height
    return share >= 0.98 ? 1 : share <= 0.02 ? 0 : share
  }

  /// Estimate from the Dock's preferences, for when Accessibility access is off.
  static func estimatedWidth(tiles: Int, tileSize: CGFloat) -> CGFloat {
    CGFloat(tiles) * (tileSize + 6) + 40
  }
}

private enum DockMetrics {
  private static let preferences = "com.apple.dock" as CFString
  private static func value(_ key: String) -> Any? {
    CFPreferencesCopyAppValue(key as CFString, preferences)
  }

  static var autohides: Bool {
    CFPreferencesAppSynchronize(preferences)
    return value("autohide") as? Bool ?? false
  }

  static var magnifies: Bool { value("magnification") as? Bool ?? false }
  static var largeSize: CGFloat { (value("largesize") as? NSNumber)?.doubleValue ?? 128 }

  static var tileSize: CGFloat { (value("tilesize") as? NSNumber)?.doubleValue ?? 64 }

  static var atBottom: Bool { (value("orientation") as? String ?? "bottom") == "bottom" }

  /// The Dock's left and right edges, magnification included when Accessibility is allowed, and
  /// its frame as measured, which is nil when they are only estimated.
  @MainActor static func read(on screen: CGRect) -> (span: ClosedRange<CGFloat>, frame: CGRect?) {
    if let frame = measured() { return (frame.minX...frame.maxX, frame) }
    let width = estimated()
    return ((screen.midX - width / 2)...(screen.midX + width / 2), nil)
  }

  /// Kept between readings, which come many times a second while the Dock is magnified.
  @MainActor private static var list: AXUIElement?

  @MainActor private static func measured() -> CGRect? {
    if let list, let frame = frame(of: list) { return frame }
    list = nil
    guard AXIsProcessTrusted(),
      let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
    else { return nil }
    let app = AXUIElementCreateApplication(dock.processIdentifier)
    AXUIElementSetMessagingTimeout(app, 0.1)
    var children: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &children) == .success,
      let found = (children as? [AXUIElement])?.first
    else { return nil }
    list = found
    return frame(of: found)
  }

  private static func frame(of list: AXUIElement) -> CGRect? {
    func value(_ name: String) -> AXValue? {
      var value: CFTypeRef?
      guard AXUIElementCopyAttributeValue(list, name as CFString, &value) == .success,
        let value, CFGetTypeID(value) == AXValueGetTypeID()
      else { return nil }
      return (value as! AXValue)
    }
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard let position = value(kAXPositionAttribute), AXValueGetValue(position, .cgPoint, &origin),
      let extent = value(kAXSizeAttribute), AXValueGetValue(extent, .cgSize, &size), size.width > size.height
    else { return nil }
    return CGRect(origin: origin, size: size)
  }

  @MainActor private static func estimated() -> CGFloat {
    CFPreferencesAppSynchronize(preferences)
    let pinned = value("persistent-apps") as? [[String: Any]] ?? []
    let others = value("persistent-others") as? [Any] ?? []
    let ids = Set(pinned.compactMap { ($0["tile-data"] as? [String: Any])?["bundle-identifier"] as? String })
    var extra = Set(NSWorkspace.shared.runningApplications
      .filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier))
    if value("show-recents") as? Bool ?? true {
      for tile in value("recent-apps") as? [[String: Any]] ?? [] {
        if let id = (tile["tile-data"] as? [String: Any])?["bundle-identifier"] as? String { extra.insert(id) }
      }
    }
    extra.subtract(ids.union(["com.apple.finder"]))
    let size = tileSize
    // Finder and Trash are always there.
    return DockGeometry.estimatedWidth(tiles: pinned.count + others.count + extra.count + 2, tileSize: size)
  }
}

/// Looks for another app's window over the whole screen. Window bounds need no permission.
private func isCovered(_ screen: NSScreen) -> Bool {
  guard let primary = NSScreen.screens.first,
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]]
  else { return false }
  // Window bounds count down from the top of the primary screen.
  var area = screen.frame
  area.origin.y = primary.frame.maxY - screen.frame.maxY
  let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
  return windows.contains { window in
    guard let layer = window[kCGWindowLayer as String] as? Int, (0..<dockLevel).contains(layer),
      window[kCGWindowOwnerPID as String] as? pid_t != ProcessInfo.processInfo.processIdentifier,
      !["Dock", "WindowManager"].contains(window[kCGWindowOwnerName as String] as? String ?? ""),
      window[kCGWindowAlpha as String] as? Double ?? 1 > 0,
      let dictionary = window[kCGWindowBounds as String] as? NSDictionary,
      let bounds = CGRect(dictionaryRepresentation: dictionary)
    else { return false }
    return DockGeometry.covers(bounds, screen: area)
  }
}

/// The shelves never take focus, and macOS washes out glass in unfocused windows. The Dock's
/// never does, so these answer AppKit's undocumented questions the same way. If a macOS update
/// stops asking them, the shelves only go back to the paler glass.
final class DockPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
  @objc(_hasActiveAppearance) func hasActiveAppearanceForGlass() -> Bool { true }
  @objc(_hasKeyAppearance) func hasKeyAppearanceForGlass() -> Bool { true }
}

/// Owns the two panels beside the Dock while the utility is on.
@MainActor final class DockShelfController {
  static let shared = DockShelfController()
  private let store = DockShelfStore.shared
  private var panels: [DockSide: DockPanel] = [:]
  private var observers: Set<AnyCancellable> = []
  private var layout: Set<AnyCancellable> = []
  private var timer: Timer?
  /// The Dock is auto-hidden or a full screen window covers it, so the shelves wait for the pointer.
  private var hidden = false
  private var revealed = false
  private var screen = CGRect.zero
  private var shelfHeight: CGFloat = 64
  private var pointerMonitors: [Any] = []
  /// Runs while the pointer is at the Dock, so the shelves move with its magnification.
  private var tracking: Timer?
  private var stillTicks = 0
  private var span: ClosedRange<CGFloat>?
  /// The Dock's height as last measured, and how many readings in a row have failed since.
  private var measuredHeight: CGFloat?
  private var misses = 0
  /// How much of the Dock is on screen, when it can be measured.
  private var shown: CGFloat?
  /// Set once the Dock has been measured off the screen, which shows the readings follow it as it
  /// hides. Until then the pointer alone decides when a hidden shelf comes back.
  private var tracksDock = false
  private var visible = CGRect.zero
  private var atBottom = true
  private var covered = false
  /// How dark the glass is shaded, the same for every piece.
  private var shade = 0.3
  private var lightGlass = false
  private var toneSample: Task<Void, Never>?
  private var lastToneSample = Date.distantPast
  private var liveBrightness: (screen: CGDirectDisplayID, value: Double)?
  private let hovers: [DockSide: DockHover] = [.left: DockHover(), .right: DockHover()]
  /// Where each shelf's glass is. Its window reaches higher, for what is magnified.
  private var glassFrames: [DockSide: CGRect] = [:]
  /// What each shelf's glass was last laid out from.
  private var pieces: [DockSide: (sections: [DockSection], radius: CGFloat)] = [:]
  private var easing = false
  private var listening: Task<Void, Never>?
  private var detail: DockPanel?
  private var detailMonitors: [Any] = []
  var openSettings: () -> Void = {}

  func observe() {
    DockMedia.shared.$audible.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        MainActor.assumeIsolated {
          // The sections ease to their new places as the player arrives or leaves.
          self?.easing = true
          self?.place()
          self?.easing = false
        }
      }
      .store(in: &observers)
    // Likewise when activities come and go, or the shelf's files change.
    DockActivities.shared.$items.map(\.count).removeDuplicates().dropFirst()
      .merge(with: store.$files.map(\.count).removeDuplicates().dropFirst())
      .merge(with: DockStack.shared.$pages.map { $0.isEmpty ? 0 : 1 }.removeDuplicates().dropFirst())
      .merge(with: DesktopController.shared.objectWillChange.receive(on: DispatchQueue.main)
        .map { _ in Int(DesktopsWidget.width(zoom: 1)) }.removeDuplicates())
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        MainActor.assumeIsolated {
          self?.easing = true
          self?.place()
          self?.easing = false
        }
      }
      .store(in: &observers)
    UtilityStore.shared.$installations
      .map { $0["dockshelf"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] on in self?.setActive(on) }
      .store(in: &observers)
  }

  /// The wallpaper's brightness under the pieces, when it was last looked at.
  private var toned: (areas: [CGRect], at: Date, brightness: Double)?

  private func setActive(_ on: Bool) {
    timer?.invalidate()
    timer = nil
    listening?.cancel()
    listening = nil
    toneSample?.cancel()
    toneSample = nil
    lastToneSample = .distantPast
    liveBrightness = nil
    DesktopController.shared.stop()
    DesktopShortcuts.shared.update(desktops: false, tiling: false)
    ShelfAlerts.shared.update(active: false)
    closeDetail()
    DockSourcePanel.close()
    DockPeek.shared.stop()
    DockPlayerController.shared.follow(nil)
    stopTracking()
    layout = []
    pointerMonitors.forEach(NSEvent.removeMonitor)
    pointerMonitors = []
    revealed = false
    panels.values.forEach {
      $0.orderOut(nil)
      $0.contentView = nil
    }
    panels = [:]
    guard on else { return }
    store.arrange()
    store.addExtras()
    store.addDesktops()
    store.dropActions()
    store.movePlayer()
    store.swapSides()
    store.addStack()
    store.standPlayerOnDock()
    DockPeek.shared.start()
    // The player is hidden until something plays, so it can't be the one to look.
    // Nor can the activities.
    listening = Task { [weak self] in
      var seconds = 0
      while !Task.isCancelled {
        // Nobody can see the shelf.
        if ScreenLock.shared.locked {
          try? await Task.sleep(for: .seconds(1))
          continue
        }
        if let config = self?.store.config, config.hasPlayer || config.showsDockPlayer, seconds.isMultiple(of: 2) { DockMedia.shared.refresh() }
        if seconds.isMultiple(of: 2) { DockHistory.shared.sample() }
        if self?.store.config.hasActivities == true { DockActivities.shared.refresh() }
        if let config = self?.store.config, config.hasStack {
          DockStack.shared.refresh(priority: config.cards, off: config.off)
        }
        // Taking the widget off the shelf turns desktops and tiling off.
        if self?.store.config.hasDesktops == true {
          DesktopController.shared.tick()
          WindowTiler.shared.tick()
          DesktopShortcuts.shared.update(desktops: true, tiling: WindowTiler.shared.on)
          ShelfAlerts.shared.update(active: DesktopController.shared.store.desktops.contains { $0.alerts == true })
        } else {
          DesktopController.shared.stop()
          DesktopShortcuts.shared.update(desktops: false, tiling: false)
          ShelfAlerts.shared.update(active: false)
          if WindowTiler.shared.on { WindowTiler.shared.toggle() }
        }
        seconds += 1
        try? await Task.sleep(for: .seconds(1))
      }
    }
    for side in DockSide.allCases {
      let panel = DockPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
      panel.isOpaque = false
      panel.backgroundColor = .clear
      // The Dock's own level. Any lower and Mission Control's backdrop covers the shelves.
      panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
      panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
      panel.hidesOnDeactivate = false
      panel.isReleasedWhenClosed = false
      // The shelves slide with the Dock, so they mustn't also fade on their own.
      panel.animationBehavior = .none
      let host = FirstClickHostingView(
        rootView: DockShelfView(side: side, store: store, hover: hovers[side]!) {
          [weak self] in self?.openSettings()
        })
      host.sizingOptions = []
      let content = NSView()
      host.autoresizingMask = [.width, .height]
      content.addSubview(host)
      panel.contentView = content
      panels[side] = panel
    }
    // The Dock has no notification for a change of width or screen, so look again now and then.
    NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
      .sink { [weak self] _ in
        MainActor.assumeIsolated {
          self?.tracksDock = false
          // Each Space can have its own wallpaper.
          self?.toned = nil
          self?.toneSample?.cancel()
          self?.toneSample = nil
          self?.liveBrightness = nil
          self?.lastToneSample = .distantPast
          self?.place()
        }
      }
      .store(in: &layout)
    timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { if !ScreenLock.shared.locked { self?.place() } }
    }
    timer?.tolerance = 0.1
    // Delivered after the change, so the new layout is in place.
    store.$config.dropFirst().receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.place() }
      .store(in: &layout)
    // Dragging counts too, so a file can be dropped on a hidden shelf.
    let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
    pointerMonitors = [
      NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] _ in
        MainActor.assumeIsolated { self?.pointerMoved() }
      },
      NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] event in
        MainActor.assumeIsolated { self?.pointerMoved() }
        return event
      },
    ].compactMap { $0 }
    place()
  }

  /// The top of the shelf under a point, for something to appear above it.
  func frame(_ side: DockSide) -> CGRect? { glassFrames[side] }

  func top(at point: CGPoint) -> CGFloat? {
    glassFrames.values.first { $0.minX...$0.maxX ~= point.x }?.maxY
  }

  /// Opens above the shelf where it was clicked, and closes on a click anywhere else.
  func showDetail(_ tab: DockTab) {
    closeDetail()
    let pointer = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main,
      let shelf = panels.values.first(where: { $0.frame.insetBy(dx: -2, dy: -6).contains(pointer) })
        ?? panels[.right]
    else { return }
    let panel = DockPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    let host = FirstClickHostingView(rootView: DockDetail(tab: tab) { [weak self] in self?.closeDetail() })
    let size = host.fittingSize
    host.sizingOptions = []
    panel.contentView = host
    let visible = screen.visibleFrame
    let x = min(max(pointer.x - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
    panel.setFrame(NSRect(x: x, y: shelf.frame.minY + shelfHeight + 8, width: size.width, height: size.height), display: true)
    panel.makeKeyAndOrderFront(nil)
    detail = panel
    let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
    detailMonitors = [
      NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
        MainActor.assumeIsolated { self?.closeDetail() }
      },
      NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
        MainActor.assumeIsolated {
          guard let self else { return event }
          if event.type == .keyDown {
            guard event.keyCode == 53, event.window === self.detail else { return event }
            self.closeDetail()
            return nil
          }
          // The shelves open and switch tabs themselves.
          if event.window !== self.detail, !self.panels.values.contains(where: { $0 === event.window }) {
            self.closeDetail()
          }
          return event
        }
      },
    ].compactMap { $0 }
  }

  private func closeDetail() {
    detailMonitors.forEach(NSEvent.removeMonitor)
    detailMonitors = []
    detail?.orderOut(nil)
    detail?.contentView = nil
    detail = nil
  }

  private func isRevealed() -> Bool {
    DockGeometry.revealed(
      pointer: NSEvent.mouseLocation, screen: screen, shelfHeight: shelfHeight, showing: revealed)
  }

  private func pointerMoved() {
    updateHovers()
    if hidden && !tracksDock && isRevealed() != revealed { place() }
    // Magnified icons reach well above the Dock itself. A drag may be resizing it, which takes
    // the pointer higher still.
    if NSEvent.pressedMouseButtons != 0 || NSEvent.mouseLocation.y < max(visible.minY, screen.minY + 60) + 40 {
      startTracking()
    }
  }

  /// Tells each shelf where the pointer is over it, or over what it has magnified.
  private func updateHovers() {
    let mouse = NSEvent.mouseLocation
    for (side, panel) in panels {
      guard let hover = hovers[side] else { continue }
      var x: CGFloat?
      if panel.isVisible, let glass = glassFrames[side], mouse.x >= glass.minX, mouse.x <= glass.maxX,
        mouse.y >= screen.minY - 1, mouse.y <= glass.maxY + (hover.x == nil ? 0 : hover.headroom)
      {
        x = mouse.x - panel.frame.minX
      }
      if hover.x != x { hover.x = x }
    }
  }

  private func startTracking() {
    stillTicks = 0
    guard tracking == nil else { return }
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.follow() }
    }
    // The common modes keep it running during a drag.
    RunLoop.main.add(timer, forMode: .common)
    tracking = timer
  }

  private func stopTracking() {
    tracking?.invalidate()
    tracking = nil
  }

  /// Stops once the pointer has left and the Dock has held still for half a second.
  private func follow() {
    // Moves over the shelves themselves reach no event monitor.
    updateHovers()
    let before = (span, shown, shelfHeight)
    measure()
    if (span, shown, shelfHeight) != before {
      stillTicks = 0
      reveal()
      layoutPanels()
    } else if NSEvent.mouseLocation.y > max(visible.minY, screen.minY + 60) + 40,
      !hovers.values.contains(where: { $0.x != nil })
    {
      stillTicks += 1
      if stillTicks > 30 { stopTracking() }
    }
  }

  private func measure() {
    var height: CGFloat?
    if atBottom {
      let dock = DockMetrics.read(on: screen)
      // The Dock can be too busy to answer while it is resized. Hold still rather than jump to
      // an estimate.
      if dock.frame == nil && measuredHeight != nil && misses < 30 {
        misses += 1
        return
      }
      misses = 0
      measuredHeight = dock.frame?.height
      span = dock.span
      let primary = NSScreen.screens.first?.frame.maxY ?? screen.maxY
      shown = dock.frame.map { DockGeometry.shown(dock: $0, screenBottom: primary - screen.minY) }
      if hidden && shown == 0 { tracksDock = true }
      height = DockGeometry.height(
        dock: measuredHeight, reserved: visible.minY - screen.minY, tileSize: DockMetrics.tileSize)
    } else {
      span = nil
      shown = nil
      measuredHeight = nil
    }
    shelfHeight = height ?? DockGeometry.designHeight
  }

  private func reveal() {
    revealed = hidden && (tracksDock ? (shown ?? 0) > 0 : isRevealed())
  }

  /// Looks again at everything that decides where the shelves go and whether they show.
  private func place() {
    // The Dock's screen is the one that keeps room for it.
    guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.minY - $0.frame.minY > 30 })
      ?? NSScreen.screens.first
    else { return }
    self.screen = screen.frame
    visible = screen.visibleFrame
    atBottom = DockMetrics.atBottom
    let wasCovered = covered
    covered = isCovered(screen)
    if covered != wasCovered { tracksDock = false }
    hidden = DockMetrics.autohides || covered
    let before = (span, shelfHeight)
    measure()
    // Resized from System Settings, say: follow it smoothly from here.
    if (span, shelfHeight) != before { startTracking() }
    reveal()
    layoutPanels()

    // Sample only the shelf and player strip, rather than the entire display.
    var areas: [CGRect] = []
    for side in DockSide.allCases {
      guard let shelf = glassFrames[side] else { continue }
      areas += (pieces[side]?.sections ?? []).map {
        CGRect(x: shelf.minX + $0.x, y: shelf.minY, width: $0.width, height: shelf.height)
      }
    }
    if store.config.showsDockPlayer, DockMedia.shared.audible, !hidden || revealed {
      let dock = DockPlace(screen: screen.frame, span: atBottom ? span : nil, height: shelfHeight,
        shown: hidden && tracksDock ? shown ?? 1 : 1)
      areas.append(DockPlayerGeometry.frame(DockPlayerGeometry.strip, on: dock))
    }
    // Nothing announces a new wallpaper, so it is looked at again now and then.
    if toned?.areas != areas || Date().timeIntervalSince(toned?.at ?? .distantPast) > 20 {
      toned = (areas, Date(), Wallpaper.brightest(under: areas, on: screen))
    }
    let sampled = liveBrightness.flatMap { $0.screen == screen.displayID ? $0.value : nil }
    applyTone(sampled ?? toned?.brightness ?? 0.5)
    if toneSample == nil, Date().timeIntervalSince(lastToneSample) >= 2,
      let first = areas.first, !ScreenLock.shared.locked {
      let region = areas.dropFirst().reduce(first) { $0.union($1) }.intersection(screen.frame)
      lastToneSample = .now
      toneSample = Task { [weak self] in
        let brightness = await DockTone.sample(region, on: screen)
        guard !Task.isCancelled, let self else { return }
        self.toneSample = nil
        self.liveBrightness = brightness.map { (screen.displayID, $0) }
        if let brightness, self.screen == screen.frame, !ScreenLock.shared.locked { self.applyTone(brightness) }
      }
    }
  }

  private func applyTone(_ brightness: Double) {
    let nextLight = DockTone.lightGlass(brightness: brightness, wasLight: lightGlass)
    let nextShade = nextLight ? 0.24 : DockTone.shade(brightness: brightness)
    guard nextLight != lightGlass || abs(nextShade - shade) >= 0.025 else { return }
    lightGlass = nextLight
    shade = nextShade
    for hover in hovers.values where hover.lightGlass != lightGlass { hover.lightGlass = lightGlass }
    layoutPanels()
  }

  private func layoutPanels() {
    let content = DockContent.current(store, height: shelfHeight)
    let widgets = Dictionary(
      uniqueKeysWithValues: DockSide.allCases.map {
        ($0, DockLayout.shown(
          store.config[$0], playing: DockMedia.shared.audible, active: content.activities > 0,
          cards: !DockStack.shared.pages.isEmpty))
      })
    let compact = shelfHeight < DockLayout.compactHeight
    let frames = DockGeometry.frames(
      screen: screen, visible: visible, dock: atBottom ? span : nil, gap: store.config.gap,
      height: shelfHeight,
      wanted: widgets.mapValues { DockLayout.wanted($0, content: content, compact: compact) })
    let radius = DockGeometry.cornerRadius(height: shelfHeight)
    let magnification = DockGeometry.magnification(
      on: DockMetrics.magnifies, largeSize: DockMetrics.largeSize, height: shelfHeight)
    let headroom = magnification > 1 ? (shelfHeight * (magnification - 1) + 12).rounded(.up) : 0
    for (side, panel) in panels {
      guard !hidden || revealed, var frame = frames[side], !store.config[side].isEmpty else {
        panel.orderOut(nil)
        glassFrames[side] = nil
        hovers[side]?.x = nil
        continue
      }
      // Slide in and out with the Dock.
      if hidden && tracksDock {
        frame.origin.y -= ((1 - (shown ?? 1)) * (frame.height + DockGeometry.inset)).rounded()
      }
      glassFrames[side] = frame
      if let hover = hovers[side] {
        if hover.headroom != headroom { hover.headroom = headroom }
        if hover.width != frame.width { hover.width = frame.width }
        if hover.magnification != magnification { hover.magnification = magnification }
      }
      var window = frame
      window.size.height += headroom
      if panel.frame != window { panel.setFrame(window, display: true) }
      let shown = widgets[side] ?? []
      let separate = store.config.separate ?? true
      pieces[side] = (
        DockLayout.sections(shown, size: frame.size, side: side, separate: separate, content: content),
        radius)
      layoutGlass(side, animated: easing)
      if !panel.isVisible { panel.orderFrontRegardless() }
    }
    DockPlayerController.shared.follow(
      DockPlace(
        screen: screen, span: atBottom ? span : nil, height: shelfHeight,
        shown: hidden && tracksDock ? shown ?? 1 : 1, up: !hidden || revealed, shade: shade, lightGlass: lightGlass))
  }

  /// AppKit's clear glass is the closest to the Dock's own. A piece lies under each section, below
  /// the contents, which magnified icons rise out of.
  private func layoutGlass(_ side: DockSide, animated: Bool) {
    guard #available(macOS 26, *), let content = panels[side]?.contentView, let layout = pieces[side],
      let shelf = glassFrames[side]
    else { return }
    var views = content.subviews.compactMap { $0 as? NSGlassEffectView }
    while views.count > layout.sections.count { views.removeLast().removeFromSuperview() }
    while views.count < layout.sections.count {
      let glass = NSGlassEffectView()
      glass.style = .clear
      content.addSubview(glass, positioned: .below, relativeTo: nil)
      views.append(glass)
    }
    for (glass, section) in zip(views, layout.sections) {
      let area = CGRect(x: section.x, y: 0, width: section.width, height: shelf.height)
      if glass.frame != area {
        if animated {
          NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            glass.animator().frame = area
          }
        } else {
          glass.frame = area
        }
      }
      // Clear glass needs a layer under its text to stay readable.
      let tint = NSColor(white: lightGlass ? 1 : 0, alpha: shade)
      if glass.tintColor != tint { glass.tintColor = tint }
      if glass.cornerRadius != layout.radius { glass.cornerRadius = layout.radius }
    }
  }
}

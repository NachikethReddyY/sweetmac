import ApplicationServices
import Combine
import SwiftUI

enum DockGeometry {
  /// Panels hug the two ends of a bottom Dock, giving way as it grows. `dock` is its left and
  /// right edges; nil means it is on a side, and the panels sit in the bottom corners.
  static func frames(screen: CGRect, visible: CGRect, dock: ClosedRange<CGFloat>?, gap: CGFloat)
    -> [DockSide: CGRect]
  {
    let dockHeight = visible.minY - screen.minY
    let height = dockHeight > 30 ? min(90, max(56, dockHeight - 6)) : 64
    let margin: CGFloat = 8
    var frames: [DockSide: CGRect] = [:]
    func add(_ side: DockSide, _ room: CGFloat, _ x: (CGFloat) -> CGFloat) {
      let width = min(room, dock == nil ? 360 : 640).rounded(.down)
      // Below this there is nothing worth showing.
      guard width >= 56 else { return }
      frames[side] = CGRect(x: x(width).rounded(), y: screen.minY + 4, width: width, height: height)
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

  static var atBottom: Bool { (value("orientation") as? String ?? "bottom") == "bottom" }

  /// The Dock's left and right edges, magnification included when Accessibility is allowed.
  @MainActor static func span(on screen: CGRect) -> ClosedRange<CGFloat> {
    if let span = measured() { return span }
    let width = estimated()
    return (screen.midX - width / 2)...(screen.midX + width / 2)
  }

  /// Kept between readings, which come many times a second while the Dock is magnified.
  @MainActor private static var list: AXUIElement?

  @MainActor private static func measured() -> ClosedRange<CGFloat>? {
    if let list, let span = span(of: list) { return span }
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
    return span(of: found)
  }

  private static func span(of list: AXUIElement) -> ClosedRange<CGFloat>? {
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
    return origin.x...(origin.x + size.width)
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
    let size = (value("tilesize") as? NSNumber)?.doubleValue ?? 64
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
private final class DockPanel: NSPanel {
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
  private var visible = CGRect.zero
  private var atBottom = true
  private var covered = false
  private let tones: [DockSide: DockTone] = [.left: DockTone(), .right: DockTone()]
  private var detail: DockPanel?
  private var detailMonitors: [Any] = []
  var openSettings: () -> Void = {}

  func observe() {
    UtilityStore.shared.$installations
      .map { $0["dockshelf"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] on in self?.setActive(on) }
      .store(in: &observers)
  }

  private func setActive(_ on: Bool) {
    timer?.invalidate()
    timer = nil
    closeDetail()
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
      let host = FirstClickHostingView(
        rootView: DockShelfView(side: side, store: store, tone: tones[side]!) { [weak self] in self?.openSettings() })
      host.sizingOptions = []
      if #available(macOS 26, *) {
        // AppKit's clear glass is the closest to the Dock's own.
        let glass = NSGlassEffectView()
        glass.style = .clear
        glass.cornerRadius = DockShelfView.cornerRadius
        glass.contentView = host
        panel.contentView = glass
      } else {
        panel.contentView = host
      }
      panels[side] = panel
    }
    // The Dock has no notification for a change of width or screen, so look again now and then.
    NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.place() } }
      .store(in: &layout)
    timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.place() }
    }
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
    panel.setFrame(NSRect(x: x, y: shelf.frame.maxY + 8, width: size.width, height: size.height), display: true)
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
    if hidden && isRevealed() != revealed { place() }
    // Magnified icons reach well above the Dock itself.
    if NSEvent.mouseLocation.y < max(visible.minY, screen.minY + 60) + 40 { startTracking() }
  }

  private func startTracking() {
    stillTicks = 0
    guard tracking == nil, atBottom else { return }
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

  /// Stops once the pointer has left and the Dock has held one width for half a second.
  private func follow() {
    let now = DockMetrics.span(on: screen)
    if now != span {
      span = now
      stillTicks = 0
      layoutPanels()
    } else if NSEvent.mouseLocation.y > max(visible.minY, screen.minY + 60) + 40 {
      stillTicks += 1
      if stillTicks > 30 { stopTracking() }
    }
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
    span = atBottom ? DockMetrics.span(on: screen.frame) : nil
    covered = isCovered(screen)
    let dockHeight = visible.minY - screen.frame.minY
    shelfHeight = dockHeight > 30 ? min(90, max(56, dockHeight - 6)) : 64
    hidden = DockMetrics.autohides || covered
    revealed = hidden && isRevealed()
    layoutPanels()

    for (side, panel) in panels where panel.isVisible {
      // A revealed shelf is over someone's window, where white text is the safer guess.
      let light = hidden ? true : Wallpaper.brightness(under: panel.frame, on: screen)
        .map { DockTone.needsLightText(brightness: $0) } ?? true
      if tones[side]?.dark != light { tones[side]?.dark = light }
    }
  }

  private func layoutPanels() {
    let frames = DockGeometry.frames(
      screen: screen, visible: visible, dock: atBottom ? span : nil, gap: store.config.gap)
    for (side, panel) in panels {
      guard !hidden || revealed, let frame = frames[side], !store.config[side].isEmpty else {
        panel.orderOut(nil)
        continue
      }
      if panel.frame != frame { panel.setFrame(frame, display: true) }
      if !panel.isVisible { panel.orderFrontRegardless() }
    }
  }
}

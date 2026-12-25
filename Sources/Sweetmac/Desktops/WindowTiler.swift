import ApplicationServices
import Combine
import SwiftUI

enum TilingLayout: String, CaseIterable, Identifiable {
  case split, columns, grid
  var id: Self { self }

  var title: String {
    switch self {
    case .split: "Main and Stack"
    case .columns: "Scrolling Columns"
    case .grid: "Grid"
    }
  }

  var symbol: String {
    switch self {
    case .split: "rectangle.split.2x1.fill"
    case .columns: "rectangle.split.3x1.fill"
    case .grid: "square.grid.2x2.fill"
    }
  }
}

/// The arithmetic of each layout. Rects count up from the bottom, as screens do.
enum TilingMath {
  static let gap: CGFloat = 8
  /// The first window's share of the width in Main and Stack.
  static let lead: CGFloat = 0.56

  /// The first window takes the left, the rest share the right from the top, in two columns once
  /// there are more than three.
  static func split(count: Int, in area: CGRect) -> [CGRect] {
    let space = area.insetBy(dx: gap, dy: gap)
    guard count > 1 else { return count == 1 ? [space] : [] }
    let left = ((space.width - gap) * lead).rounded(.down)
    let right = CGRect(x: space.minX + left + gap, y: space.minY, width: space.width - left - gap, height: space.height)
    return [CGRect(x: space.minX, y: space.minY, width: left, height: space.height)]
      + grid(count: count - 1, columns: count > 4 ? 2 : 1, in: right)
  }

  static func grid(count: Int, in area: CGRect) -> [CGRect] {
    grid(count: count, columns: Int(Double(count).squareRoot().rounded(.up)), in: area.insetBy(dx: gap, dy: gap))
  }

  /// Rows from the top. A window alone at the end of the last row takes the rest of it.
  private static func grid(count: Int, columns: Int, in area: CGRect) -> [CGRect] {
    guard count > 0 else { return [] }
    let columns = max(1, min(columns, count))
    let rows = (count + columns - 1) / columns
    let width = ((area.width - gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
    let height = ((area.height - gap * CGFloat(rows - 1)) / CGFloat(rows)).rounded(.down)
    return (0..<count).map { index in
      let column = index % columns, row = index / columns
      let x = area.minX + CGFloat(column) * (width + gap)
      return CGRect(
        x: x, y: area.maxY - CGFloat(row + 1) * height - CGFloat(row) * gap,
        width: index == count - 1 ? area.maxX - x : width, height: height)
    }
  }

  /// Full height columns side by side on a strip as long as they need. Each keeps its width when
  /// others come and go; the strip scrolls just far enough to show the focused one.
  static func columns(shares: [CGFloat], focus: Int, offset: CGFloat, in area: CGRect) -> (frames: [CGRect], offset: CGFloat) {
    let space = area.insetBy(dx: gap, dy: gap)
    guard !shares.isEmpty else { return ([], 0) }
    guard shares.count > 1 else { return ([space], 0) }
    // Two halves and the gap between them fill the screen exactly.
    let widths = shares.map { ((space.width + gap) * $0 - gap).rounded(.down) }
    var lefts: [CGFloat] = [], x: CGFloat = 0
    for width in widths {
      lefts.append(x)
      x += width + gap
    }
    var offset = offset
    if widths.indices.contains(focus) {
      offset = max(offset, lefts[focus] + widths[focus] - space.width)
      offset = min(offset, lefts[focus])
    }
    offset = min(max(0, offset), max(0, x - gap - space.width))
    let frames = zip(lefts, widths).map {
      CGRect(x: space.minX + $0 - offset, y: space.minY, width: $1, height: space.height)
    }
    return (frames, offset)
  }
}

/// Arranges the windows of each screen while switched on, and puts them back after.
@MainActor final class WindowTiler: ObservableObject {
  static let shared = WindowTiler()
  private static let key = "desktops.tiling"
  private static let layoutKey = "desktops.tilingLayout"
  /// Windows scrolled off keep this much on screen, which macOS insists on.
  private static let sliver: CGFloat = 40

  @Published private(set) var on = UserDefaults.standard.bool(forKey: key)
  @Published var layout =
    UserDefaults.standard.string(forKey: layoutKey).flatMap(TilingLayout.init) ?? .split
  {
    didSet {
      UserDefaults.standard.set(layout.rawValue, forKey: Self.layoutKey)
      apply()
    }
  }

  private struct Tile {
    let window: AXUIElement
    var screen: Int
    var share: CGFloat = 0.5
  }

  private var tiles: [Tile] = []
  private var originals: [(window: AXUIElement, frame: CGRect)] = []
  private var offsets: [Int: CGFloat] = [:]
  private var focused: AXUIElement?
  private var seen: [Int] = []

  func toggle() {
    if on {
      on = false
      restore()
    } else {
      guard AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
      else { return }
      on = true
      apply()
    }
    UserDefaults.standard.set(on, forKey: Self.key)
  }

  /// Arranges again only when windows come or go, so one you move by hand stays put until then.
  /// Scrolling columns also follow the focus.
  func tick() {
    guard on, AXIsProcessTrusted(), NSEvent.pressedMouseButtons == 0 else { return }
    let apps = Self.apps()
    let numbers = Self.numbers(of: apps)
    var moved = false
    if layout == .columns, let front = Self.frontWindow(), focused.map({ !CFEqual($0, front) }) ?? true {
      moved = tiles.contains { CFEqual($0.window, front) }
    }
    guard numbers != seen || moved else { return }
    seen = numbers
    arrange(apps)
  }

  private func apply() {
    guard on, AXIsProcessTrusted() else { return }
    let apps = Self.apps()
    seen = Self.numbers(of: apps)
    arrange(apps)
  }

  // MARK: Commands

  private var current: Int? {
    guard let front = Self.frontWindow() else { return nil }
    return tiles.firstIndex { CFEqual($0.window, front) }
  }

  /// The next window along on the same screen.
  private func neighbour(of index: Int, _ step: Int) -> Int? {
    let same = tiles.indices.filter { tiles[$0].screen == tiles[index].screen }
    guard let place = same.firstIndex(of: index), same.indices.contains(place + step) else { return nil }
    return same[place + step]
  }

  func focus(_ step: Int) {
    guard on, let index = current, let next = neighbour(of: index, step) else { return }
    let window = tiles[next].window
    AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    var pid: pid_t = 0
    AXUIElementGetPid(window, &pid)
    NSRunningApplication(processIdentifier: pid)?.activate()
    focused = window
    arrange(Self.apps(), focusing: window)
  }

  func move(_ step: Int) {
    guard on, let index = current, let next = neighbour(of: index, step) else { return }
    tiles.swapAt(index, next)
    arrange(Self.apps())
  }

  func widen(_ by: CGFloat) {
    guard on, layout == .columns, let index = current else { return }
    tiles[index].share = min(1, max(0.3, tiles[index].share + by))
    arrange(Self.apps())
  }

  // MARK: Arranging

  private static func apps() -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter {
      $0.activationPolicy == .regular && !$0.isHidden && $0.bundleIdentifier != Bundle.main.bundleIdentifier
    }
  }

  private static func numbers(of apps: [NSRunningApplication]) -> [Int] {
    let pids = Set(apps.map(\.processIdentifier))
    let list =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
      ?? []
    return list.compactMap { window -> Int? in
      guard window[kCGWindowLayer as String] as? Int == 0,
        let pid = window[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid)
      else { return nil }
      // Windows of other desktops are out of sight, not here to be arranged.
      guard let id = window[kCGWindowNumber as String] as? CGWindowID, !DesktopController.shared.isTucked(id)
      else { return nil }
      return Int(id)
    }.sorted()
  }

  private static func frontWindow() -> AXUIElement? {
    guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(element, 0.2)
    guard let window = WindowController.value(element, kAXFocusedWindowAttribute),
      CFGetTypeID(window) == AXUIElementGetTypeID()
    else { return nil }
    return (window as! AXUIElement)
  }

  private func arrange(_ apps: [NSRunningApplication], focusing: AXUIElement? = nil) {
    let windows = apps.flatMap(Self.windows)
    let screens = NSScreen.screens
    tiles.removeAll { tile in !windows.contains { CFEqual($0, tile.window) } || !screens.indices.contains(tile.screen) }
    let front = focusing ?? Self.frontWindow()
    for window in windows where !tiles.contains(where: { CFEqual($0.window, window) }) {
      guard let frame = WindowController.frame(of: window),
        let screen = screens.firstIndex(where: { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) })
      else { continue }
      // One back from another desktop keeps the place it first had.
      if !originals.contains(where: { CFEqual($0.window, window) }) { originals.append((window, frame)) }
      // A new window opens to the right of the one you were on.
      let after = focused.flatMap { last in tiles.firstIndex { CFEqual($0.window, last) } }
      tiles.insert(Tile(window: window, screen: screen), at: after.map { $0 + 1 } ?? tiles.endIndex)
    }
    if let front, tiles.contains(where: { CFEqual($0.window, front) }) { focused = front }

    for (screen, display) in screens.enumerated() {
      let mine = tiles.filter { $0.screen == screen }
      let area = display.visibleFrame
      let frames: [CGRect]
      switch layout {
      case .split: frames = TilingMath.split(count: mine.count, in: area)
      case .grid: frames = TilingMath.grid(count: mine.count, in: area)
      case .columns:
        let focus = mine.firstIndex { tile in focused.map { CFEqual($0, tile.window) } ?? false } ?? 0
        let strip = TilingMath.columns(
          shares: mine.map(\.share), focus: focus, offset: offsets[screen] ?? 0, in: area)
        offsets[screen] = strip.offset
        frames = strip.frames.map { frame in
          var frame = frame
          frame.origin.x = min(max(frame.minX, area.minX - frame.width + Self.sliver), area.maxX - Self.sliver)
          return frame
        }
      }
      for (tile, target) in zip(mine, frames) where WindowController.frame(of: tile.window) != target {
        WindowController.set(target, of: tile.window)
      }
    }
  }

  /// Ordinary windows that can be resized: no sheets, panels, minimised or full screen ones.
  private static func windows(of app: NSRunningApplication) -> [AXUIElement] {
    let element = AXUIElementCreateApplication(app.processIdentifier)
    // An app that has stopped responding must not stall the rest.
    AXUIElementSetMessagingTimeout(element, 0.2)
    let all = WindowController.value(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
    return all.filter { window in
      var resizable: DarwinBoolean = false
      AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &resizable)
      return resizable.boolValue
        && WindowController.value(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole
        && WindowController.value(window, kAXMinimizedAttribute) as? Bool != true
        && WindowController.value(window, "AXFullScreen") as? Bool != true
        && WindowMover.id(of: window).map(DesktopController.shared.isTucked) != true
    }
  }

  private func restore() {
    for original in originals where !DesktopController.shared.putBack(original.window, to: original.frame) {
      WindowController.set(original.frame, of: original.window)
    }
    originals = []
    tiles = []
    offsets = [:]
    focused = nil
    seen = []
  }
}

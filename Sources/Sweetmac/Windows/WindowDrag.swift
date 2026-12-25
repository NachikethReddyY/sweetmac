import ApplicationServices
import SwiftUI

/// Snapping with the pointer: drag a window to an edge or corner, or swipe on its title bar.
extension WindowController {
  /// Where a window dragged to this point should go. Screens count up from the bottom.
  nonisolated static func target(at point: CGPoint, in screen: CGRect) -> WindowAction? {
    let edge: CGFloat = 4, corner: CGFloat = 80
    let left = point.x <= screen.minX + edge, right = point.x >= screen.maxX - edge - 1
    let top = point.y >= screen.maxY - edge - 1, bottom = point.y <= screen.minY + edge
    let nearTop = point.y >= screen.maxY - corner, nearBottom = point.y <= screen.minY + corner
    let nearLeft = point.x <= screen.minX + corner, nearRight = point.x >= screen.maxX - corner
    if (left && nearTop) || (top && nearLeft) { return .topLeft }
    if (right && nearTop) || (top && nearRight) { return .topRight }
    if (left && nearBottom) || (bottom && nearLeft) { return .bottomLeft }
    if (right && nearBottom) || (bottom && nearRight) { return .bottomRight }
    if left { return .left }
    if right { return .right }
    if top { return .maximize }
    if bottom {
      let third = Int((point.x - screen.minX) / (screen.width / 3))
      return [.leftThird, .centerThird, .rightThird][min(2, max(0, third))]
    }
    return nil
  }

  /// The window under a point, and whether the point is on its title bar.
  static func window(at point: CGPoint) -> (window: AXUIElement, frame: CGRect, title: Bool)? {
    guard let main = NSScreen.screens.first else { return nil }
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.2)
    var found: AXUIElement?
    guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(main.frame.height - point.y), &found) == .success,
      let found
    else { return nil }
    let window: AXUIElement
    if let owner = value(found, kAXWindowAttribute), CFGetTypeID(owner) == AXUIElementGetTypeID() {
      window = owner as! AXUIElement
    } else if value(found, kAXRoleAttribute) as? String == kAXWindowRole {
      window = found
    } else {
      return nil
    }
    var pid: pid_t = 0
    AXUIElementGetPid(window, &pid)
    guard pid != ProcessInfo.processInfo.processIdentifier,
      value(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole, let frame = frame(of: window)
    else { return nil }
    return (window, frame, point.y >= frame.maxY - 36)
  }

  func startPointer() {
    guard pointerMonitors.isEmpty else { return }
    let watch: (NSEvent.EventTypeMask, @escaping (NSEvent) -> Void) -> Void = { [weak self] mask, handle in
      if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handle) {
        self?.pointerMonitors.append(monitor)
      }
    }
    watch(.leftMouseDown) { [weak self] _ in MainActor.assumeIsolated { self?.pressed() } }
    watch(.leftMouseDragged) { [weak self] _ in MainActor.assumeIsolated { self?.dragged() } }
    watch(.leftMouseUp) { [weak self] _ in MainActor.assumeIsolated { self?.released() } }
    watch(.scrollWheel) { [weak self] event in MainActor.assumeIsolated { self?.swiped(event) } }
  }

  func stopPointer() {
    pointerMonitors.forEach(NSEvent.removeMonitor)
    pointerMonitors = []
    drag = nil
    dropHold()
    showSnap(nil)
  }

  private func pressed() {
    drag = nil
    guard dragToSnap, let under = Self.window(at: NSEvent.mouseLocation) else { return }
    let pointer = NSEvent.mouseLocation
    // Grabbed by the title bar, clear of the edges that resize it.
    let title = pointer.y < under.frame.maxY - 6 && pointer.y > under.frame.maxY - 56
      && pointer.x > under.frame.minX + 8 && pointer.x < under.frame.maxX - 8
    drag = (under.window, under.frame, title, false, nil)
  }

  private func dragged() {
    guard var next = drag else { return }
    // Only a window that is being moved. Selecting text shifts nothing, and resizing changes the
    // size; a title bar drag may do both, since a tiled window springs back to its old size.
    if !next.moving {
      guard let now = Self.frame(of: next.window), now.origin != next.from.origin, now.size == next.from.size || next.title else { return }
      next.moving = true
    }
    let pointer = NSEvent.mouseLocation
    let target = snapTarget(at: pointer, window: next.from.size)
    if target != next.target { showSnap(target) }
    next.target = target
    drag = next
  }

  func snapTarget(at pointer: CGPoint, window: CGSize) -> CGRect? {
    guard let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(pointer) }),
      let action = Self.target(at: pointer, in: screen.frame)
    else { return nil }
    return snapped(action, on: screen, window: window)
  }

  private func released() {
    defer {
      drag = nil
      showSnap(nil)
    }
    guard let drag, let target = drag.target else { return }
    // macOS may tile the window itself on release, so place it again once that has settled, to
    // have the last word.
    for delay in [0.05, 0.4, 0.8] {
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
        guard Self.frame(of: drag.window) != target else { return }
        self?.move(drag.window, from: drag.from, to: target)
      }
    }
  }

  private func swiped(_ event: NSEvent) {
    guard swipeToSnap, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return }
    if event.phase == .began {
      let under = Self.window(at: NSEvent.mouseLocation)
      swipe = under.flatMap { $0.title ? ($0.window, $0.frame, .zero) : nil }
      return
    }
    guard var next = swipe else { return }
    // As the fingers moved, whichever way scrolling is set.
    let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
    next.by.width += event.scrollingDeltaX * sign
    next.by.height += event.scrollingDeltaY * sign
    swipe = next
    guard event.phase == .ended else { return }
    swipe = nil
    let across = next.by.width, down = next.by.height
    guard max(abs(across), abs(down)) > 110,
      let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: next.frame.midX, y: next.frame.midY)) })
    else { return }
    if abs(across) > abs(down) {
      move(next.window, from: next.frame, to: snapped(across < 0 ? .left : .right, on: screen, window: next.frame.size))
    } else if down < 0 {
      move(next.window, from: next.frame, to: snapped(.maximize, on: screen, window: next.frame.size))
    } else {
      putBack(next.window)
    }
  }
}

import ApplicationServices
import SwiftUI

/// A window held by the grab keys, wherever in it the pointer is.
struct WindowHold {
  let window: AXUIElement
  let from: CGRect
  let start: CGPoint
  let resize: Bool
  /// The sides that follow the pointer while resizing.
  let left: Bool, bottom: Bool
  var last: CGPoint
  var target: CGRect?
  let timer: Timer
}

extension WindowController {
  /// The size after dragging the corner nearest the pointer. Positions count up from the bottom.
  nonisolated static func resized(_ frame: CGRect, by change: CGSize, left: Bool, bottom: Bool) -> CGRect {
    let size = CGSize(
      width: max(160, frame.width + (left ? -change.width : change.width)),
      height: max(100, frame.height + (bottom ? -change.height : change.height)))
    return anchored(size, in: frame, left: left, bottom: bottom)
  }

  /// A size placed so that the corner opposite the dragged one stays where it was.
  nonisolated static func anchored(_ size: CGSize, in frame: CGRect, left: Bool, bottom: Bool) -> CGRect {
    CGRect(
      x: left ? frame.maxX - size.width : frame.minX, y: bottom ? frame.maxY - size.height : frame.minY,
      width: size.width, height: size.height)
  }

  /// Takes hold of the window under the pointer. False leaves the click to the app.
  func take(resize: Bool) -> Bool {
    dropHold()
    let pointer = NSEvent.mouseLocation
    guard let under = Self.window(at: pointer),
      Self.value(under.window, "AXFullScreen") as? Bool != true
    else { return false }
    // A slow app must not hold up the pointer.
    AXUIElementSetMessagingTimeout(under.window, 0.2)
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.follow() }
    }
    RunLoop.main.add(timer, forMode: .common)
    held = WindowHold(
      window: under.window, from: under.frame, start: pointer, resize: resize,
      left: pointer.x < under.frame.midX, bottom: pointer.y < under.frame.midY, last: pointer, timer: timer)
    return true
  }

  private func follow() {
    guard var hold = held else { return }
    // In case the release was missed, such as while a password field had the keyboard.
    guard CGEventSource.buttonState(.hidSystemState, button: .left) else { return letGo() }
    let pointer = NSEvent.mouseLocation
    guard pointer != hold.last, let main = NSScreen.screens.first else { return }
    if hold.last == hold.start { remember(hold.window, hold.from) }
    hold.last = pointer
    let change = CGSize(width: pointer.x - hold.start.x, height: pointer.y - hold.start.y)
    if hold.resize {
      let wanted = Self.resized(hold.from, by: change, left: hold.left, bottom: hold.bottom)
      Self.set(size: wanted.size, of: hold.window)
      // Apps have a smallest and largest size, so place the size it really took.
      let size = Self.frame(of: hold.window)?.size ?? wanted.size
      let placed = Self.anchored(size, in: hold.from, left: hold.left, bottom: hold.bottom)
      Self.set(origin: Self.flipped(placed, mainHeight: main.frame.height).origin, of: hold.window)
    } else {
      let moved = hold.from.offsetBy(dx: change.width, dy: change.height)
      Self.set(origin: Self.flipped(moved, mainHeight: main.frame.height).origin, of: hold.window)
      let target = dragToSnap ? snapTarget(at: pointer, window: hold.from.size) : nil
      if target != hold.target { showSnap(target) }
      hold.target = target
    }
    held = hold
  }

  func letGo() {
    guard let hold = held else { return }
    dropHold()
    if let target = hold.target { move(hold.window, from: hold.from, to: target) }
  }

  func dropHold() {
    guard let hold = held else { return }
    hold.timer.invalidate()
    held = nil
    showSnap(nil)
  }
}

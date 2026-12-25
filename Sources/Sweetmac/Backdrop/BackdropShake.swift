import AppKit

/// The key that has to be down for a shake to count.
enum ShakeKey: String, CaseIterable, Identifiable {
  case none = "No key"
  case shift = "Shift ⇧"
  case control = "Control ⌃"
  case option = "Option ⌥"
  case command = "Command ⌘"
  var id: Self { self }
  var flag: NSEvent.ModifierFlags {
    switch self {
    case .none: []
    case .shift: .shift
    case .control: .control
    case .option: .option
    case .command: .command
    }
  }
}

enum ShakeMeaning { case toggle, peek }

/// Tells a deliberate shake from quick everyday movement. It builds on the tracker Orbit and the
/// converter use, and adds what a shake with nothing held needs: long, fast, mostly sideways strokes.
struct ShakeDetector {
  private let fresh: DragGestureTracker
  private var tracker: DragGestureTracker
  private var last: (point: CGPoint, time: TimeInterval)?
  private var travel: [(time: TimeInterval, x: CGFloat, y: CGFloat)] = []
  private var fired = false
  private var moving: TimeInterval = 0

  /// 0 needs a hard shake, 1 a light one.
  init(sensitivity: Double) {
    let level = min(1, max(0, sensitivity))
    let distance = 190 - 120 * level
    fresh = DragGestureTracker(distance: distance, needed: level < 0.34 ? 5 : level < 0.67 ? 4 : 3,
      pace: 0.2, startDistance: distance / 2)
    tracker = fresh
  }

  /// True once for each shake, however long it goes on.
  mutating func moved(to point: CGPoint, at time: TimeInterval) -> Bool {
    defer { last = (point, time) }
    guard let last, time - last.time < 0.2 else {
      // Coming to a stop ends a shake.
      reset()
      fired = false
      _ = tracker.moved(to: point.x, at: time)
      return false
    }
    let x = abs(point.x - last.point.x), y = abs(point.y - last.point.y)
    if fired {
      if hypot(x, y) > 4 { moving = time }
      guard time - moving > 0.25 else { return false }
      fired = false
      reset()
    }
    travel.append((time, x, y))
    travel.removeAll { time - $0.time > 1 }
    guard tracker.moved(to: point.x, at: time) else { return false }
    // Circling and scribbling turn back just as often, but go up and down as well.
    guard travel.reduce(0, { $0 + $1.y }) < 0.6 * travel.reduce(0, { $0 + $1.x }) else { return false }
    fired = true
    moving = time
    reset()
    return true
  }

  mutating func reset() {
    tracker = fresh
    travel = []
  }

  /// What a shake with these keys down asks for. Orbit can be set to answer every plain shake, and
  /// then a plain one stays Orbit's.
  static func meaning(
    held: NSEvent.ModifierFlags, toggle: ShakeKey, peek: ShakeKey, orbitTakesPlain: Bool
  ) -> ShakeMeaning? {
    let held = held.intersection([.shift, .control, .option, .command])
    if peek != .none, held == peek.flag { return .peek }
    guard held == toggle.flag, !(toggle == .none && orbitTakesPlain) else { return nil }
    return .toggle
  }
}

/// Watches the pointer only while it moves with no button down, so a shake that drags files stays
/// with Orbit and the converter. Mouse movement needs no permission.
@MainActor final class ShakeWatcher {
  private var monitors: [Any] = []
  private var detector = ShakeDetector(sensitivity: 0.5)
  var shaken: (() -> Void)?

  func start(sensitivity: Double) {
    detector = ShakeDetector(sensitivity: sensitivity)
    guard monitors.isEmpty else { return }
    let everywhere = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
      let time = event.timestamp
      MainActor.assumeIsolated { self?.moved(at: time) }
    }
    let here = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
      let time = event.timestamp
      MainActor.assumeIsolated { self?.moved(at: time) }
      return event
    }
    monitors = [everywhere, here].compactMap { $0 }
  }

  func stop() {
    monitors.forEach { NSEvent.removeMonitor($0) }
    monitors = []
  }

  private func moved(at time: TimeInterval) {
    if detector.moved(to: NSEvent.mouseLocation, at: time) { shaken?() }
  }
}

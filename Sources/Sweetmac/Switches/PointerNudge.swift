import AppKit

/// Moves the pointer a point and back once you have been away for a while, so apps that watch for
/// idleness, such as Teams, still see you.
@MainActor final class PointerNudge {
  struct Input {
    /// Seconds since the last key, click or pointer move.
    var idle: () -> TimeInterval
    var buttonDown: () -> Bool
    var locked: () -> Bool
    var trusted: () -> Bool
    var move: () -> Void
    var later: (_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void

    static let live = Input(
      idle: { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) },
      buttonDown: {
        [CGMouseButton.left, .right, .center].contains { CGEventSource.buttonState(.combinedSessionState, button: $0) }
      },
      locked: {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
      },
      trusted: { AXIsProcessTrusted() },
      move: {
        guard let here = CGEvent(source: nil)?.location else { return }
        for point in [CGPoint(x: here.x + 1, y: here.y), here] {
          CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        }
      },
      later: { seconds, work in
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated { work() } }
        timer.tolerance = min(1, seconds / 10)
        RunLoop.main.add(timer, forMode: .common)
        return { timer.invalidate() }
      })
  }

  static let range: ClosedRange<TimeInterval> = 30...600

  private let input: Input
  private var cancel: (() -> Void)?
  private(set) var every: TimeInterval?

  init(input: Input = .live) { self.input = input }

  /// Nil stops it, and then nothing is left running.
  func set(every seconds: TimeInterval?) {
    let next = seconds.map { min(max($0, Self.range.lowerBound), Self.range.upperBound) }
    guard next != every else { return }
    every = next
    cancel?()
    cancel = nil
    if let next { wait(next) }
  }

  private func wait(_ seconds: TimeInterval) {
    cancel = input.later(seconds) { [weak self] in self?.tick() }
  }

  private func tick() {
    guard let every else { return }
    let idle = input.idle()
    // Sleeps until the earliest moment you could have been away long enough.
    if idle < every - 1 { return wait(max(1, every - idle)) }
    if input.buttonDown() { return wait(5) }
    if !input.locked() && input.trusted() { input.move() }
    wait(every)
  }
}

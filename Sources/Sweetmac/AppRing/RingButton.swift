import AppKit

/// Listens for one extra mouse button and keeps its clicks from other apps. It sees no other events
/// than those of the extra buttons, and exists only while a button is chosen.
@MainActor final class RingButton {
  /// Called with true when it goes down and false when it comes up.
  var onPress: ((Bool) -> Void)?
  private(set) var number: Int?
  private var port: CFMachPort?
  private var source: CFRunLoopSource?
  private var down = false
  private var generation = 0

  var isListening: Bool { port != nil }

  deinit {
    if let port { CFMachPortInvalidate(port) }
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
  }

  /// Needs Accessibility, so call it again once that is allowed.
  func listen(for button: Int?) {
    guard let button, AXIsProcessTrusted() else { return stop() }
    if button != number { stop() }
    number = button
    guard port == nil else { return }
    let mask = [CGEventType.otherMouseDown, .otherMouseUp].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
        callback: { _, type, event, context in
          let same = Unmanaged.passUnretained(event)
          guard let context else { return same }
          let button = Unmanaged<RingButton>.fromOpaque(context).takeUnretainedValue()
          return MainActor.assumeIsolated { button.swallows(type, event) } ? nil : same
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
      let source = CFMachPortCreateRunLoopSource(nil, port, 0)
    else { return }
    self.port = port
    self.source = source
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
  }

  func stop() {
    generation += 1
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    if let port { CFMachPortInvalidate(port) }
    source = nil
    port = nil
    number = nil
    down = false
  }

  private func swallows(_ type: CGEventType, _ event: CGEvent) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      if let port { CGEvent.tapEnable(tap: port, enable: true) }
      return false
    }
    guard Int(event.getIntegerValueField(.mouseEventButtonNumber)) == number else { return false }
    let pressed = type == .otherMouseDown
    // A press from before we listened belongs to the app that saw it.
    guard pressed || down else { return false }
    down = pressed
    // The click waits for this answer, so the work comes after it.
    let activeGeneration = generation
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.generation == activeGeneration else { return }
        self.onPress?(pressed)
      }
    }
    return true
  }
}

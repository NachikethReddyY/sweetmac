import AppKit
import Carbon.HIToolbox

/// Lets ⌘C copy a new screenshot while you're still in another app. Only that key is taken,
/// and only until you click elsewhere, switch apps or `window` seconds pass.
@MainActor final class ShotCopyKey {
  static let shared = ShotCopyKey()
  nonisolated static let window = 10.0

  enum Outcome: Equatable { case pass, copy, swallow, stop, finish }

  /// Decides what happens to each event. `taken` is true once ⌘C has been used.
  nonisolated static func outcome(
    _ type: CGEventType, key: Int64, isC: Bool, flags: CGEventFlags, onCard: Bool, taken: inout Bool,
    takenKey: inout Int64
  ) -> Outcome {
    switch type {
    case .keyDown:
      // Holding the keys repeats them, and the app must not copy over the screenshot.
      if taken { return key == takenKey ? .swallow : .pass }
      let held = flags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate])
      guard isC, held == .maskCommand else { return .pass }
      taken = true
      takenKey = key
      return .copy
    case .keyUp: return taken && key == takenKey ? .finish : .pass
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      return onCard ? .pass : .stop
    default: return .pass
    }
  }

  private var port: CFMachPort?
  private var source: CFRunLoopSource?
  private var timeout: Task<Void, Never>?
  private var observer: NSObjectProtocol?
  private var taken = false
  private var takenKey: Int64 = -1
  private var card: () -> CGRect? = { nil }
  private var copy: @MainActor () -> Void = {}
  var isActive: Bool { port != nil }

  /// Does nothing without Accessibility access, so ⌘C keeps its usual meaning.
  func start(
    seconds: Double = window, card: @escaping () -> CGRect?, copy: @escaping @MainActor () -> Void
  ) {
    stop()
    let types: [CGEventType] = [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]
    guard AXIsProcessTrusted(),
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap,
        eventsOfInterest: types.reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue },
        callback: { _, type, event, context in
          let swallow = MainActor.assumeIsolated {
            Unmanaged<ShotCopyKey>.fromOpaque(context!).takeUnretainedValue().handle(type, event)
          }
          return swallow ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return }
    self.port = port
    self.card = card
    self.copy = copy
    source = CFMachPortCreateRunLoopSource(nil, port, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    let app = NSWorkspace.shared.frontmostApplication?.processIdentifier
    observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] note in
      let next = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      let pid = next?.processIdentifier
      MainActor.assumeIsolated { if pid != app { self?.stop() } }
    }
    timeout = Task { [weak self] in
      try? await Task.sleep(for: .seconds(seconds))
      if !Task.isCancelled { self?.stop() }
    }
  }

  func stop() {
    timeout?.cancel()
    timeout = nil
    if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    if let port { CFMachPortInvalidate(port) }
    observer = nil
    source = nil
    port = nil
    taken = false
    takenKey = -1
    card = { nil }
    copy = {}
  }

  /// Returns true to keep the event from the app in front.
  private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      stop()
      return false
    }
    var isC = false
    if type == .keyDown {
      // Follows the keyboard layout, as app shortcuts do.
      isC = NSEvent(cgEvent: event)?.characters(byApplyingModifiers: .command)?.lowercased() == "c"
    }
    switch Self.outcome(
      type, key: event.getIntegerValueField(.keyboardEventKeycode), isC: isC, flags: event.flags,
      onCard: card()?.contains(event.unflippedLocation) == true, taken: &taken, takenKey: &takenKey)
    {
    case .pass: return false
    case .swallow: return true
    case .copy:
      let copy = copy
      DispatchQueue.main.async { copy() }
      return true
    case .stop:
      stop()
      return false
    case .finish:
      stop()
      return true
    }
  }
}

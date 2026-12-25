import Carbon.HIToolbox
import Foundation
import IOKit.hidsystem

/// Turns the trigger key into F18 in the keyboard driver, before Caps Lock can change state.
enum HyperMapping {
  static let property = "UserKeyMapping" as CFString
  static let source = "HIDKeyboardModifierMappingSrc"
  static let destination = "HIDKeyboardModifierMappingDst"
  static let f18: UInt64 = 0x7_0000_006D

  /// Keeps mappings made by other tools and replaces only Sweetmac's own.
  static func merged(_ existing: [[String: UInt64]], trigger: HyperTrigger?) -> [[String: UInt64]] {
    let usages = Set(HyperTrigger.allCases.map(\.usage))
    var result = existing.filter { entry in
      !(entry[destination] == f18 && usages.contains(entry[source] ?? 0))
        && (trigger == nil || entry[source] != trigger?.usage)
    }
    if let trigger { result.append([source: trigger.usage, destination: f18]) }
    return result
  }

  @discardableResult static func apply(_ trigger: HyperTrigger?) -> Bool {
    let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    let current = IOHIDEventSystemClientCopyProperty(client, property) as? [[String: NSNumber]] ?? []
    let existing = current.map { $0.mapValues(\.uint64Value) }
    let next = merged(existing, trigger: trigger)
    guard next != existing else { return true }
    return IOHIDEventSystemClientSetProperty(client, property, next as CFArray)
  }
}

enum CapsLock {
  private static func connect(_ body: (io_connect_t) -> Void) {
    let service = IOServiceGetMatchingService(
      kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
    guard service != 0 else { return }
    defer { IOObjectRelease(service) }
    var connection: io_connect_t = 0
    guard
      IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection)
        == KERN_SUCCESS
    else { return }
    defer { IOServiceClose(connection) }
    body(connection)
  }

  static func toggle() {
    connect { connection in
      var on = false
      guard IOHIDGetModifierLockState(connection, Int32(kIOHIDCapsLockState), &on) == KERN_SUCCESS
      else { return }
      IOHIDSetModifierLockState(connection, Int32(kIOHIDCapsLockState), !on)
    }
  }

  /// Otherwise capitals could stay on with no key left to turn them off.
  static func turnOff() {
    connect { IOHIDSetModifierLockState($0, Int32(kIOHIDCapsLockState), false) }
  }
}

/// Listens on its own thread, because every key press on the Mac waits for the answer.
final class HyperEngine: @unchecked Sendable {
  private let lock = NSLock()
  private var machine = HyperMachine()
  private var quick = HyperTap.nothing
  private var port: CFMachPort?
  private var loop: CFRunLoop?
  /// Marks events posted here so they aren't handled twice.
  private static let stamp: Int64 = 0x5357_4859
  /// Called on the main queue with the held state and the keys last pressed with it.
  var onChange: ((Bool, String?) -> Void)?

  func configure(_ modifiers: HyperModifiers, tap: HyperTap) {
    lock.withLock {
      machine.modifiers = modifiers
      quick = tap
    }
  }

  func markUsed() { lock.withLock { machine.markUsed() } }

  func release() {
    let wasHeld = lock.withLock {
      defer { machine.release() }
      return machine.held
    }
    if wasHeld { Self.clearModifiers()?.post(tap: .cgSessionEventTap) }
    report(false, nil)
  }

  /// Returns false when macOS doesn't allow Sweetmac to change key presses.
  func start() -> Bool {
    guard port == nil else { return true }
    let types: [CGEventType] = [
      .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
      .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
    ]
    let mask = types.reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
        eventsOfInterest: mask,
        callback: { proxy, type, event, context in
          guard let context else { return Unmanaged.passUnretained(event) }
          return Unmanaged<HyperEngine>.fromOpaque(context).takeUnretainedValue()
            .handle(proxy, type, event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return false }
    self.port = port
    let ready = DispatchSemaphore(value: 0)
    let thread = Thread { [self] in
      let loop = CFRunLoopGetCurrent()
      CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
      // Password fields hide key presses, including the one that releases the hyper key.
      let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
        guard let self else { return }
        if lock.withLock({ self.machine.held }), IsSecureEventInputEnabled() { release() }
      }
      RunLoop.current.add(timer, forMode: .common)
      self.loop = loop
      ready.signal()
      CFRunLoopRun()
      timer.invalidate()
    }
    thread.name = "Hyper Key"
    thread.qualityOfService = .userInteractive
    thread.start()
    ready.wait()
    return true
  }

  func stop() {
    if let port {
      CGEvent.tapEnable(tap: port, enable: false)
      CFMachPortInvalidate(port)
    }
    if let loop { CFRunLoopStop(loop) }
    port = nil
    loop = nil
    release()
  }

  private func handle(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent)
    -> Unmanaged<CGEvent>?
  {
    let same = Unmanaged.passUnretained(event)
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      release()
      if let port { CGEvent.tapEnable(tap: port, enable: true) }
      return same
    }
    guard event.getIntegerValueField(.eventSourceUserData) != Self.stamp else { return same }
    let isKey = type == .keyDown || type == .keyUp
    let key = isKey ? event.getIntegerValueField(.keyboardEventKeycode) : -1
    let (before, outcome, after, quick) = lock.withLock {
      let before = machine.held
      let outcome = machine.handle(type, key: key, time: ProcessInfo.processInfo.systemUptime)
      return (before, outcome, machine.held, self.quick)
    }
    if before != after {
      report(after, nil)
      if !after { Self.clearModifiers()?.tapPostEvent(proxy) }
    }
    switch outcome {
    case .pass: return same
    case .swallow: return nil
    case .tap:
      perform(quick, event.flags, proxy)
      return nil
    case .add(let flags):
      if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
        report(true, Self.name(event))
      }
      event.flags.formUnion(flags)
      return same
    }
  }

  /// The session remembers modifiers from the last event it saw. Without this, keys sent by
  /// other apps after the hyper key is released would still carry them.
  private static func clearModifiers() -> CGEvent? {
    guard
      let event = CGEvent(
        keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Control), keyDown: false)
    else { return nil }
    event.type = .flagsChanged
    // Keys that are physically down stay down. The saved flags can't be trusted here, because
    // events posted by other apps change them.
    let keys: [(Int, CGEventFlags)] = [
      (kVK_Control, .maskControl), (kVK_RightControl, .maskControl),
      (kVK_Shift, .maskShift), (kVK_RightShift, .maskShift),
      (kVK_Option, .maskAlternate), (kVK_RightOption, .maskAlternate),
      (kVK_Command, .maskCommand), (kVK_RightCommand, .maskCommand),
    ]
    event.flags = keys.reduce(
      into: CGEventSource.flagsState(.hidSystemState).intersection(.maskAlphaShift)
    ) { flags, key in
      if CGEventSource.keyState(.hidSystemState, key: CGKeyCode(key.0)) { flags.insert(key.1) }
    }
    event.setIntegerValueField(.eventSourceUserData, value: stamp)
    return event
  }

  private func perform(_ tap: HyperTap, _ flags: CGEventFlags, _ proxy: CGEventTapProxy) {
    if tap == .capsLock {
      DispatchQueue.main.async { CapsLock.toggle() }
      return
    }
    guard let code = tap.keyCode else { return }
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else {
        continue
      }
      // Keep a modifier the person is holding, so ⇧ with a tapped Tab still works.
      event.flags = flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
      event.setIntegerValueField(.eventSourceUserData, value: Self.stamp)
      event.tapPostEvent(proxy)
    }
  }

  private static func name(_ event: CGEvent) -> String {
    let special: [Int: String] = [
      kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "⎋",
      kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
    ]
    if let name = special[Int(event.getIntegerValueField(.keyboardEventKeycode))] { return name }
    var length = 0
    var characters = [UniChar](repeating: 0, count: 4)
    event.keyboardGetUnicodeString(
      maxStringLength: 4, actualStringLength: &length, unicodeString: &characters)
    let text = String(utf16CodeUnits: characters, count: length).uppercased()
    return text.rangeOfCharacter(from: .controlCharacters) == nil && !text.isEmpty ? text : "Key"
  }

  private func report(_ held: Bool, _ key: String?) {
    DispatchQueue.main.async { [weak self] in self?.onChange?(held, key) }
  }
}

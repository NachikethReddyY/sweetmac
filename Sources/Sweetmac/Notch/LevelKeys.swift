import AppKit

/// The volume and brightness keys, by the numbers media key events use.
enum LevelKey: Int {
  case volumeUp = 0, volumeDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7

  var isBrightness: Bool { self == .brightnessUp || self == .brightnessDown }

  /// How far a press moves the level, or nil to leave the key to macOS.
  func step(_ flags: CGEventFlags) -> Float? {
    let held = flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
    // Option alone opens System Settings, and Command with brightness mirrors the displays.
    if held == .maskAlternate || (isBrightness && held.contains(.maskCommand)) { return nil }
    let size: Float = held.isSuperset(of: [.maskAlternate, .maskShift]) ? 1 / 64 : 1 / 16
    switch self {
    case .volumeUp, .brightnessUp: return size
    case .volumeDown, .brightnessDown: return -size
    case .mute: return 0
    }
  }
}

/// One key going down or up. Brightness keys can come as media keys, ordinary keys or both.
struct LevelKeyEvent: Equatable {
  enum Form { case media, ordinary }
  var key: LevelKey
  var form: Form
  var down: Bool
  var repeats = false
  var time: TimeInterval = 0

  /// The payload of a media key event: the key in the high half, whether it is down, then whether it repeats.
  static func media(_ data1: Int, time: TimeInterval = 0) -> LevelKeyEvent? {
    guard let key = LevelKey(rawValue: (data1 & 0xFFFF_0000) >> 16) else { return nil }
    return .init(key: key, form: .media, down: (data1 & 0xFF00) >> 8 == 0x0A, repeats: data1 & 1 == 1, time: time)
  }

  static func ordinary(_ code: Int64, down: Bool, repeats: Bool = false, time: TimeInterval = 0) -> LevelKeyEvent? {
    guard code == 144 || code == 145 else { return nil }
    return .init(
      key: code == 144 ? .brightnessUp : .brightnessDown, form: .ordinary, down: down, repeats: repeats, time: time)
  }
}

/// Decides which events macOS never sees, and steps once for a press that arrives in both forms.
struct LevelKeyTracker {
  private struct Held: Hashable { var key: LevelKey, form: LevelKeyEvent.Form }
  private var held: Set<Held> = []
  private var last: (event: LevelKeyEvent, taken: Bool)?

  /// `take` acts on the press and returns false to leave it to macOS.
  mutating func swallows(_ event: LevelKeyEvent, take: () -> Bool) -> Bool {
    let id = Held(key: event.key, form: event.form)
    guard event.down else { return held.remove(id) != nil }
    // Holding mute must not flip it back and forth.
    if event.key == .mute && event.repeats { return held.contains(id) }
    let taken: Bool
    if let last, last.event.key == event.key, last.event.form != event.form,
      last.event.repeats == event.repeats, abs(event.time - last.event.time) < 0.1
    {
      taken = last.taken
      self.last = nil
    } else {
      taken = take()
      last = (event, taken)
    }
    if taken { held.insert(id) } else { held.remove(id) }
    return taken
  }
}

/// Takes the volume and brightness keys, so Sweetmac can show the level instead of macOS.
@MainActor final class LevelKeys {
  /// Must be quick, since every key waits for it. Returns false to let macOS have the key.
  var handle: (LevelKey, CGEventFlags) -> Bool = { _, _ in false }
  private var tracker = LevelKeyTracker()
  private var port: CFMachPort?
  private var source: CFRunLoopSource?

  var running: Bool { port != nil }

  /// Does nothing without Accessibility.
  func start() {
    guard port == nil, AXIsProcessTrusted() else { return }
    let mask =
      1 << KeyLock.systemDefined | 1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue as CGEventMask
    // At the HID level, which is ahead of macOS's own handling.
    guard
      let port = CGEvent.tapCreate(
        tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
        callback: { _, type, event, context in
          let same = Unmanaged.passUnretained(event)
          guard let context else { return same }
          let keys = Unmanaged<LevelKeys>.fromOpaque(context).takeUnretainedValue()
          return MainActor.assumeIsolated { keys.swallows(type, event) } ? nil : same
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return }
    let source = CFMachPortCreateRunLoopSource(nil, port, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    self.port = port
    self.source = source
  }

  func stop() {
    if let port {
      CGEvent.tapEnable(tap: port, enable: false)
      CFMachPortInvalidate(port)
    }
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    port = nil
    source = nil
    tracker = LevelKeyTracker()
  }

  private func swallows(_ type: CGEventType, _ event: CGEvent) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      tracker = LevelKeyTracker()
      if let port { CGEvent.tapEnable(tap: port, enable: true) }
      return false
    }
    guard let press = Self.read(type, event) else { return false }
    return tracker.swallows(press) { handle(press.key, event.flags) }
  }

  static func read(_ type: CGEventType, _ event: CGEvent) -> LevelKeyEvent? {
    switch type {
    case .keyDown, .keyUp:
      // Ordinary typing leaves here at once.
      let code = event.getIntegerValueField(.keyboardEventKeycode)
      guard code == 144 || code == 145, let time = NSEvent(cgEvent: event)?.timestamp else { return nil }
      return .ordinary(
        code, down: type == .keyDown, repeats: event.getIntegerValueField(.keyboardEventAutorepeat) != 0, time: time)
    default:
      guard type.rawValue == KeyLock.systemDefined, let media = NSEvent(cgEvent: event), media.subtype.rawValue == 8
      else { return nil }
      return .media(media.data1, time: media.timestamp)
    }
  }
}

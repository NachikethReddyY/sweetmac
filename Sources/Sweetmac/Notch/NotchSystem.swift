import AudioToolbox
import EventKit
import IOKit.ps
import AppKit

/// The volume of the current output device, and a call whenever it changes.
@MainActor final class NotchVolume {
  var changed: (Float, Bool) -> Void = { _, _ in }
  private var device = AudioDeviceID(kAudioObjectUnknown)
  private var listener: AudioObjectPropertyListenerBlock?
  private var deviceListener: AudioObjectPropertyListenerBlock?

  private static func address(
    _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput
  ) -> AudioObjectPropertyAddress {
    .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  }
  private static let volume = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
  private static let defaultDevice = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)

  func start() {
    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in MainActor.assumeIsolated { self?.attach() } }
    var address = Self.defaultDevice
    AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
    deviceListener = block
    attach()
  }

  func stop() {
    detach()
    var address = Self.defaultDevice
    if let deviceListener {
      AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, deviceListener)
    }
    deviceListener = nil
  }

  private func attach() {
    detach()
    var address = Self.defaultDevice
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self, let level = self.level else { return }
        self.changed(level, self.muted)
      }
    }
    listener = block
    for selector in [Self.volume, kAudioDevicePropertyMute] {
      var address = Self.address(selector)
      AudioObjectAddPropertyListenerBlock(device, &address, .main, block)
    }
  }

  private func detach() {
    guard let listener else { return }
    for selector in [Self.volume, kAudioDevicePropertyMute] {
      var address = Self.address(selector)
      AudioObjectRemovePropertyListenerBlock(device, &address, .main, listener)
    }
    self.listener = nil
  }

  /// Nil for outputs without a volume control, such as many HDMI displays.
  var level: Float? {
    var address = Self.address(Self.volume)
    var value: Float32 = 0
    var size = UInt32(MemoryLayout<Float32>.size)
    guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
    return value
  }

  var muted: Bool {
    var address = Self.address(kAudioDevicePropertyMute)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr && value != 0
  }

  func set(level: Float) {
    var address = Self.address(Self.volume)
    var value = Float32(min(1, max(0, level)))
    AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
  }

  func set(muted: Bool) {
    var address = Self.address(kAudioDevicePropertyMute)
    var value: UInt32 = muted ? 1 : 0
    AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
  }
}

enum VolumeKey: Int {
  case up = 0, down = 1, mute = 7

  /// Reads the payload of a media key event: the key in the high half, then whether it is down.
  static func press(_ data1: Int) -> (key: VolumeKey, down: Bool)? {
    guard let key = VolumeKey(rawValue: (data1 & 0xFFFF_0000) >> 16) else { return nil }
    return (key, (data1 & 0xFF00) >> 8 == 0x0A)
  }
}

/// Takes the volume keys, so the notch can show the level instead of macOS.
@MainActor final class VolumeKeys {
  /// Returns false to let macOS have the key.
  var handle: (VolumeKey, Bool, _ fine: Bool) -> Bool = { _, _, _ in false }
  private var port: CFMachPort?
  private var source: CFRunLoopSource?

  var running: Bool { port != nil }

  func start() -> Bool {
    guard port == nil else { return true }
    guard AXIsProcessTrusted(),
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
        eventsOfInterest: 1 << KeyLock.systemDefined,
        callback: { _, type, event, context in
          let same = Unmanaged.passUnretained(event)
          guard let context else { return same }
          let keys = Unmanaged<VolumeKeys>.fromOpaque(context).takeUnretainedValue()
          return MainActor.assumeIsolated { keys.swallows(type, event) } ? nil : same
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return false }
    let source = CFMachPortCreateRunLoopSource(nil, port, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    self.port = port
    self.source = source
    return true
  }

  func stop() {
    if let port {
      CGEvent.tapEnable(tap: port, enable: false)
      CFMachPortInvalidate(port)
    }
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    port = nil
    source = nil
  }

  private func swallows(_ type: CGEventType, _ event: CGEvent) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      if let port { CGEvent.tapEnable(tap: port, enable: true) }
      return false
    }
    guard let media = NSEvent(cgEvent: event), media.subtype.rawValue == 8,
      let press = VolumeKey.press(media.data1)
    else { return false }
    let fine = media.modifierFlags.contains([.option, .shift])
    return handle(press.key, press.down, fine)
  }
}

struct PowerState: Equatable {
  var percent: Int
  var pluggedIn: Bool

  static func read() -> PowerState? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
    else { return nil }
    for source in sources {
      guard let values = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
        values[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
        let percent = values[kIOPSCurrentCapacityKey] as? Int
      else { continue }
      return PowerState(percent: percent, pluggedIn: values[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
    }
    return nil
  }

  /// Worth interrupting for: the cable going in or out, and the battery falling to 20 or 10%.
  func notable(after old: PowerState) -> Bool {
    pluggedIn != old.pluggedIn || (!pluggedIn && [20, 10].contains { old.percent > $0 && percent <= $0 })
  }
}

@MainActor final class NotchPower {
  var changed: (PowerState) -> Void = { _ in }
  private var source: CFRunLoopSource?
  private var last: PowerState?

  func start() {
    last = PowerState.read()
    let context = Unmanaged.passUnretained(self).toOpaque()
    guard
      let source = IOPSNotificationCreateRunLoopSource(
        { context in
          guard let context else { return }
          let power = Unmanaged<NotchPower>.fromOpaque(context).takeUnretainedValue()
          MainActor.assumeIsolated { power.check() }
        }, context)?.takeRetainedValue()
    else { return }
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    self.source = source
  }

  func stop() {
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    source = nil
  }

  private func check() {
    guard let now = PowerState.read() else { return }
    if let last, now.notable(after: last) { changed(now) }
    last = now
  }
}

struct NotchEvent: Identifiable, Equatable {
  let id: String
  let title: String
  let start: Date
  var end = Date.distantPast
  var color = NSColor.systemBlue
  /// Where to join, for a meeting.
  var link: URL?
}

/// The next things on the calendar, read only when the notch opens.
@MainActor final class NotchCalendar {
  private let store = EKEventStore()
  var allowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

  func requestAccess() async -> Bool { (try? await store.requestFullAccessToEvents()) ?? false }

  /// The coming week's events.
  func upcoming(now: Date = Date()) -> [NotchEvent] {
    guard allowed else { return [] }
    let range = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(7 * 86_400), calendars: nil)
    return store.events(matching: range)
      .filter { !$0.isAllDay && $0.endDate > now }
      .sorted { $0.startDate < $1.startDate }
      .prefix(8)
      .map {
        NotchEvent(
          id: $0.calendarItemIdentifier + "\($0.startDate!)", title: $0.title ?? "Event", start: $0.startDate,
          end: $0.endDate, color: $0.calendar.color ?? .systemBlue,
          link: Self.meeting([$0.url?.absoluteString, $0.location, $0.notes]))
      }
  }

  /// The days of this month that have something on them.
  func busyDays(now: Date = Date()) -> Set<Date> {
    guard allowed, let month = Calendar.current.dateInterval(of: .month, for: now) else { return [] }
    let range = store.predicateForEvents(withStart: month.start, end: month.end, calendars: nil)
    return Set(store.events(matching: range).map { Calendar.current.startOfDay(for: $0.startDate) })
  }

  /// The first link to a known meeting service.
  nonisolated static func meeting(_ texts: [String?]) -> URL? {
    let pattern = #"https://([a-z0-9-]+\.)*(zoom\.us|meet\.google\.com|teams\.microsoft\.com|teams\.live\.com|webex\.com)/[^\s<>"]+"#
    for text in texts.compactMap({ $0 }) {
      if let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
        return URL(string: String(text[range]))
      }
    }
    return nil
  }
}

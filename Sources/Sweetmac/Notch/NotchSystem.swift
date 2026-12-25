import AudioToolbox
import IOKit.ps
import AppKit

/// The volume of the current output device, and a call whenever it changes.
@MainActor final class NotchVolume {
  var changed: (Float, Bool) -> Void = { _, _ in }
  private var device = AudioDeviceID(kAudioObjectUnknown)
  var output: AudioDeviceID { device }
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
    device = AudioDeviceID(kAudioObjectUnknown)
  }

  private func attach() {
    detach()
    var address = Self.defaultDevice
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    device = AudioDeviceID(kAudioObjectUnknown)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
      device != AudioDeviceID(kAudioObjectUnknown)
    else { return }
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
    guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr, value.isFinite else { return nil }
    return min(1, max(0, value))
  }

  var muted: Bool {
    var address = Self.address(kAudioDevicePropertyMute)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr && value != 0
  }

  @discardableResult func set(level: Float) -> Bool {
    var address = Self.address(Self.volume)
    var value = Float32(min(1, max(0, level)))
    return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
  }

  @discardableResult func set(muted: Bool) -> Bool {
    var address = Self.address(kAudioDevicePropertyMute)
    var value: UInt32 = muted ? 1 : 0
    return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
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

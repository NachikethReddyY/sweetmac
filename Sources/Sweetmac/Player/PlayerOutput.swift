import CoreAudio
import AudioToolbox
import Foundation

/// A speaker, with how loud it is set.
struct PlayerOutput: Identifiable, Equatable {
  var id: AudioDeviceID
  var name: String
  var symbol: String
  /// Nil for one whose volume the Mac can't change, such as many displays.
  var level: Double?
  var chosen: Bool

  private static func address(_ selector: AudioObjectPropertySelector, output: Bool) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: selector, mScope: output ? kAudioDevicePropertyScopeOutput : kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
  }

  private static func read<Value>(
    _ selector: AudioObjectPropertySelector, output: Bool, of id: AudioDeviceID, _ value: Value
  ) -> Value? {
    var address = address(selector, output: output)
    var value = value
    var size = UInt32(MemoryLayout<Value>.size)
    return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : nil
  }

  static func all() -> [PlayerOutput] {
    let current = AudioOutput.current
    return AudioOutput.all().compactMap { device in
      guard read(kAudioDevicePropertyDeviceCanBeDefaultDevice, output: true, of: device.id, UInt32(0)) != 0 else { return nil }
      return PlayerOutput(
        id: device.id, name: device.name,
        symbol: symbol(
          transport: read(kAudioDevicePropertyTransportType, output: false, of: device.id, UInt32(0)) ?? 0,
          name: device.name),
        level: read(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, output: true, of: device.id, Float32(0))
          .map(Double.init),
        chosen: device.id == current)
    }
  }

  static func symbol(transport: UInt32, name: String) -> String {
    let name = name.lowercased()
    if name.contains("airpods") { return "airpods" }
    if name.contains("headphone") { return "headphones" }
    switch transport {
    case kAudioDeviceTransportTypeBuiltIn: return name.contains("macbook") ? "laptopcomputer" : "desktopcomputer"
    case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
    case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
    case kAudioDeviceTransportTypeAirPlay: return "airplay.audio"
    default: return "hifispeaker"
    }
  }

  static func set(level: Double, of id: AudioDeviceID) {
    var address = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, output: true)
    var value = Float32(min(1, max(0, level)))
    AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
  }
}

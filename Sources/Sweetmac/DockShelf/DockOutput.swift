import CoreAudio
import Foundation

/// Where the Mac's sound comes out: speakers, headphones, a display.
struct AudioOutput: Identifiable, Equatable {
  let id: AudioDeviceID
  let name: String

  private static func address(
    _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
  ) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  }

  /// The devices that can play.
  static func all() -> [AudioOutput] {
    let system = AudioObjectID(kAudioObjectSystemObject)
    var list = address(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.compactMap { id in
      var streams = address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput)
      var length: UInt32 = 0
      guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &length) == noErr, length > 0 else { return nil }
      var naming = address(kAudioObjectPropertyName)
      var name: Unmanaged<CFString>?
      var width = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
      guard AudioObjectGetPropertyData(id, &naming, 0, nil, &width, &name) == noErr, let name else { return nil }
      return AudioOutput(id: id, name: name.takeRetainedValue() as String)
    }
  }

  static var current: AudioDeviceID {
    var property = address(kAudioHardwarePropertyDefaultOutputDevice)
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, &id)
    return id
  }

  static func use(_ id: AudioDeviceID) {
    var property = address(kAudioHardwarePropertyDefaultOutputDevice)
    var id = id
    AudioObjectSetPropertyData(
      AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id)
  }
}

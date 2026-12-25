import AudioToolbox
import CoreAudio
import Foundation

@MainActor
public protocol AudioDucking: AnyObject {
    /// Lowers the output to `fraction` of its volume, if something is playing.
    func duck(to fraction: Double)
    func restore()
}

/// Turns the Mac's output volume down while you talk, and back up after.
@MainActor
public final class SystemDucker: AudioDucking {
    private struct Saved: Codable {
        var device: String
        var original: Float32
        var lowered: Float32
    }

    /// Kept on disk so a crash cannot leave the Mac quiet.
    private static let key = "sweetmac.dictation.ducked"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        restore()
    }

    public func duck(to fraction: Double) {
        guard saved == nil, Self.somethingElseIsPlaying(),
              let device = Self.defaultOutput, let id = AudioDevices.uniqueID(device),
              let volume = Self.volume(device), volume > 0.01
        else { return }
        let lowered = volume * Float32(max(0, min(1, fraction)))
        guard lowered < volume else { return }
        saved = Saved(device: id, original: volume, lowered: lowered)
        Self.setVolume(lowered, on: device)
    }

    public func restore() {
        guard let saved else { return }
        self.saved = nil
        guard let device = AudioDevices.device(uniqueID: saved.device), let now = Self.volume(device) else { return }
        // A volume you changed meanwhile is left as you set it. Devices round,
        // so "unchanged" has some give.
        if abs(now - saved.lowered) < 0.05 { Self.setVolume(saved.original, on: device) }
    }

    private var saved: Saved? {
        get { defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Self.key)
            } else {
                defaults.removeObject(forKey: Self.key)
            }
        }
    }

    private static var defaultOutput: AudioDeviceID? {
        var device = AudioDeviceID(0)
        guard AudioDevices.read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, into: &device),
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    static func volume(_ device: AudioDeviceID) -> Float32? {
        var value: Float32 = 0
        return AudioDevices.read(
            device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, into: &value,
            scope: kAudioDevicePropertyScopeOutput
        ) ? value : nil
    }

    private static func setVolume(_ value: Float32, on device: AudioDeviceID) {
        var property = AudioDevices.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
        var value = value
        AudioObjectSetPropertyData(device, &property, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    /// Whether another app is sending sound to an output.
    static func somethingElseIsPlaying() -> Bool {
        var property = AudioDevices.address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr else { return false }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &processes) == noErr else { return false }
        return processes.contains { process in
            var playing: UInt32 = 0
            var pid: pid_t = 0
            return AudioDevices.read(process, kAudioProcessPropertyIsRunningOutput, into: &playing) && playing != 0
                && AudioDevices.read(process, kAudioProcessPropertyPID, into: &pid) && pid != getpid()
        }
    }
}

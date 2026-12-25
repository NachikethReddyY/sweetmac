import CoreAudio
import Foundation

/// An input device.
public struct Microphone: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case builtIn, bluetooth, usb, wired, continuity, virtual, other

        /// A real microphone the user plugged in or paired.
        var isExternal: Bool { self == .bluetooth || self == .usb || self == .wired }
        var isPhysical: Bool { self != .virtual }

        public var symbol: String {
            switch self {
            case .builtIn: "laptopcomputer"
            case .bluetooth: "airpods"
            case .usb, .wired: "mic"
            case .continuity: "iphone"
            case .virtual: "waveform"
            case .other: "mic"
            }
        }
    }

    /// The Core Audio unique ID, stable across reconnects.
    public let id: String
    public let name: String
    public let kind: Kind

    public init(id: String, name: String, kind: Kind) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

public struct MicrophoneSnapshot: Equatable, Sendable {
    public var devices: [Microphone]
    /// The input macOS itself has selected.
    public var systemDefault: String?
    /// Device IDs, oldest connection first.
    public var connectionOrder: [String]

    public init(devices: [Microphone] = [], systemDefault: String? = nil, connectionOrder: [String] = []) {
        self.devices = devices
        self.systemDefault = systemDefault
        self.connectionOrder = connectionOrder
    }
}

/// Which microphone a saved choice means right now.
public enum MicrophoneSelection {
    /// Use whatever was connected last: AirPods, a USB mic, else the built-in one.
    public static let automatic = "auto"
    /// Follow the input chosen in macOS.
    public static let systemDefault = ""

    public static func resolve(_ choice: String, in snapshot: MicrophoneSnapshot) -> Microphone? {
        func device(_ id: String?) -> Microphone? { snapshot.devices.first { $0.id == id } }
        if choice == systemDefault { return device(snapshot.systemDefault) ?? snapshot.devices.first }
        // A chosen device that is unplugged falls back to automatic.
        if choice != automatic, let chosen = device(choice) { return chosen }

        // An iPhone offering itself, or a virtual device, is never picked alone.
        let external = snapshot.devices.filter(\.kind.isExternal)
        if !external.isEmpty {
            let latest = external.max {
                (snapshot.connectionOrder.firstIndex(of: $0.id) ?? -1) < (snapshot.connectionOrder.firstIndex(of: $1.id) ?? -1)
            }
            return latest
        }
        if let current = device(snapshot.systemDefault), current.kind == .builtIn || current.kind == .other {
            return current
        }
        return snapshot.devices.first { $0.kind == .builtIn }
            ?? device(snapshot.systemDefault)
            ?? snapshot.devices.first
    }

    /// What "Next Microphone" selects: each real device in turn, then automatic.
    public static func next(after choice: String, in snapshot: MicrophoneSnapshot) -> String {
        let cycle = snapshot.devices.filter(\.kind.isPhysical).map(\.id) + [automatic]
        let current = cycle.contains(choice) ? choice : automatic
        // Leaving automatic should change the device, not pin the same one.
        if current == automatic, let active = resolve(automatic, in: snapshot)?.id {
            return cycle.first { $0 != active && $0 != automatic } ?? automatic
        }
        let index = cycle.firstIndex(of: current) ?? 0
        return cycle[(index + 1) % cycle.count]
    }
}

@MainActor
public protocol MicrophoneWatching: AnyObject {
    var snapshot: MicrophoneSnapshot { get }
    /// `onChange` runs after devices come, go, or macOS changes its input.
    func start(onChange: @escaping @MainActor () -> Void)
    func stop()
}

/// Core Audio device list and change notifications.
public enum AudioDevices {
    static func address(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func read<T: BitwiseCopyable>(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector, into value: inout T,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> Bool {
        var property = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutableBytes(of: &value) {
            AudioObjectGetPropertyData(object, &property, 0, nil, &size, $0.baseAddress!)
        } == noErr
    }

    static func uniqueID(_ device: AudioDeviceID) -> String? {
        string(device, kAudioDevicePropertyDeviceUID)
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var property = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &property, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static var allDevices: [AudioDeviceID] {
        var property = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func hasInput(_ device: AudioDeviceID) -> Bool {
        var property = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &property, 0, nil, &size) == noErr && size > 0
    }

    static var defaultInput: AudioDeviceID? {
        var device = AudioDeviceID(0)
        guard read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, into: &device),
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    static func device(uniqueID: String) -> AudioDeviceID? {
        allDevices.first { string($0, kAudioDevicePropertyDeviceUID) == uniqueID }
    }

    static func name(of device: AudioDeviceID) -> String {
        string(device, kAudioObjectPropertyName) ?? "Microphone"
    }

    static func kind(transport: UInt32) -> Microphone.Kind {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeUSB: .usb
        case kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire, kAudioDeviceTransportTypePCI: .wired
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: .continuity
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: .virtual
        default: .other
        }
    }

    public static func inputs() -> [Microphone] {
        allDevices.compactMap { device in
            var hidden: UInt32 = 0
            _ = read(device, kAudioDevicePropertyIsHidden, into: &hidden)
            guard hidden == 0, hasInput(device), let id = string(device, kAudioDevicePropertyDeviceUID) else { return nil }
            var transport: UInt32 = 0
            _ = read(device, kAudioDevicePropertyTransportType, into: &transport)
            return Microphone(id: id, name: name(of: device), kind: kind(transport: transport))
        }
    }

    static var defaultInputUniqueID: String? {
        defaultInput.flatMap { string($0, kAudioDevicePropertyDeviceUID) }
    }
}

@MainActor
public final class SystemMicrophones: MicrophoneWatching {
    private var order: [String] = []
    private var listener: AudioObjectPropertyListenerBlock?
    private var settle: Task<Void, Never>?
    private static let watched = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]

    public init() {}

    public var snapshot: MicrophoneSnapshot {
        let devices = AudioDevices.inputs()
        let present = Set(devices.map(\.id))
        order.removeAll { !present.contains($0) }
        // Devices already there at first look: Bluetooth counts as the newest.
        let unseen = devices.filter { !order.contains($0.id) }
        order += unseen.filter { $0.kind != .bluetooth }.map(\.id)
        order += unseen.filter { $0.kind == .bluetooth }.map(\.id)
        return MicrophoneSnapshot(devices: devices, systemDefault: AudioDevices.defaultInputUniqueID, connectionOrder: order)
    }

    public func start(onChange: @escaping @MainActor () -> Void) {
        stop()
        _ = snapshot
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                // Headphones arrive in several steps; act once they settle.
                self?.settle?.cancel()
                self?.settle = Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    if !Task.isCancelled { onChange() }
                }
            }
        }
        listener = block
        for selector in Self.watched {
            var property = AudioDevices.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, .main, block)
        }
    }

    public func stop() {
        settle?.cancel()
        guard let listener else { return }
        for selector in Self.watched {
            var property = AudioDevices.address(selector)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, .main, listener)
        }
        self.listener = nil
    }
}

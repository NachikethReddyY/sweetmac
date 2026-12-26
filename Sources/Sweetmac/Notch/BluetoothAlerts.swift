import AppKit
import IOBluetooth
import IOKit
import IOKit.hid
import SwiftUI

/// What the island says about a Bluetooth device.
struct DeviceAlert: Hashable {
  enum Kind: Hashable {
    case airpods, airpodsPro, airpodsMax, headphones, speaker, mouse, keyboard, gamepad

    var symbol: String {
      switch self {
      case .airpods: "airpods"
      case .airpodsPro: "airpodspro"
      case .airpodsMax: "airpodsmax"
      case .headphones: "headphones"
      case .speaker: "hifispeaker.fill"
      case .mouse: "computermouse.fill"
      case .keyboard: "keyboard.fill"
      case .gamepad: "gamecontroller.fill"
      }
    }

    /// An audio device by its Bluetooth minor class. Apple's own are told apart by name.
    static func audio(name: String, minor: Int) -> Kind {
      let name = name.lowercased()
      if name.contains("airpods max") { return .airpodsMax }
      if name.contains("airpods pro") { return .airpodsPro }
      if name.contains("airpods") { return .airpods }
      // Loudspeaker, portable, car and hi-fi.
      return [0x05, 0x07, 0x08, 0x0A].contains(minor) ? .speaker : .headphones
    }

    /// An input device by its HID usage on the generic desktop page.
    static func input(usage: Int) -> Kind? {
      switch usage {
      case 1, 2: .mouse
      case 6, 7: .keyboard
      case 4, 5: .gamepad
      default: nil
      }
    }
  }

  static let lowLevel = 20

  var id: String
  var name: String
  var kind: Kind
  var connected = true
  /// Nil where macOS doesn't say.
  var battery: Int?

  var low: Bool { connected && battery.map { $0 <= Self.lowLevel } == true }
  var status: String { !connected ? "Disconnected" : low ? "Low battery" : "Connected" }
}

/// Turns what the sources hear into alerts. It reads a battery only when something happens.
@MainActor final class DeviceWatch {
  struct Device {
    var id: String
    var name: String
    var kind: DeviceAlert.Kind
    var battery: () -> Int?
  }

  var alert: (DeviceAlert) -> Void = { _ in }
  /// Runs something once, later. Replaced in tests.
  var later: (Double, @escaping @MainActor () -> Void) -> Void = { seconds, work in
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { work() } }
  }
  /// A battery level arrives a moment after the connection does.
  static let settle = 1.5
  static let slow = 4.0

  private var devices: [String: (device: Device, turn: Int)] = [:]
  /// Already warned about, until it has charged again.
  private var warned: Set<String> = []
  private var turns = 0

  /// Takes a device that is connected. One that was there already is only remembered.
  func connected(_ device: Device, quietly: Bool = false) {
    guard devices[device.id] == nil else { return }
    turns += 1
    let turn = turns
    devices[device.id] = (device, turn)
    guard !quietly else { return }
    later(Self.settle) { [weak self] in
      guard let self, devices[device.id]?.turn == turn else { return }
      let first = post(device)
      guard first.battery == nil else { return }
      later(Self.slow) { [weak self] in
        guard let self, devices[device.id]?.turn == turn, device.battery() != nil else { return }
        _ = post(device)
      }
    }
  }

  func disconnected(_ id: String) {
    guard let device = devices.removeValue(forKey: id)?.device else { return }
    alert(DeviceAlert(id: id, name: device.name, kind: device.kind, connected: false))
  }

  /// Drops everything without a word, once nothing is listening.
  func forget() {
    devices = [:]
    warned = []
  }

  /// Looks for batteries that have run down since, such as when the screen wakes.
  func recheck() {
    for (id, entry) in devices {
      guard let level = entry.device.battery() else { continue }
      if level > DeviceAlert.lowLevel { warned.remove(id) } else if !warned.contains(id) { _ = post(entry.device) }
    }
  }

  private func post(_ device: Device) -> DeviceAlert {
    let found = DeviceAlert(id: device.id, name: device.name, kind: device.kind, battery: device.battery())
    if found.low { warned.insert(device.id) } else if found.battery != nil { warned.remove(device.id) }
    alert(found)
    return found
  }
}

/// Listens to macOS. Nothing is registered until `start`, and nothing is left after `stop`.
@MainActor final class BluetoothMonitor: NSObject {
  let watch = DeviceWatch()
  private var connects: IOBluetoothUserNotification?
  private var disconnects: [String: IOBluetoothUserNotification] = [:]
  private var port: IONotificationPortRef?
  private var iterators: [io_iterator_t] = []
  /// Registry entries of input devices, to know which one left.
  private var inputs: [UInt64: String] = [:]
  private var wake: NSObjectProtocol?
  private(set) var running = false

  func start() {
    guard !running else { return }
    running = true
    startInputs()
    startAudio()
    wake = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.watch.recheck() } }
  }

  func stop() {
    guard running else { return }
    running = false
    connects?.unregister()
    connects = nil
    disconnects.values.forEach { $0.unregister() }
    disconnects = [:]
    iterators.forEach { IOObjectRelease($0) }
    iterators = []
    if let port { IONotificationPortDestroy(port) }
    port = nil
    inputs = [:]
    if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
    wake = nil
    watch.forget()
  }

  // MARK: Headphones and speakers

  private func startAudio() {
    // Without the usage string, as in tests and bare builds, macOS ends the process for asking.
    guard Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil else { return }
    for device in IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [] where device.isConnected() {
      take(device, quietly: true)
    }
    connects = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(joined(_:device:)))
  }

  @objc private func joined(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
    take(device, quietly: false)
  }

  @objc private func left(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
    note.unregister()
    guard let id = device.addressString else { return }
    disconnects[id] = nil
    watch.disconnected(id)
  }

  /// Audio only: keyboards and mice come through HID, which also hears the low energy ones.
  private func take(_ device: IOBluetoothDevice, quietly: Bool) {
    guard device.deviceClassMajor == kBluetoothDeviceClassMajorAudio, let id = device.addressString,
      disconnects[id] == nil
    else { return }
    disconnects[id] = device.register(forDisconnectNotification: self, selector: #selector(left(_:device:)))
    let name = device.name ?? "Headphones"
    watch.connected(
      .init(id: id, name: name, kind: .audio(name: name, minor: Int(device.deviceClassMinor))) {
        Self.battery(of: device)
      }, quietly: quietly)
  }

  /// macOS has no public call for this; these are the system's own names, asked only if still there.
  private static func battery(of device: IOBluetoothDevice) -> Int? {
    func read(_ key: String) -> Int? {
      guard device.responds(to: NSSelectorFromString(key)),
        let value = (device.value(forKey: key) as? NSNumber)?.intValue, (1...100).contains(value)
      else { return nil }
      return value
    }
    // The emptier bud is the one that will stop first.
    return [read("batteryPercentLeft"), read("batteryPercentRight")].compactMap { $0 }.min()
      ?? read("batteryPercentSingle") ?? read("batteryPercentCombined")
  }

  // MARK: Keyboards, mice and controllers

  private func startInputs() {
    guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
    self.port = port
    IONotificationPortSetDispatchQueue(port, .main)
    let context = Unmanaged.passUnretained(self).toOpaque()
    var arrived: io_iterator_t = 0
    let added: IOServiceMatchingCallback = { context, iterator in
      guard let context else { return }
      let monitor = Unmanaged<BluetoothMonitor>.fromOpaque(context).takeUnretainedValue()
      MainActor.assumeIsolated { monitor.arrived(iterator, quietly: false) }
    }
    if IOServiceAddMatchingNotification(
      port, kIOFirstMatchNotification, IOServiceMatching(kIOHIDDeviceKey), added, context, &arrived) == KERN_SUCCESS
    {
      iterators.append(arrived)
      // Draining it arms it; what is there now is already connected.
      self.arrived(arrived, quietly: true)
    }
    var gone: io_iterator_t = 0
    let removed: IOServiceMatchingCallback = { context, iterator in
      guard let context else { return }
      let monitor = Unmanaged<BluetoothMonitor>.fromOpaque(context).takeUnretainedValue()
      MainActor.assumeIsolated { monitor.departed(iterator) }
    }
    if IOServiceAddMatchingNotification(
      port, kIOTerminatedNotification, IOServiceMatching(kIOHIDDeviceKey), removed, context, &gone) == KERN_SUCCESS
    {
      iterators.append(gone)
      departed(gone)
    }
  }

  private func arrived(_ iterator: io_iterator_t, quietly: Bool) {
    while case let service = IOIteratorNext(iterator), service != 0 {
      func value(_ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
      }
      var entry: UInt64 = 0
      guard (value(kIOHIDTransportKey) as? String)?.hasPrefix("Bluetooth") == true,
        value(kIOHIDPrimaryUsagePageKey) as? Int == 1,
        let kind = (value(kIOHIDPrimaryUsageKey) as? Int).flatMap(DeviceAlert.Kind.input),
        let name = value(kIOHIDProductKey) as? String,
        IORegistryEntryGetRegistryEntryID(service, &entry) == KERN_SUCCESS
      else {
        IOObjectRelease(service)
        continue
      }
      let id = (value("DeviceAddress") as? String) ?? (value(kIOHIDSerialNumberKey) as? String) ?? name
      inputs[entry] = id
      // Held for as long as the battery closure is.
      let held = RegistryEntry(service)
      watch.connected(.init(id: id, name: name, kind: kind) { held.battery }, quietly: quietly)
    }
  }

  private func departed(_ iterator: io_iterator_t) {
    while case let service = IOIteratorNext(iterator), service != 0 {
      var entry: UInt64 = 0
      IORegistryEntryGetRegistryEntryID(service, &entry)
      IOObjectRelease(service)
      // One device can be several entries; it has left with its last.
      if let id = inputs.removeValue(forKey: entry), !inputs.values.contains(id) { watch.disconnected(id) }
    }
  }
}

private final class RegistryEntry {
  let service: io_object_t
  init(_ service: io_object_t) { self.service = service }
  deinit { IOObjectRelease(service) }

  var battery: Int? {
    let found = IORegistryEntrySearchCFProperty(
      service, kIOServicePlane, "BatteryPercent" as CFString, kCFAllocatorDefault,
      IOOptionBits(kIORegistryIterateRecursively))
    return (found as? NSNumber).map(\.intValue).flatMap { (1...100).contains($0) ? $0 : nil }
  }
}

/// The island for a moment: the device, its name, and a ring for what is left in it.
struct DeviceBanner: View {
  let device: DeviceAlert
  @State private var arrived = false
  @Environment(\.accessibilityReduceMotion) private var still

  private var tint: Color { device.low ? .red : NotchStyle.green }

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: device.kind.symbol).font(.system(size: 24, weight: .medium))
        .foregroundStyle(.white.opacity(device.connected ? 1 : 0.5))
        .frame(width: 36, height: 36)
        .scaleEffect(arrived || still ? 1 : 0.4).rotationEffect(.degrees(arrived || still ? 0 : -18))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 1) {
        Text(device.name).font(.system(size: 13, weight: .bold)).lineLimit(1)
        Text(device.status).font(.system(size: 11))
          .foregroundStyle(device.low ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
      }.frame(maxWidth: .infinity, alignment: .leading)
      if device.connected, let level = device.battery {
        Text("\(level)%").font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
          .foregroundStyle(tint)
        ZStack {
          Circle().stroke(tint.opacity(0.22), lineWidth: 3.5)
          Circle().trim(from: 0, to: arrived || still ? CGFloat(level) / 100 : 0)
            .stroke(tint, style: StrokeStyle(lineWidth: 3.5, lineCap: .round)).rotationEffect(.degrees(-90))
        }.frame(width: 22, height: 22).accessibilityHidden(true)
      }
    }
    .onAppear { withAnimation(.spring(duration: 0.7, bounce: 0.35).delay(0.1)) { arrived = true } }
  }
}

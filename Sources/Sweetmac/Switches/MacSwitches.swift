import AppKit
import IOBluetooth

/// The quick switches and what they change on this Mac.
enum MacSwitch: String, CaseIterable, Identifiable {
  case awake = "Keep Awake", dark = "Dark Mode", icons = "Hide Desktop Icons", hidden = "Show Hidden Files",
    night = "Night Shift", bright = "Extra Brightness", mute = "Mute", saver = "Screen Saver", clean = "Clean Keyboard", focus = "Do Not Disturb",
    keys = "Key Sounds"

  var id: Self { self }

  /// For under a round button, where there is room for little.
  var short: String {
    switch self {
    case .icons: "Hide Icons"
    case .hidden: "Hidden Files"
    case .bright: "Extra Bright"
    default: rawValue
    }
  }

  var symbol: String {
    switch self {
    case .awake: "cup.and.saucer.fill"
    case .dark: "moon.fill"
    case .icons: "square.grid.3x3.fill"
    case .hidden: "eye.fill"
    case .night: "lightbulb.fill"
    case .mute: "speaker.slash.fill"
    case .saver: "sparkles.tv"
    case .clean: "keyboard.fill"
    case .focus: "bell.slash.fill"
    case .bright: "sun.max.fill"
    case .keys: "waveform"
    }
  }

  /// Does something rather than staying on or off.
  var momentary: Bool { self == .saver || self == .clean || self == .focus }

  var note: String? {
    switch self {
    case .icons, .hidden: "Restarts Finder"
    case .dark: "macOS asks once to let Sweetmac control System Events"
    case .focus: "Opens Focus settings; macOS lets no app switch it"
    default: nil
    }
  }
}

struct AudioAccessory: Identifiable, Equatable {
  let id: String
  let name: String
  var connected: Bool
}

@MainActor final class MacSwitches: ObservableObject {
  static let shared = MacSwitches()

  @Published private(set) var on: Set<MacSwitch> = []
  @Published private(set) var problem: String?
  @Published private(set) var accessories: [AudioAccessory] = []
  private lazy var volume: NotchVolume = {
    let volume = NotchVolume()
    volume.changed = { [weak self] _, _ in self?.refresh() }
    volume.start()
    return volume
  }()

  var available: [MacSwitch] {
    MacSwitch.allCases.filter {
      switch $0 {
      case .night: NightShift.shared != nil
      case .bright: ExtraBrightness.shared.supported
      default: true
      }
    }
  }

  func refresh() {
    var now: Set<MacSwitch> = []
    if KeepAwake.shared.on { now.insert(.awake) }
    if UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] as? String
      == "Dark"
    {
      now.insert(.dark)
    }
    if Self.finder("CreateDesktop") == false { now.insert(.icons) }
    if Self.finder("AppleShowAllFiles") == true { now.insert(.hidden) }
    if NightShift.shared?.on == true { now.insert(.night) }
    if volume.muted { now.insert(.mute) }
    if ExtraBrightness.shared.on { now.insert(.bright) }
    if KeySounds.shared.on { now.insert(.keys) }
    if now != on { on = now }
  }

  func flip(_ item: MacSwitch) {
    let turningOn = !on.contains(item)
    problem = nil
    switch item {
    case .awake:
      guard turningOn else { KeepAwake.shared.stop(); break }
      KeepAwake.shared.start()
      if KeepAwake.shared.lowBattery {
        problem = "Battery is at \(KeepAwake.shared.rules.batteryLimit)% or less. Plug in, or turn off the low battery stop in Switches."
      }
    case .bright:
      guard turningOn else { ExtraBrightness.shared.stop(); break }
      ExtraBrightness.shared.start()
      if ExtraBrightness.shared.lowBattery { problem = "Battery is at 20% or less. Plug in to use Extra Brightness." }
    case .keys: KeySounds.shared.on = turningOn
    case .dark:
      var error: NSDictionary?
      NSAppleScript(
        source: "tell application \"System Events\" to tell appearance preferences to set dark mode to \(turningOn)")?
        .executeAndReturnError(&error)
      if error != nil { problem = "Allow Sweetmac to control System Events in Privacy & Security → Automation." }
    case .icons: Self.setFinder("CreateDesktop", !turningOn)
    case .hidden: Self.setFinder("AppleShowAllFiles", turningOn)
    case .night: NightShift.shared?.set(turningOn)
    case .mute: volume.set(muted: turningOn)
    case .saver:
      NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app"))
    case .clean:
      UtilityStore.shared.install(.cleaning)
      UtilityStore.shared.setEnabled(true, for: .cleaning)
      NotificationCenter.default.post(name: .openSuitePage, object: SuitePage.cleaning)
    case .focus:
      NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Focus-Settings.extension")!)
    }
    // The appearance and Finder take a moment to report back.
    Task {
      try? await Task.sleep(for: .milliseconds(400))
      refresh()
    }
    // These two can be refused, so they say for themselves whether they are on.
    let holds =
      switch item {
      case .awake: KeepAwake.shared.on
      case .bright: ExtraBrightness.shared.on
      default: turningOn
      }
    if !item.momentary { if holds { on.insert(item) } else { on.remove(item) } }
  }

  private static func finder(_ key: String) -> Bool? {
    CFPreferencesAppSynchronize("com.apple.finder" as CFString)
    let value = CFPreferencesCopyAppValue(key as CFString, "com.apple.finder" as CFString)
    return (value as? Bool) ?? (value as? String).map { ["1", "true", "yes"].contains($0.lowercased()) }
  }

  private static func setFinder(_ key: String, _ value: Bool) {
    CFPreferencesSetAppValue(key as CFString, value as CFBoolean, "com.apple.finder" as CFString)
    CFPreferencesAppSynchronize("com.apple.finder" as CFString)
    // Finder reads it on launch; macOS starts it again.
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").forEach { $0.terminate() }
  }

  // MARK: Headphones

  /// Asked for only when wanted, since it needs Bluetooth permission.
  func findAccessories() {
    let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
    accessories = paired.filter { $0.deviceClassMajor == kBluetoothDeviceClassMajorAudio }.map {
      AudioAccessory(id: $0.addressString ?? "", name: $0.name ?? "Headphones", connected: $0.isConnected())
    }
    if accessories.isEmpty { problem = "No paired headphones or speakers were found, or Bluetooth isn’t allowed." }
  }

  func toggle(_ accessory: AudioAccessory) {
    guard let device = IOBluetoothDevice(addressString: accessory.id) else { return }
    if accessory.connected { device.closeConnection() } else { device.openConnection(nil) }
    Task {
      try? await Task.sleep(for: .seconds(2))
      findAccessories()
    }
  }
}

/// Night Shift has no public switch. This asks the system's own class, and hides if it has gone.
struct NightShift {
  private let client: NSObject

  static let shared: NightShift? = {
    guard Bundle(path: "/System/Library/PrivateFrameworks/CoreBrightness.framework")?.load() == true,
      let type = NSClassFromString("CBBlueLightClient") as? NSObject.Type
    else { return nil }
    let client = type.init()
    guard client.responds(to: Selector(("setEnabled:"))), client.responds(to: Selector(("getBlueLightStatus:"))) else {
      return nil
    }
    return NightShift(client: client)
  }()

  var on: Bool {
    typealias Read = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
    let selector = Selector(("getBlueLightStatus:"))
    guard let method = client.method(for: selector) else { return false }
    // The status starts with two flags: in force, and switched on.
    var status = [UInt8](repeating: 0, count: 64)
    let read = unsafeBitCast(method, to: Read.self)
    return status.withUnsafeMutableBytes { read(client, selector, $0.baseAddress!) } && status[1] != 0
  }

  func set(_ on: Bool) {
    typealias Write = @convention(c) (AnyObject, Selector, Bool) -> Bool
    let selector = Selector(("setEnabled:"))
    guard let method = client.method(for: selector) else { return }
    _ = unsafeBitCast(method, to: Write.self)(client, selector, on)
  }
}

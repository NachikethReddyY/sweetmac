import ApplicationServices
import Combine
import ServiceManagement
import SwiftUI

@MainActor final class HyperController: ObservableObject {
  static let shared = HyperController()
  enum Status { case off, needsAccess, active }

  @Published private(set) var status = Status.off
  @Published private(set) var held = false
  @Published private(set) var lastKey: String?
  @Published private(set) var rival: String?
  @Published var trigger: HyperTrigger {
    didSet {
      defaults.set(trigger.rawValue, forKey: "hyperTrigger")
      // Tapping Command to toggle Caps Lock would be a surprise.
      if trigger != .capsLock && tap == .capsLock { tap = .nothing }
      if status == .active { map() }
    }
  }
  @Published var modifiers: HyperModifiers {
    didSet {
      defaults.set(modifiers.rawValue, forKey: "hyperModifiers")
      engine.configure(modifiers, tap: tap)
    }
  }
  @Published var tap: HyperTap {
    didSet {
      defaults.set(tap.rawValue, forKey: "hyperTap")
      engine.configure(modifiers, tap: tap)
    }
  }
  private let defaults: UserDefaults
  private let engine = HyperEngine()
  private var observation: AnyCancellable?
  private var wake: [NSObjectProtocol] = []
  private var timer: Timer?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    trigger = defaults.string(forKey: "hyperTrigger").flatMap(HyperTrigger.init) ?? .capsLock
    modifiers = defaults.string(forKey: "hyperModifiers").flatMap(HyperModifiers.init) ?? .all
    tap = defaults.string(forKey: "hyperTap").flatMap(HyperTap.init) ?? .capsLock
  }

  func observe() {
    engine.onChange = { [weak self] held, key in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.held = held
        if let key { self.lastKey = key }
      }
    }
    observation = UtilityStore.shared.$installations.map {
      $0["hyperkey"] == InstallationState.enabled.rawValue
    }.removeDuplicates().sink { [weak self] on in
      if on { self?.enable() } else { self?.disable() }
    }
  }

  private func enable() {
    engine.configure(modifiers, tap: tap)
    refresh()
    // Permission can be given or taken away at any time. A listener left running without it
    // could block the keyboard.
    timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
    timer?.tolerance = 0.5
    for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
      wake.append(
        NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
          [weak self] _ in
          MainActor.assumeIsolated {
            guard let self, self.status == .active else { return }
            self.engine.release()
            HyperMapping.apply(self.trigger)
          }
        })
    }
  }

  private func disable() {
    timer?.invalidate()
    timer = nil
    for token in wake { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    wake = []
    // Also clears a mapping left behind if Sweetmac was force quit.
    HyperMapping.apply(nil)
    engine.stop()
    status = .off
    lastKey = nil
  }

  /// App Keys took a key pressed with it.
  func markUsed() { engine.markUsed() }

  /// Gives the key back when Sweetmac quits.
  func terminate() { if status != .off { disable() } }

  private var looked = Date.distantPast

  private func refresh() {
    // Asking about every app is slow, so not each time.
    if Date().timeIntervalSince(looked) > 20 {
      looked = Date()
      let known = ["com.knollsoft.Hyperkey", "com.knollsoft.Superkey", "org.pqrs.Karabiner"]
      let other = NSWorkspace.shared.runningApplications.first { app in
        known.contains { app.bundleIdentifier?.hasPrefix($0) == true }
      }?.localizedName
      if rival != other { rival = other }
    }
    if AXIsProcessTrusted(), engine.start() {
      guard status != .active else { return }
      status = .active
      map()
    } else if status != .needsAccess {
      // Without the listener the key would do nothing, so give it back first.
      HyperMapping.apply(nil)
      engine.stop()
      status = .needsAccess
    }
  }

  private func map() {
    if trigger == .capsLock { CapsLock.turnOff() }
    engine.release()
    HyperMapping.apply(trigger)
  }

  func requestAccess() {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
    guard !AXIsProcessTrustedWithOptions(options as CFDictionary),
      let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    else { return refresh() }
    NSWorkspace.shared.open(url)
  }
}

/// Opens Sweetmac at login. macOS owns the setting, so read it back after each change.
struct LoginToggle: View {
  @State private var on = SMAppService.mainApp.status == .enabled
  @State private var problem: String?
  var body: some View {
    Toggle(isOn: Binding(get: { on }, set: { set($0) })) {
      Text("Open Sweetmac at login")
      if let problem { Text(problem).foregroundStyle(.red) }
    }.toggleStyle(.switch)
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
        _ in on = SMAppService.mainApp.status == .enabled
      }
  }

  private func set(_ value: Bool) {
    problem = nil
    do {
      if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    } catch { problem = error.localizedDescription }
    on = SMAppService.mainApp.status == .enabled
    if value && SMAppService.mainApp.status == .requiresApproval {
      problem = "Allow Sweetmac in System Settings → General → Login Items."
      SMAppService.openSystemSettingsLoginItems()
    }
  }
}

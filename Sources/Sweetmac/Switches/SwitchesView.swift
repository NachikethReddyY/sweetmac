import SwiftUI
import UniformTypeIdentifiers

/// The settings page: every switch, then keeping awake in detail.
struct SwitchesView: View {
  @ObservedObject private var switches = MacSwitches.shared
  @ObservedObject private var awake = KeepAwake.shared
  @ObservedObject private var brightness = ExtraBrightness.shared
  @ObservedObject private var keySounds = KeySounds.shared
  @State private var lock: LockDelay?
  @State private var trusted = AXIsProcessTrusted()

  var body: some View {
    Form {
      Section {
        ForEach(switches.available) { item in
          HStack(spacing: 10) {
            SwitchBadge(item: item, on: switches.on.contains(item))
            VStack(alignment: .leading, spacing: 1) {
              Text(item.rawValue)
              if let note = note(item) {
                Text(note).font(.caption).foregroundStyle(.secondary)
              }
            }
            Spacer()
            if item.momentary {
              Button(item == .saver ? "Start" : "Open") { switches.flip(item) }
            } else {
              Toggle(
                item.rawValue, isOn: Binding(get: { switches.on.contains(item) }, set: { _ in switches.flip(item) })
              ).toggleStyle(.switch).labelsHidden()
            }
          }
        }
        if let problem = switches.problem { Text(problem).font(.callout).foregroundStyle(.red) }
      }
      Section {
        LabeledContent("Stay awake for") {
          HStack {
            ForEach([15, 60, 120, 300], id: \.self) { minutes in
              Button(minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h") { awake.start(minutes: minutes) }
            }
            Button("Always") { awake.start() }
          }
        }
        if awake.on {
          LabeledContent(awake.timeLeft.map { "\($0) left" } ?? awake.status) { Button("Stop") { awake.stop() } }
        }
        Picker("Keep awake", selection: $awake.rules.displayMaySleep) {
          Text("The display and the Mac").tag(false)
          Text("The Mac only").tag(true)
        }
        Toggle("Stop on low battery", isOn: $awake.rules.stopOnLowBattery)
        if awake.rules.stopOnLowBattery {
          Stepper("Stop at \(awake.rules.batteryLimit)%", value: $awake.rules.batteryLimit, in: 5...80, step: 5)
        }
      } header: {
        Text("Keep Mac Awake")
      }
      Section {
        Toggle(
          "Keep running with the lid closed",
          isOn: Binding(get: { awake.lid != .off }, set: { awake.setLid($0) }))
        if awake.stuck {
          LabeledContent {
            Button("Restore Sleep…") { awake.restoreSleep() }
          } label: {
            Text("Sleep is still switched off on this Mac.").foregroundStyle(.red)
          }
        }
        if let problem = awake.problem { Text(problem).font(.callout).foregroundStyle(.red) }
        if let warning = lock?.warning {
          LabeledContent {
            Button("Lock Screen Settings") { NSWorkspace.shared.open(LockDelay.settings) }
          } label: {
            Text(warning).foregroundStyle(.orange)
          }
        }
      } header: {
        Text("Lid closed")
      } footer: {
        Text("Needs an administrator’s password, and lasts until this session ends; it starts one if none is running. A closed, busy Mac gets hot and drains its battery: keep it in the open, never in a bag. Choosing Lock Screen from the Apple menu still locks it.")
      }
      Section {
        Toggle("Move the pointer while I’m away", isOn: $awake.rules.nudge)
        if awake.rules.nudge {
          Picker("After being idle for", selection: $awake.rules.nudgeEvery) {
            ForEach([30, 60, 120, 240, 300, 600], id: \.self) { seconds in
              Text(seconds < 60 ? "\(seconds) seconds" : seconds == 60 ? "1 minute" : "\(seconds / 60) minutes")
                .tag(TimeInterval(seconds))
            }
          }
          if !trusted {
            LabeledContent {
              Button("Allow…") { Permission.accessibility.request {} }
            } label: {
              Text("Allow Sweetmac under Accessibility to move the pointer.").foregroundStyle(.red)
            }
          }
        }
      } footer: {
        Text("Only while the Mac is being kept awake: a point and back, never with a button held or the screen locked. Teams shows Away after about 5 idle minutes, so choose less.")
      }
      Section {
        Toggle("While plugged in", isOn: $awake.rules.whilePluggedIn)
        Toggle("While an external display is connected", isOn: $awake.rules.withExternalDisplay)
        ForEach(awake.rules.apps, id: \.self) { id in
          HStack {
            Text("While \(Self.name(id)) is open")
            Spacer()
            Button("Remove") { awake.rules.apps.removeAll { $0 == id } }
          }
        }
        Button("Add an App…", action: addApp)
      } header: {
        Text("Turn on by itself")
      } footer: {
        Text("These never turn on lid-closed mode.")
      }
      KeySoundsSettings()
      Section("Headphones and Speakers") {
        ForEach(switches.accessories) { accessory in
          LabeledContent(accessory.name) {
            Button(accessory.connected ? "Disconnect" : "Connect") { switches.toggle(accessory) }
          }
        }
        Button(switches.accessories.isEmpty ? "Show Paired Devices" : "Refresh") { switches.findAccessories() }
      }
    }
    .formStyle(.grouped)
    .onAppear { switches.refresh() }
    .task { await checkAccess() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      Task { await checkAccess() }
    }
    .onChange(of: keySounds.on) { switches.refresh() }
  }

  /// Both are changed in System Settings, so look again on coming back.
  private func checkAccess() async {
    trusted = AXIsProcessTrusted()
    lock = await Task.detached { AwakeSystem.lockDelay() }.value
  }

  private func note(_ item: MacSwitch) -> String? {
    switch item {
    case .awake: awake.status
    case .bright: brightness.status
    default: item.note
    }
  }

  private static func name(_ id: String) -> String {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension().lastPathComponent ?? id
  }

  private func addApp() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.application]
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier,
      !awake.rules.apps.contains(id)
    else { return }
    awake.rules.apps.append(id)
  }
}

private struct SwitchBadge: View {
  let item: MacSwitch
  let on: Bool

  var body: some View {
    Image(systemName: item.symbol).font(.system(size: 12, weight: .semibold))
      .foregroundStyle(on ? .white : .primary.opacity(0.75)).frame(width: 28, height: 28)
      .background(on ? Color.accentColor : Color.primary.opacity(0.08), in: Circle())
      .accessibilityHidden(true)
  }
}

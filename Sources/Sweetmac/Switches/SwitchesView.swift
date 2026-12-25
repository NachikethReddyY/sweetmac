import SwiftUI
import UniformTypeIdentifiers

/// The settings page: every switch, then keeping awake in detail.
struct SwitchesView: View {
  @ObservedObject private var switches = MacSwitches.shared
  @ObservedObject private var awake = KeepAwake.shared
  @ObservedObject private var brightness = ExtraBrightness.shared
  @ObservedObject private var keySounds = KeySounds.shared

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
      Section("Keep Awake") {
        LabeledContent("Stay awake for") {
          HStack {
            ForEach([15, 60, 120, 300], id: \.self) { minutes in
              Button(minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h") { awake.start(minutes: minutes) }
            }
            Button("Always") { awake.start() }
          }
        }
        Toggle("Let the display sleep", isOn: $awake.rules.displayMaySleep)
        Toggle("Stop at 20% battery", isOn: $awake.rules.stopOnLowBattery)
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
        Text("Closing the lid still sleeps the Mac: preventing that needs administrator rights.")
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
    .onChange(of: keySounds.on) { switches.refresh() }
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

/// Round toggles for the menu bar panel.
struct SwitchGrid: View {
  @ObservedObject private var switches = MacSwitches.shared
  @ObservedObject private var brightness = ExtraBrightness.shared

  var body: some View {
    VStack(spacing: 6) {
      grid
      if let problem = switches.problem {
        Text(problem).font(.system(size: 10)).foregroundStyle(.red).multilineTextAlignment(.center)
      }
    }
    .frame(maxWidth: .infinity)
    .onAppear { switches.refresh() }
  }

  private var grid: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 8) {
      ForEach(switches.available) { item in
        let on = switches.on.contains(item)
        Button { switches.flip(item) } label: {
          VStack(spacing: 3) {
            SwitchBadge(item: item, on: on)
            Text(item.short).font(.system(size: 9)).foregroundStyle(.secondary).multilineTextAlignment(.center)
              .lineLimit(2).frame(height: 24, alignment: .top)
          }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(item.rawValue).accessibilityLabel(item.rawValue)
        .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
  }
}

import SwiftUI
import UniformTypeIdentifiers

struct BackdropPage: View {
  @ObservedObject var controller: BackdropController
  @ObservedObject private var store: BackdropStore
  @State private var choosing: Target?
  @State private var picking = false

  /// Where a chosen app goes.
  private enum Target { case ignored, newGroup, group(BackdropGroup.ID) }

  @MainActor init() { self.init(controller: .shared) }

  init(controller: BackdropController) {
    self.controller = controller
    store = controller.store
  }

  var body: some View {
    Form {
      Section {
        BackdropSample(store: store).listRowInsets(EdgeInsets())
        HStack {
          Toggle(isOn: Binding(get: { controller.on }, set: { if $0 != controller.on { controller.toggle() } })) {
            Text("Soften the background")
            Text(hint)
          }
        }
      }
      look
      windows
      ignored
      groups
      shake
      Section {
        ForEach(controller.shortcuts, id: \.title) { ShortcutRow(title: $0.title, keys: $0.keys) }
        Toggle("Esc turns it off", isOn: $store.escape)
        if store.escape, !controller.trusted {
          LabeledContent {
            Button("Allow…") { Permission.accessibility.request {} }
          } label: {
            Text("Esc needs Accessibility")
            Text("The shortcut and the shake work without it.")
          }
        }
      } header: {
        Text("Keys")
      } footer: {
        Text("The app in front still gets the Esc key.")
      }
    }
    .formStyle(.grouped)
    .fileImporter(isPresented: $picking, allowedContentTypes: [.application]) { result in
      if let url = try? result.get(), let id = Bundle(url: url)?.bundleIdentifier { add(id) }
    }
    .fileDialogDefaultDirectory(URL(fileURLWithPath: "/Applications"))
  }

  private var hint: String {
    let keys = controller.shortcuts[0].keys.key.label
    guard store.shakes, !(store.toggleKey == .none && controller.orbitTakesPlain) else { return "Or press \(keys)." }
    return store.toggleKey == .none
      ? "Or press \(keys), or shake the pointer." : "Or press \(keys), or hold \(store.toggleKey.rawValue) and shake the pointer."
  }

  // MARK: Look

  private var look: some View {
    Section {
      Picker("Mode", selection: $store.mode) {
        ForEach(BackdropMode.allCases) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented)
      slider("Blur", "drop", \.blur)
      slider("Tint", "circle.lefthalf.filled", \.tint)
      slider("Grain", "circle.dotted", \.grain)
      Picker("Tint color", selection: $store.tint) {
        ForEach(BackdropTint.allCases) { Text($0.rawValue).tag($0) }
      }
      Picker("Blur style", selection: $store.blur) {
        ForEach(BackdropBlur.allCases) { Text($0.rawValue).tag($0) }
      }
      Toggle(isOn: $store.muted) {
        Text("Mute colors")
        Text("Washes the background with gray.")
      }
      Picker("Reveal", selection: $store.reveal) {
        ForEach(BackdropReveal.allCases) { Text($0.rawValue).tag($0) }
      }
      if store.reveal == .fade {
        LabeledContent("Fade time") {
          HStack {
            Slider(value: $store.duration, in: 0.1...1).accessibilityLabel("Fade time")
            Text("\(store.duration, format: .number.precision(.fractionLength(1))) s").monospacedDigit()
              .foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
          }.frame(maxWidth: 280)
        }
      }
    } header: {
      HStack {
        Text("Look")
        Spacer()
        if !store.isStandard {
          Button("Reset \(store.mode.rawValue)") { store.resetLook() }.controlSize(.small)
        }
      }
    } footer: {
      Text("Each mode remembers its own blur, tint and grain. With no blur the background only dims. Frosted uses the system material, which mixes in rather than blurring more or less.")
    }
  }

  private func slider(_ title: String, _ symbol: String, _ part: WritableKeyPath<BackdropLook, Double>) -> some View {
    LabeledContent {
      HStack {
        Slider(value: Binding(get: { store.look[keyPath: part] }, set: { store.look[keyPath: part] = $0 }), in: 0...1)
          .accessibilityLabel(title)
        Text(store.look[keyPath: part], format: .percent.precision(.fractionLength(0))).monospacedDigit()
          .foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
      }.frame(maxWidth: 280)
    } label: {
      Label(title, systemImage: symbol)
    }
  }

  // MARK: Windows

  private var windows: some View {
    Section("What stays clear") {
      Picker("In the app you are using", selection: $store.appWide) {
        Text("The front window").tag(false)
        Text("All its windows").tag(true)
      }
      Picker("With more than one screen", selection: $store.screens) {
        ForEach(BackdropScreens.allCases) { Text($0.rawValue).tag($0) }
      }
      Toggle("Soften the Stage Manager strip", isOn: $store.blursStrip)
    }
  }

  private var ignored: some View {
    Section {
      ForEach(store.ignored, id: \.self) { id in
        AppRow(id: id) { store.ignored.removeAll { $0 == id } }
      }
      HStack {
        adding("Add App", to: .ignored, except: store.ignored)
        if let recent = controller.recent, !store.ignored.contains(recent.id) {
          Button("Ignore \(recent.name)") { store.toggleIgnored(recent.id) }
        }
      }
    } header: {
      Text("Ignored apps")
    } footer: {
      Text("Their windows are never softened, and nothing is while one of them is in front.")
    }
  }

  private var groups: some View {
    Section {
      ForEach(store.groups) { group in
        HStack(spacing: 10) {
          HStack(spacing: -5) {
            ForEach(group.apps, id: \.self) { AppPicture(id: $0).frame(width: 24, height: 24) }
          }
          Text(group.apps.map(AppPicture.name).formatted(.list(type: .and))).lineLimit(1)
          Spacer()
          Menu {
            appMenu(.group(group.id), except: group.apps)
            Divider()
            ForEach(group.apps, id: \.self) { app in
              Button("Remove \(AppPicture.name(app))") { store.remove(app, from: group.id) }
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Change this group")
          Button("Remove group", systemImage: "minus.circle") { store.groups.removeAll { $0.id == group.id } }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
      }
      adding("New Group", to: .newGroup, except: [])
    } header: {
      Text("App groups")
    } footer: {
      Text("Apps in a group stay clear together, such as an editor and its simulator.")
    }
  }

  private func adding(_ title: String, to target: Target, except: [String]) -> some View {
    Menu(title) { appMenu(target, except: except) }.fixedSize()
  }

  @ViewBuilder private func appMenu(_ target: Target, except: [String]) -> some View {
    let running = NSWorkspace.shared.runningApplications
      .filter { $0.activationPolicy == .regular && !except.contains($0.bundleIdentifier ?? "") }
      .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
    ForEach(running, id: \.processIdentifier) { app in
      if let id = app.bundleIdentifier {
        Button(app.localizedName ?? id) {
          choosing = target
          add(id)
        }
      }
    }
    Divider()
    Button("Other…") {
      choosing = target
      picking = true
    }
  }

  private func add(_ id: String) {
    switch choosing {
    case .ignored: if !store.ignored.contains(id) { store.ignored.append(id) }
    case .newGroup: store.groups.append(BackdropGroup(apps: [id]))
    case .group(let group): store.add(id, to: group)
    case nil: break
    }
    choosing = nil
  }

  // MARK: Shake

  private var shake: some View {
    Section {
      Toggle("Shake the pointer", isOn: $store.shakes)
      if store.shakes {
        Picker("To turn it on or off, hold", selection: $store.toggleKey) {
          ForEach(ShakeKey.allCases) { Text($0.rawValue).tag($0) }
        }
        Picker("To peek, hold", selection: $store.peekKey) {
          Text("Don’t peek").tag(ShakeKey.none)
          ForEach(ShakeKey.allCases.filter { $0 != .none }) { Text($0.rawValue).tag($0) }
        }
        LabeledContent("Sensitivity") {
          Slider(value: $store.sensitivity, in: 0...1) {
            Text("Sensitivity")
          } minimumValueLabel: {
            Text("Low").font(.callout).foregroundStyle(.secondary)
          } maximumValueLabel: {
            Text("High").font(.callout).foregroundStyle(.secondary)
          }.labelsHidden().frame(maxWidth: 280)
        }
        if store.toggleKey == .none, controller.orbitTakesPlain {
          Label("Orbit already opens on every shake. Choose a key here, or set Orbit to shake only while dragging files.",
            systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
      }
    } header: {
      Text("Shake")
    } footer: {
      Text("Shake quickly from side to side with no button pressed. Peeking lasts until you let go of the key. Shaking while dragging files still belongs to Orbit and the converter.")
    }
  }
}

private struct ShortcutRow: View {
  let title: String
  @ObservedObject var keys: GlobalShortcut
  var body: some View {
    LabeledContent(title) { KeyRecorder(label: keys.key.label, register: keys.register) }
    if let problem = keys.problem { Text(problem).foregroundStyle(.red) }
  }
}

private struct AppPicture: View {
  let id: String
  var body: some View {
    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    Image(nsImage: url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application))
      .resizable().scaledToFit().accessibilityHidden(true)
  }
  static func name(_ id: String) -> String {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
      .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
  }
}

private struct AppRow: View {
  let id: String
  let remove: () -> Void
  var body: some View {
    HStack(spacing: 8) {
      AppPicture(id: id).frame(width: 22, height: 22)
      Text(AppPicture.name(id))
      Spacer()
      Button("Remove \(AppPicture.name(id))", systemImage: "minus.circle", action: remove)
        .labelStyle(.iconOnly).buttonStyle(.borderless)
    }
  }
}

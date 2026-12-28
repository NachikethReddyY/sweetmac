import SwiftUI

struct AppLauncherSettings: View {
  @State private var ring: Bool
  @ObservedObject private var utilities = UtilityStore.shared

  init(ring: Bool = false) { _ring = State(initialValue: ring) }

  var body: some View {
    VStack(spacing: 8) {
      Picker("Launcher", selection: $ring) {
        Text("Keyboard").tag(false)
        Text("App Ring").tag(true)
      }.pickerStyle(.segmented).labelsHidden().fixedSize()
      HStack {
        Spacer()
        UtilityFeatureToggle(tool: ring ? .appring : .appkeys, store: utilities)
      }.padding(.horizontal, 28)
      if ring { AppRingPage() } else { AppKeysPage() }
    }
  }
}

struct AppKeysPage: View {
  @ObservedObject var keys: AppKeys
  @ObservedObject private var hyper = HyperController.shared
  @ObservedObject private var store = UtilityStore.shared
  @State private var picking = false

  @MainActor init() { self.init(keys: .shared) }

  init(keys: AppKeys) { self.keys = keys }

  var body: some View {
    Form {
      if keys.needsAccess {
        Section {
          LabeledContent("Accessibility access is needed to use the key.") {
            Button("Allow…") { keys.requestAccess() }.primaryAction()
          }
        }
      }
      if let clash = keys.clash { Section { warning(clash) } }
      Section {
        Picker(selection: $keys.key) {
          ForEach(offered) { Text($0.rawValue).tag($0) }
        } label: {
          Text("Hold")
          if let note { Text(note) }
        }
        Toggle(isOn: $keys.hints) {
          Text("Show the letters")
          Text("A ring around the pointer, after holding the key for a moment.")
        }
        Picker("Pressing the letter of the app in front", selection: $keys.again) {
          ForEach(AppAgain.allCases) { Text($0.rawValue).tag($0) }
        }
        Toggle(isOn: $keys.searches) {
          Text("Type more letters to search")
          Text("The first letter goes to its app at once. Keep typing to find any app on this Mac, and let go to open it.")
        }
        if keys.hasLearned {
          LabeledContent("Remembers which app you meant") { Button("Forget") { keys.forgetLearned() } }
        }
      } header: {
        Text("Key")
      } footer: {
        Text("On its own, or with a key that has nothing to do here, it works as usual.")
      }
      Section {
        ForEach(keys.items) { AppKeysRow(keys: keys, item: $0) }
        Button("Add App…") { picking = true }
      } header: {
        Text("Letters")
      } footer: {
        Text("Open apps get a letter by themselves and keep it. An app with a letter you picked opens if it isn’t open yet.")
      }
      Section("While holding the key") {
        LabeledContent("Go to an app", value: "A – Z")
        LabeledContent("Give the front app a letter", value: "\(keys.key.otherName) A – Z")
        LabeledContent("Move between matches · Cancel", value: "← → Tab  esc")
        LabeledContent("Highlight", value: "Space")
        LabeledContent("Window switcher", value: "Tab")
        LabeledContent("Go to a desktop · Previous and next", value: "1 – 9  [ ]")
        LabeledContent("Move the front window to a desktop", value: "\(keys.key.otherName) 1 – 9")
      }
    }
    .formStyle(.grouped)
    .fileImporter(isPresented: $picking, allowedContentTypes: [.application], allowsMultipleSelection: true) { result in
      for url in (try? result.get()) ?? [] { keys.add(url) }
    }
    .fileDialogDefaultDirectory(URL(fileURLWithPath: "/Applications"))
  }

  /// Caps Lock only while Hyper Key has it, as it can’t be held without.
  private var offered: [AppKey] {
    AppKey.allCases.filter {
      $0 != .capsLock || keys.key == .capsLock || (store.isEnabled(.hyperkey) && hyper.trigger == .capsLock)
    }
  }

  private var note: String? {
    switch keys.key {
    case .rightOption: "The left ⌥ still types special characters."
    case .rightCommand: "The left ⌘ still does every shortcut. With the right one, letters go to apps."
    case .rightControl: "Many laptops don’t have this key."
    case .rightShift: "Use the left ⇧ for capitals."
    case .function: "In Keyboard settings, set “Press 🌐 key to” to Do Nothing."
    case .capsLock: "Shared with Hyper Key. Letters with an app go to it, and the rest still get ⌃⌥⇧⌘."
    case .controlOption, .controlCommand, .optionCommand:
      "Shortcuts on these keys stop working for letters that have an app, and for the keys listed below."
    }
  }

  @ViewBuilder private func warning(_ clash: AppKey.Clash) -> some View {
    switch clash {
    case .dial:
      LabeledContent {
        if let free = keys.freeDialKey {
          Button("Move Dial to \(free.rawValue)") { keys.moveDial() }
        }
      } label: {
        Text("Window Snap’s dial uses this key")
        Text("You picked it there, so App Keys is waiting. Move the dial, or choose another key below.")
      }
    case .dictation:
      LabeledContent {
        Button("Open Dictation") { open(.dictation) }
      } label: {
        Text("Dictation uses this key")
        Text("App Keys is waiting. Choose another key here or in Dictation.")
      }
    case .hyper:
      LabeledContent {
        Button("Open Hyper Key") { open(.hyperkey) }
      } label: {
        Text("Hyper Key uses this key")
        Text("App Keys is waiting. Choose another key here or in Hyper Key.")
      }
    case .needsHyper:
      LabeledContent {
        Button("Open Hyper Key") { open(.hyperkey) }
      } label: {
        Text("Caps Lock needs Hyper Key")
        Text("Turn on Hyper Key and set it to Caps Lock, or choose another key below.")
      }
    }
  }

  private func open(_ page: SuitePage) { NotificationCenter.default.post(name: .openPage, object: page) }
}

private struct AppKeysRow: View {
  let keys: AppKeys
  let item: AppRing.Item

  var body: some View {
    HStack(spacing: 8) {
      Image(nsImage: item.icon).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
      Text(item.name).lineLimit(1)
      if !item.running { Text("Not open").font(.caption).foregroundStyle(.secondary) }
      Spacer()
      Picker("Letter for \(item.name)", selection: Binding(
        get: { keys.chosen[item.id] ?? "auto" }, set: { keys.choose($0 == "auto" ? nil : $0, for: item.id) }
      )) {
        Text(automatic).tag("auto")
        Text("None").tag("")
        Divider()
        ForEach(Array("abcdefghijklmnopqrstuvwxyz").map(String.init), id: \.self) { Text($0.uppercased()).tag($0) }
      }.labelsHidden().fixedSize()
    }
  }

  private var automatic: String {
    guard keys.chosen[item.id] == nil else { return "Automatic" }
    return item.letter.map { "\($0.uppercased())  (Automatic)" } ?? "No letter left"
  }
}

/// On Window Snap's page, where the dial's key is chosen.
struct AppKeysDialNote: View {
  @ObservedObject private var keys = AppKeys.shared
  @ObservedObject private var windows = WindowController.shared
  @ObservedObject private var store = UtilityStore.shared

  var body: some View {
    if store.isEnabled(.appkeys) {
      if keys.clash == .dial {
        Text("App Keys uses \(keys.key.rawValue) too, and waits while the dial has it.").font(.callout).foregroundStyle(.secondary)
      } else if keys.key == .rightOption, windows.trigger != .rightOption {
        Text("Right Option belongs to App Keys, so the dial is on \(windows.trigger.rawValue).").font(.callout).foregroundStyle(.secondary)
      }
    }
  }
}

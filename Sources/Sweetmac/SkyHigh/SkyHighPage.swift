import SwiftUI

struct SkyHighPage: View {
  @ObservedObject var sky: SkyHigh
  @ObservedObject private var shortcut: GlobalShortcut
  /// What is wrong with Claude Code, once that is known.
  @State var problem: SkyProblem?
  @State private var picking = false

  @MainActor init() { self.init(sky: .shared) }

  init(sky: SkyHigh, problem: SkyProblem? = nil) {
    self.sky = sky
    shortcut = sky.shortcut
    _problem = State(initialValue: problem)
  }

  var body: some View {
    Form {
      if let problem {
        Section {
          HStack(spacing: 12) {
            SkyWarning(problem: problem)
            Spacer(minLength: 8)
            if problem == .notInstalled { Button("How to Install") { NSWorkspace.shared.open(SkyAgent.guide) } }
            Button("Check Again") { Task { await check() } }
          }
        }
      }
      Section {
        LabeledContent("Ask about the window in front") { KeyRecorder(label: shortcut.key.label, register: shortcut.register) }
        if let problem = shortcut.problem { Text(problem).foregroundStyle(.red) }
        Picker(selection: $sky.model) {
          ForEach(SkyModel.allCases) { Text($0.rawValue.capitalized).tag($0) }
        } label: {
          Text("Model")
          Text("Every question uses your Claude plan. Opus uses the most of it.")
        }
      } footer: {
        Text("Press the shortcut in any app and type a question. Claude can only look and answer. It can’t click, type, open files or run commands. Escape stops an answer or closes the panel.")
      }
      Section {
        Toggle(isOn: $sky.sendsPicture) {
          Text("Send a picture of the window")
          Text("Without it only the window’s text is sent. If an app shares little text, it is recognized from a picture on this Mac.")
        }
        ForEach(sky.missing) { permission in
          LabeledContent("Needs \(permission.rawValue)") {
            Button("Allow…") { permission.request { sky.checkPermissions() } }
          }
        }
        if sky.consented {
          LabeledContent("You allowed windows to go to Anthropic") { Button("Take Back") { sky.consented = false } }
        }
      } header: {
        Text("Privacy")
      } footer: {
        Text(SkyView.promise)
      }
      Section {
        ForEach(shown, id: \.id) { app in
          HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 20, height: 20)
              .accessibilityHidden(true)
            Text(app.name)
            Spacer()
            Button("Remove", systemImage: "minus.circle") { sky.unblock(app.id) }
              .labelStyle(.iconOnly).buttonStyle(.borderless).help("Remove").accessibilityLabel("Remove \(app.name)")
          }
        }
        Button("Add App…") { picking = true }
      } header: {
        Text("Blocked Apps")
      } footer: {
        Text(others.isEmpty
          ? "Sky High never reads these apps."
          : "Sky High never reads these apps. Also blocked if you install them: \(others.formatted(.list(type: .and))).")
      }
    }
    .formStyle(.grouped)
    .fileImporter(isPresented: $picking, allowedContentTypes: [.application], allowsMultipleSelection: true) { result in
      for url in (try? result.get()) ?? [] {
        if let id = Bundle(url: url)?.bundleIdentifier { sky.block(id) }
      }
    }
    .fileDialogDefaultDirectory(URL(fileURLWithPath: "/Applications"))
    .task {
      sky.checkPermissions()
      if problem == nil { await check() }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      sky.checkPermissions()
    }
  }

  private func check() async {
    guard Harness.claude.path != nil else { return problem = .notInstalled }
    problem = await SkyAgent.signedIn() == false ? .signedOut : nil
  }

  /// Blocked apps that are on this Mac.
  private var shown: [(id: String, name: String, path: String)] {
    sky.blocked.compactMap { id in
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map {
        (id, FileManager.default.displayName(atPath: $0.path), $0.path)
      }
    }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  private var others: [String] {
    let here = Set(shown.map(\.id))
    return Set(sky.blocked.filter { !here.contains($0) }.map { SkyBlocked.standard[$0] ?? $0 }).sorted()
  }
}

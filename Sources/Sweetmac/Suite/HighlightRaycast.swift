import SwiftUI

/// User-selected commands, opened by the installed Raycast app through its documented URL scheme.
struct HighlightRaycastCommand: Codable, Identifiable {
  static let key = "highlightRaycastCommands"
  static let bundleID = "com.raycast.macos"
  var id = UUID()
  var title: String
  var url: URL

  static func url(_ string: String) -> URL? {
    guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
      url.scheme?.lowercased() == "raycast", url.host?.lowercased() == "extensions",
      url.pathComponents.count == 4, url.user == nil, url.password == nil, url.port == nil
    else { return nil }
    return url
  }

  static func load(_ data: Data) -> [Self] {
    ((try? JSONDecoder().decode([Self].self, from: data)) ?? []).filter {
      Self.url($0.url.absoluteString) != nil
    }
  }

  @MainActor static func results(_ query: String) -> [FindResult] {
    let workspace = NSWorkspace.shared
    guard let app = workspace.urlForApplication(withBundleIdentifier: bundleID) else { return [] }
    let commands = load(UserDefaults.standard.data(forKey: key) ?? Data())
    return commands.filter { FindQuery.matches(query, $0.title, $0.url.path, "Raycast") }.prefix(6).map { command in
      FindResult(id: "raycast." + command.id.uuidString, section: .extensions, title: command.title,
        detail: "Raycast", symbol: "puzzlepiece.extension", tool: .general) {
        workspace.open([command.url], withApplicationAt: app, configuration: .init())
      }
    }
  }
}

struct HighlightRaycastSettings: View {
  @AppStorage(HighlightRaycastCommand.key) private var saved = Data()
  @State private var name = ""
  @State private var address = ""

  var body: some View {
    Section {
      ForEach(HighlightRaycastCommand.load(saved)) { command in
        LabeledContent(command.title) {
          Button("Remove", systemImage: "minus.circle") {
            save(HighlightRaycastCommand.load(saved).filter { $0.id != command.id })
          }.labelStyle(.iconOnly).buttonStyle(.borderless).accessibilityLabel("Remove \(command.title)")
        }
      }
      TextField("Command name", text: $name)
      TextField("Raycast command link", text: $address)
      Button("Add Command", action: add)
        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || HighlightRaycastCommand.url(address) == nil)
    } header: {
      Text("Raycast Commands")
    } footer: {
      Text("Use Copy Deeplink on a command in Raycast. Highlight sends it to the installed Raycast app when you select it.")
    }
  }

  private func add() {
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, let url = HighlightRaycastCommand.url(address) else { return }
    var commands = HighlightRaycastCommand.load(saved)
    commands.removeAll { $0.url == url }
    commands.append(.init(title: title, url: url))
    save(commands)
    name = ""
    address = ""
  }

  private func save(_ commands: [HighlightRaycastCommand]) {
    if let data = try? JSONEncoder().encode(commands) { saved = data }
  }
}

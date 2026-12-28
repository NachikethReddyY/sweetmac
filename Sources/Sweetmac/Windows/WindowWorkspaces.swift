import SwiftUI

struct WindowWorkspace: Codable, Identifiable {
  struct Entry: Codable {
    let bundle: String
    let title: String
    /// Position and size as fractions of the visible display, in AX coordinates.
    let frame: CGRect
  }

  var id = UUID()
  var name: String
  var entries: [Entry]
}

struct WindowWorkspaceSettings: View {
  @ObservedObject var shortcuts: WindowShortcuts
  @State private var name = ""
  @State private var message: String?
  @State private var saving = false

  var body: some View {
    Section {
      ForEach($shortcuts.workspaces) { $workspace in
        HStack {
          TextField("Workspace name", text: $workspace.name)
          WindowKeyField(shortcuts: shortcuts, command: .workspace(workspace.id))
          Button("Restore", systemImage: "arrow.counterclockwise") {
            shortcuts.restore(workspace)
          }
          .labelStyle(.iconOnly).help("Restore on this display")
          Button("Remove", systemImage: "minus.circle") {
            shortcuts.set(nil, for: .workspace(workspace.id))
            shortcuts.workspaces.removeAll { $0.id == workspace.id }
          }
          .labelStyle(.iconOnly).help("Remove workspace")
        }
      }
      HStack {
        TextField("Workspace name", text: $name)
        Button("Save Window Layout") {
          saving = true
          let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
          Task {
            message = await shortcuts.saveWorkspace(named: title)
            if message == nil { name = "" }
            saving = false
          }
        }.disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      if let message { Text(message).foregroundStyle(.secondary) }
    } header: {
      Text("Window Layouts")
    } footer: {
      Text("Save the visible windows on the display containing these settings. Restore moves matching open windows onto the display under the pointer.")
    }
  }
}

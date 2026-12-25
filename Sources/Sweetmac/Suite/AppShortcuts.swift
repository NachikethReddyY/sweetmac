import Carbon.HIToolbox
import SwiftUI

struct AppShortcut: Codable, Identifiable, Equatable {
  var id = UUID()
  let path: String
  var key: NoteShortcut?
  var url: URL { URL(fileURLWithPath: path) }
  var name: String { url.deletingPathExtension().lastPathComponent }
}

/// Keys that open an app, or bring it forward, from anywhere.
@MainActor final class AppShortcuts: ObservableObject {
  static let shared = AppShortcuts()
  nonisolated static let ids: ClosedRange<UInt32> = 200...249
  private static let key = "appShortcuts"

  @Published private(set) var apps: [AppShortcut]
  @Published private(set) var problem: String?
  private var held: [UInt32: (app: UUID, ref: EventHotKeyRef)] = [:]
  private let defaults: UserDefaults
  private var started = false
  var isFull: Bool { apps.count >= Self.ids.count }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    apps = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([AppShortcut].self, from: $0) } ?? []
  }

  func start() {
    started = true
    resume()
  }

  func add(_ url: URL) {
    let path = url.standardizedFileURL.path
    guard !isFull, !apps.contains(where: { $0.path == path }) else { return }
    apps.append(AppShortcut(path: path))
    save()
  }

  func remove(_ id: UUID) {
    release(id)
    apps.removeAll { $0.id == id }
    problem = nil
    save()
  }

  func register(_ key: NoteShortcut, for id: UUID) {
    guard let index = apps.firstIndex(where: { $0.id == id }) else { return }
    let old = apps[index].key
    release(id)
    apps[index].key = key
    guard claim(apps[index]) else {
      apps[index].key = old
      _ = claim(apps[index])
      problem = "\(key.label) is already in use. Choose another shortcut."
      return
    }
    problem = nil
    save()
  }

  func suspend() {
    held.values.forEach { UnregisterEventHotKey($0.ref) }
    held = [:]
  }

  func resume() {
    guard started else { return }
    let taken = apps.filter { !claim($0) }.compactMap { $0.key?.label }
    problem = taken.isEmpty ? nil : "Already in use: \(taken.joined(separator: ", "))"
  }

  func handle(_ id: UInt32) {
    guard let app = held[id]?.app, let found = apps.first(where: { $0.id == app }) else { return }
    AppIndex.open(found.url)
  }

  private func save() { defaults.set(try? JSONEncoder().encode(apps), forKey: Self.key) }

  private func release(_ id: UUID) {
    for (number, hold) in held where hold.app == id {
      UnregisterEventHotKey(hold.ref)
      held[number] = nil
    }
  }

  /// True when it has no keys to claim, or has them.
  private func claim(_ app: AppShortcut) -> Bool {
    guard started, let key = app.key, !held.values.contains(where: { $0.app == app.id }) else { return true }
    guard let number = Self.ids.first(where: { held[$0] == nil }) else { return false }
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(
      key.key, key.flags, EventHotKeyID(signature: 0x5357_4D43, id: number), GetApplicationEventTarget(), 0, &ref)
    guard status == noErr, let ref else { return false }
    held[number] = (app.id, ref)
    return true
  }
}

/// On the Settings page.
struct AppShortcutSettings: View {
  @ObservedObject var shortcuts = AppShortcuts.shared

  var body: some View {
    Section {
      ForEach(shortcuts.apps) { app in
        HStack(spacing: 8) {
          Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 20, height: 20)
          Text(app.name).lineLimit(1)
          Spacer()
          KeyRecorder(label: app.key?.label ?? "Record Shortcut") { shortcuts.register($0, for: app.id) }
          Button("Remove \(app.name)", systemImage: "minus.circle") { shortcuts.remove(app.id) }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
      }
      if let problem = shortcuts.problem { Text(problem).foregroundStyle(.red) }
      Button("Add App…", action: choose).disabled(shortcuts.isFull)
    } header: {
      Text("App Shortcuts")
    } footer: {
      Text("Opens the app, or brings it forward, from anywhere.")
    }
  }

  private func choose() {
    let panel = NSOpenPanel()
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.allowedContentTypes = [.application]
    panel.prompt = "Add"
    if panel.runModal() == .OK, let url = panel.url { shortcuts.add(url) }
  }
}

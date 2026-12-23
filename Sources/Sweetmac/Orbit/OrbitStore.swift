import AppKit

/// Something pinned around the pointer.
struct OrbitItem: Codable, Identifiable, Equatable {
  enum Kind: String, Codable { case folder, app, file, script, shortcut, airdrop, trash }
  var id = UUID()
  var kind: Kind
  /// A file path, or the name of a shortcut. Empty for AirDrop and the Trash.
  var path = ""
  var name: String
  var icon: String?

  static let airDrop = OrbitItem(kind: .airdrop, name: "AirDrop")
  static let trash = OrbitItem(kind: .trash, name: "Trash")

  var url: URL { URL(fileURLWithPath: path) }

  static let scripts: Set<String> = ["sh", "zsh", "command", "py", "rb", "scpt", "applescript"]

  static func pinning(_ url: URL) -> OrbitItem {
    var directory: ObjCBool = false
    FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)
    let kind: Kind
    if url.pathExtension.lowercased() == "app" {
      kind = .app
    } else if directory.boolValue {
      kind = .folder
    } else if scripts.contains(url.pathExtension.lowercased())
      || FileManager.default.isExecutableFile(atPath: url.path)
    {
      kind = .script
    } else {
      kind = .file
    }
    let name = kind == .app ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
    return OrbitItem(kind: kind, path: url.standardizedFileURL.path, name: name)
  }

  var image: NSImage {
    if let icon, let image = NSImage(contentsOfFile: icon) { return image }
    switch kind {
    case .folder, .app, .file, .script: return NSWorkspace.shared.icon(forFile: path)
    case .shortcut: return symbol("square.2.layers.3d.fill")
    case .airdrop: return symbol("dot.radiowaves.left.and.right")
    case .trash: return symbol("trash.fill")
    }
  }

  private func symbol(_ name: String) -> NSImage {
    NSImage(systemSymbolName: name, accessibilityDescription: self.name)?
      .withSymbolConfiguration(.init(pointSize: 26, weight: .medium).applying(.init(paletteColors: [.white])))
      ?? NSImage()
  }
}

@MainActor final class OrbitStore: ObservableObject {
  /// More than this would not fit round the pointer.
  static let limit = 12

  private struct Saved: Codable {
    var items: [OrbitItem]
    var hold: [String]
  }

  @Published var items: [OrbitItem] { didSet { save() } }
  /// Files set down in the middle, to be dragged out together. They stay where they are on disk.
  @Published var hold: [URL] { didSet { save() } }
  private let file: URL

  init(folder: URL = DockFiles.home.appendingPathComponent(".sweet/orbit", isDirectory: true)) {
    file = folder.appendingPathComponent("orbit.json")
    if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
      items = saved.items
      hold = saved.hold.map { URL(fileURLWithPath: $0) }
    } else {
      items =
        ["Downloads", "Desktop", "Documents"].map {
          .pinning(DockFiles.home.appendingPathComponent($0, isDirectory: true))
        } + [.airDrop, .trash]
      hold = []
    }
  }

  private func save() {
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try JSONEncoder().encode(Saved(items: items, hold: hold.map(\.path))).write(to: file, options: .atomic)
    } catch { NSLog("Orbit could not be saved: \(error.localizedDescription)") }
  }

  func add(_ item: OrbitItem) {
    guard items.count < Self.limit,
      !items.contains(where: { $0.kind == item.kind && $0.path == item.path })
    else { return }
    items.append(item)
  }

  func remove(_ id: UUID) { items.removeAll { $0.id == id } }

  /// Takes a dragged row to where another one is.
  @discardableResult func move(_ dragged: String?, to target: UUID) -> Bool {
    guard let from = items.firstIndex(where: { $0.id.uuidString == dragged }),
      let to = items.firstIndex(where: { $0.id == target }), from != to
    else { return false }
    var moved = items
    moved.insert(moved.remove(at: from), at: to)
    items = moved
    return true
  }

  func keep(_ urls: [URL]) {
    for url in urls.map(\.standardizedFileURL) where !hold.contains(url) { hold.append(url) }
  }

  /// Forgets held files that have since been moved or deleted.
  func prune() {
    let present = hold.filter { FileManager.default.fileExists(atPath: $0.path) }
    if present != hold { hold = present }
  }
}

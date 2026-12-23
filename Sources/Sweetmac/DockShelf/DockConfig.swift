import AppKit
import Combine

/// The kinds of widget a shelf can hold. To add one: add a case here, then draw it in
/// `DockWidgetView`. Its options, if any, go in `DockWidgetRow` in the settings.
enum DockWidgetKind: String, Codable, CaseIterable, Identifiable {
  case files, screenshots, downloads, folder, system, life, command
  var id: Self { self }

  var title: String {
    switch self {
    case .files: "File Shelf"
    case .screenshots: "Screenshots"
    case .downloads: "Downloads"
    case .folder: "Folder"
    case .system: "System Monitor"
    case .life: "Life Stats"
    case .command: "Command"
    }
  }

  var symbol: String {
    switch self {
    case .files: "tray.and.arrow.down"
    case .screenshots: "camera.viewfinder"
    case .downloads: "arrow.down.circle"
    case .folder: "folder"
    case .system: "gauge.with.dots.needle.50percent"
    case .life: "hourglass"
    case .command: "terminal"
    }
  }
}

/// One widget on a shelf. New options must stay optional so saved layouts keep loading.
struct DockWidget: Codable, Identifiable, Equatable {
  var id = UUID()
  var kind: DockWidgetKind
  var folder: String?
  var command: String?
  var interval: Int?
  /// System monitor figures switched off, by name. New figures therefore start on.
  var hiddenMetrics: [String]?
}

enum DockSide: String, CaseIterable { case left, right }

struct DockConfig: Codable, Equatable {
  var left = [DockWidget(kind: .files)]
  var right = [DockWidget(kind: .system), DockWidget(kind: .downloads)]
  var birthday: Date?
  var lifeYears = 80
  /// Extra room beside the Dock, for when its width is estimated too narrow.
  var gap = 8.0

  subscript(side: DockSide) -> [DockWidget] {
    get { side == .left ? left : right }
    set { if side == .left { left = newValue } else { right = newValue } }
  }
}

final class DockShelfStore: ObservableObject {
  static let shared = DockShelfStore()
  private static let configKey = "dockShelf.config.v1"
  private static let filesKey = "dockShelf.files.v1"
  private let defaults: UserDefaults

  @Published var config: DockConfig {
    didSet { defaults.set(try? JSONEncoder().encode(config), forKey: Self.configKey) }
  }
  /// References to shelved files. The originals are never copied, moved or deleted.
  @Published private(set) var files: [URL] = []
  private var bookmarks: [Data]

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    config = defaults.data(forKey: Self.configKey)
      .flatMap { try? JSONDecoder().decode(DockConfig.self, from: $0) } ?? DockConfig()
    bookmarks = defaults.array(forKey: Self.filesKey) as? [Data] ?? []
    refresh()
  }

  private static func resolve(_ bookmark: Data) -> URL? {
    var stale = false
    return try? URL(
      resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
      bookmarkDataIsStale: &stale)
  }

  /// Follows renamed and moved files. A file on an unmounted disk is hidden, not forgotten.
  func refresh() {
    let found = bookmarks.compactMap(Self.resolve).filter {
      FileManager.default.fileExists(atPath: $0.path)
    }
    if found != files { files = found }
  }

  func add(_ urls: [URL]) {
    var known = Set(bookmarks.compactMap(Self.resolve).map(\.standardizedFileURL.path))
    let new = urls.filter { $0.isFileURL && known.insert($0.standardizedFileURL.path).inserted }
    guard !new.isEmpty else { return }
    bookmarks.insert(contentsOf: new.compactMap { try? $0.bookmarkData() }, at: 0)
    save()
  }

  func remove(_ urls: [URL]) {
    let paths = Set(urls.map(\.standardizedFileURL.path))
    bookmarks.removeAll {
      Self.resolve($0).map { paths.contains($0.standardizedFileURL.path) } ?? false
    }
    save()
  }

  func clear() {
    bookmarks = []
    save()
  }

  private func save() {
    defaults.set(bookmarks, forKey: Self.filesKey)
    refresh()
  }
}

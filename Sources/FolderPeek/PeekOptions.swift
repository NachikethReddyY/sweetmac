import Foundation

public enum PeekMode: String { case grid, list }

public enum PeekColumn: String, CaseIterable, Identifiable {
  case name, modified, created, opened, added, size, kind, comments, tags, dimensions
  public var id: Self { self }

  var title: String {
    switch self {
    case .name: "Name"
    case .modified: "Date Modified"
    case .created: "Date Created"
    case .opened: "Date Last Opened"
    case .added: "Date Added"
    case .size: "Size"
    case .kind: "Kind"
    case .comments: "Comments"
    case .tags: "Tags"
    case .dimensions: "Dimensions"
    }
  }

  var width: CGFloat {
    switch self {
    case .name: 250
    case .modified, .created, .opened, .added: 158
    case .size: 74
    case .kind, .comments: 130
    case .tags: 100
    case .dimensions: 96
    }
  }

  /// Dates, sizes and dimensions are most useful with the latest or largest first.
  var startsAscending: Bool { [.name, .kind, .comments, .tags].contains(self) }

  /// An archive only records names, sizes and dates.
  var inArchives: Bool { [.name, .modified, .size, .kind].contains(self) }
}

/// How previews look. The app and the Quick Look extension each keep their own, because the
/// extension is sandboxed and can't share preferences without a provisioning profile.
@MainActor public final class PeekOptions: ObservableObject {
  public static let iconSizes = 40.0...160.0
  private let defaults: UserDefaults

  @Published public var mode: PeekMode { didSet { defaults.set(mode.rawValue, forKey: "peekMode") } }
  @Published public var columns: Set<PeekColumn> {
    didSet { defaults.set(columns.map(\.rawValue).sorted(), forKey: "peekColumns") }
  }
  @Published public var sort: PeekColumn { didSet { defaults.set(sort.rawValue, forKey: "peekSort") } }
  @Published public var ascending: Bool { didSet { defaults.set(ascending, forKey: "peekAscending") } }
  @Published public var foldersFirst: Bool { didSet { defaults.set(foldersFirst, forKey: "peekFoldersFirst") } }
  @Published public var showsHidden: Bool { didSet { defaults.set(showsHidden, forKey: "peekHidden") } }
  @Published public var showsPath: Bool { didSet { defaults.set(showsPath, forKey: "peekPath") } }
  @Published public var iconSize: Double { didSet { defaults.set(iconSize, forKey: "peekIconSize") } }

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    mode = defaults.string(forKey: "peekMode").flatMap(PeekMode.init) ?? .grid
    columns = defaults.stringArray(forKey: "peekColumns").map { Set($0.compactMap(PeekColumn.init)) }
      ?? [.modified, .size, .kind]
    sort = defaults.string(forKey: "peekSort").flatMap(PeekColumn.init) ?? .name
    ascending = defaults.object(forKey: "peekAscending") as? Bool ?? true
    foldersFirst = defaults.object(forKey: "peekFoldersFirst") as? Bool ?? true
    showsHidden = defaults.bool(forKey: "peekHidden")
    showsPath = defaults.object(forKey: "peekPath") as? Bool ?? true
    let size = defaults.object(forKey: "peekIconSize") as? Double ?? 72
    iconSize = size.isFinite ? min(max(size, Self.iconSizes.lowerBound), Self.iconSizes.upperBound) : 72
  }

  func toggle(_ column: PeekColumn) {
    guard column != .name else { return }
    if columns.remove(column) == nil { columns.insert(column) }
  }

  /// Choosing the column already sorted by turns it around.
  func order(by column: PeekColumn) {
    if sort == column { ascending.toggle() } else {
      ascending = column.startsAscending
      sort = column
    }
  }
}

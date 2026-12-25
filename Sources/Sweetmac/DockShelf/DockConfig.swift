import AppKit
import Combine

/// The kinds of widget a shelf can hold. To add one: add a case here, then draw it in
/// `DockWidgetView`. Its options, if any, go in `DockWidgetRow` in the settings.
enum DockWidgetKind: String, Codable, CaseIterable, Identifiable {
  case files, screenshots, downloads, folder, system, life, command, clock, music, actions, activities, stack, calendar
  /// Saved layouts know this one by its first name.
  case desktops = "modes"
  var id: Self { self }

  /// Those that can be added. The player stands on the Dock instead, and only older layouts name it.
  static let offered = allCases.filter { $0 != .music }

  var title: String {
    switch self {
    case .files: "File Shelf"
    case .screenshots: "Screenshots"
    case .downloads: "Downloads"
    case .folder: "Folder"
    case .system: "System Monitor"
    case .life: "Life Stats"
    case .command: "Command"
    case .clock: "Clock"
    case .music: "Player"
    case .actions: "Quick Actions"
    case .activities: "Live Activities"
    case .stack: "Smart Card"
    case .calendar: "Calendar"
    case .desktops: "Desktops & Tiling"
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
    case .clock: "clock.fill"
    case .music: "music.note"
    case .actions: "bolt.circle"
    case .activities: "waveform.path.ecg"
    case .stack: "square.stack.fill"
    case .calendar: "calendar"
    case .desktops: "rectangle.3.group"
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
  /// The essentials sit left of the Dock and everything to do with files sits right of it.
  var left = [
    DockWidget(kind: .clock), DockWidget(kind: .system), DockWidget(kind: .desktops),
  ]
  var right = [DockWidget(kind: .stack), DockWidget(kind: .files), DockWidget(kind: .downloads)]
  var birthday: Date?
  var lifeYears = 80
  /// Extra room beside the Dock, for when its width is estimated too narrow.
  var gap = 8.0
  /// The player standing on the Dock. Nil, as in older layouts, means yes.
  var dockPlayer: Bool?
  var showsDockPlayer: Bool { dockPlayer ?? true }
  /// Each widget on its own piece of glass. Nil, as in older layouts, means yes.
  var separate: Bool?

  /// The Smart Card's cards, most important first, and those switched off. Optional so older
  /// layouts load.
  var cardOrder: [StackCard]?
  var cardsOff: [StackCard]?
  var cards: [StackCard] { cardOrder ?? [] }
  var off: Set<StackCard> { Set(cardsOff ?? []) }

  var hasStack: Bool { (left + right).contains { $0.kind == .stack } }
  var hasPlayer: Bool {
    (left + right).contains { $0.kind == .music } || (hasStack && !off.contains(.player))
  }
  var hasCalendar: Bool { (left + right).contains { $0.kind == .calendar } }
  var hasDesktops: Bool { (left + right).contains { $0.kind == .desktops } }
  var hasActivities: Bool { hasStack || (left + right).contains { $0.kind == .activities } }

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

  /// Moves a layout saved before to files on the right and the essentials on the left, once.
  func arrange() {
    let done = "dockShelf.arranged.v2"
    guard !defaults.bool(forKey: done) else { return }
    defaults.set(true, forKey: done)
    let files: Set<DockWidgetKind> = [.files, .screenshots, .downloads, .folder]
    let all = config.left + config.right
    var essentials = all.filter { !files.contains($0.kind) }
    if !essentials.contains(where: { $0.kind == .music }) { essentials.append(DockWidget(kind: .music)) }
    var next = config
    next.left = essentials
    next.right = all.filter { files.contains($0.kind) }
    config = next
  }

  /// Adds the clock and Live Activities to a layout saved before they existed, once.
  func addExtras() {
    let done = "dockShelf.extras.v1"
    guard !defaults.bool(forKey: done) else { return }
    defaults.set(true, forKey: done)
    let present = Set((config.left + config.right).map(\.kind))
    var next = config
    let lead: [DockWidgetKind] = [.clock]
    next.left.insert(contentsOf: lead.filter { !present.contains($0) }.map { DockWidget(kind: $0) }, at: 0)
    if !present.contains(.activities) {
      let index = next.left.firstIndex { $0.kind == .music } ?? next.left.endIndex
      next.left.insert(DockWidget(kind: .activities), at: index)
    }
    config = next
  }

  /// Puts the desktops beside the Dock on a shelf saved before there were any, once. It goes on the right,
  /// where the lists of files have room to give.
  func addDesktops() {
    let done = "dockShelf.modes.v1"
    guard !defaults.bool(forKey: done) else { return }
    defaults.set(true, forKey: done)
    guard !config.hasDesktops else { return }
    config.right.insert(DockWidget(kind: .desktops), at: 0)
  }

  /// Takes off the Quick Actions that were added by default, once. They repeated the menu bar.
  func dropActions() {
    let done = "dockShelf.noActions.v1"
    guard !defaults.bool(forKey: done) else { return }
    defaults.set(true, forKey: done)
    var next = config
    next.left.removeAll { $0.kind == .actions }
    next.right.removeAll { $0.kind == .actions }
    config = next
  }

  /// Moves the player to the right of the Dock, beside the desktops, once.
  func movePlayer() {
    let done = "dockShelf.playerRight.v1"
    guard !defaults.bool(forKey: done) else { return }
    defaults.set(true, forKey: done)
    guard let player = config.left.first(where: { $0.kind == .music }) else { return }
    var next = config
    next.left.removeAll { $0.kind == .music }
    let after = next.right.firstIndex { $0.kind == .desktops }.map { $0 + 1 } ?? 0
    next.right.insert(player, at: after)
    config = next
  }

  /// Puts the desktops left of the Dock and the player right of it, once.
  func swapSides() {
    let done = "dockShelf.sides.v1"
    guard !defaults.bool(forKey: done) else { return }
    defaults.set(true, forKey: done)
    var next = config
    if let desktops = (next.left + next.right).first(where: { $0.kind == .desktops }) {
      next.left.removeAll { $0.kind == .desktops }
      next.right.removeAll { $0.kind == .desktops }
      next.left.append(desktops)
    }
    if let player = next.left.first(where: { $0.kind == .music }) {
      next.left.removeAll { $0.kind == .music }
      next.right.insert(player, at: 0)
    }
    config = next
  }

  func setCard(_ card: StackCard, shown: Bool) {
    var off = config.off
    if shown { off.remove(card) } else { off.insert(card) }
    config.cardsOff = StackCard.allCases.filter(off.contains)
  }

  func moveCard(_ card: StackCard, by: Int) {
    var order = StackRules.priority(config.cards)
    guard let at = order.firstIndex(of: card), order.indices.contains(at + by) else { return }
    order.swapAt(at, at + by)
    config.cardOrder = order
  }

  func promote(_ card: StackCard) {
    config.cardOrder = [card] + StackRules.priority(config.cards).filter { $0 != card }
  }

  /// Gathers the player and Live Activities into the Smart Card, where the player was, once.
  func addStack() {
    let done = "dockShelf.stack.v1"
    guard !defaults.bool(forKey: done) else { return }
    defaults.set(true, forKey: done)
    let gathered: Set<DockWidgetKind> = [.music, .activities]
    guard !config.hasStack, (config.left + config.right).contains(where: { gathered.contains($0.kind) }) else { return }
    var next = config
    let at = next.right.firstIndex { $0.kind == .music } ?? 0
    next.left.removeAll { gathered.contains($0.kind) }
    next.right.removeAll { gathered.contains($0.kind) }
    next.right.insert(DockWidget(kind: .stack), at: min(at, next.right.count))
    config = next
  }

  /// Takes the player off the shelves and stands it on the Dock, once. Someone who had switched
  /// it off keeps it off. The Smart Card can be told to show it again.
  func standPlayerOnDock() {
    let done = "dockShelf.playerOnDock.v1"
    guard !defaults.bool(forKey: done) else { return }
    defaults.set(true, forKey: done)
    var next = config
    let onShelf = (next.left + next.right).contains { $0.kind == .music }
    if !onShelf && next.hasStack && next.off.contains(.player) { next.dockPlayer = false }
    next.left.removeAll { $0.kind == .music }
    next.right.removeAll { $0.kind == .music }
    next.cardsOff = StackCard.allCases.filter { $0 == .player || next.off.contains($0) }
    config = next
  }

  private func save() {
    defaults.set(bookmarks, forKey: Self.filesKey)
    refresh()
  }
}

import Foundation

/// A named set of apps that is brought out together, like a desktop of its own.
struct Desktop: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  /// Optional so that desktops saved before there were icons still load.
  var symbol: String?
  /// Bundle identifiers of the apps that were on it when it was last left.
  var apps: [String] = []
  /// The one that was in front.
  var front: String?
  /// Whether its apps' notifications show on the shelf. Optional so older saves load.
  var alerts: Bool?
}

@MainActor final class DesktopStore: ObservableObject {
  static let limit = 6
  static let symbols: [(name: String, symbol: String)] = [
    ("Work", "briefcase.fill"), ("Code", "chevron.left.forwardslash.chevron.right"), ("Personal", "house.fill"),
    ("Chat", "bubble.left.and.bubble.right.fill"), ("Social", "person.2.fill"), ("Writing", "pencil.line"), ("Design", "paintbrush.fill"),
    ("Media", "play.rectangle.fill"), ("Study", "book.fill"), ("Other", "square.grid.2x2.fill"),
  ]
  private static let key = "desktops.v1"
  private static let currentKey = "desktops.current"
  private let defaults: UserDefaults

  @Published private(set) var desktops: [Desktop] {
    didSet { defaults.set(try? JSONEncoder().encode(desktops), forKey: Self.key) }
  }
  @Published private(set) var current: UUID {
    didSet { defaults.set(current.uuidString, forKey: Self.currentKey) }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    var saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Desktop].self, from: $0) } ?? []
    if saved.isEmpty { saved = [Desktop(name: "1"), Desktop(name: "2")] }
    // Plain numbers get a name and an icon to start from.
    for (index, start) in [("Work", "briefcase.fill"), ("Personal", "house.fill")].enumerated()
    where index < saved.count && saved[index].symbol == nil && saved[index].name == "\(index + 1)" {
      saved[index].name = start.0
      saved[index].symbol = start.1
    }
    desktops = saved
    let last = defaults.string(forKey: Self.currentKey).flatMap(UUID.init)
    current = saved.first { $0.id == last }?.id ?? saved[0].id
    defaults.set(try? JSONEncoder().encode(saved), forKey: Self.key)
  }

  var active: Desktop? { desktops.first { $0.id == current } }

  /// Remembers what is showing on the current desktop.
  func remember(apps: [String], front: String?) {
    guard let index = desktops.firstIndex(where: { $0.id == current }) else { return }
    var next = desktops[index]
    next.apps = apps
    next.front = front.flatMap { apps.contains($0) ? $0 : nil }
    if next != desktops[index] { desktops[index] = next }
  }

  /// Leaves the current desktop, remembering what is on it, for another. Returns the one to show.
  func go(to id: UUID, showing apps: [String], front: String?) -> Desktop? {
    guard id != current, let target = desktops.first(where: { $0.id == id }) else { return nil }
    remember(apps: apps, front: front)
    current = id
    return target
  }

  @discardableResult func add() -> Desktop? {
    guard desktops.count < Self.limit else { return nil }
    let used = Set(desktops.map(\.name))
    let kind = Self.symbols.first { !used.contains($0.name) } ?? Self.symbols[Self.symbols.count - 1]
    let next = Desktop(name: kind.name, symbol: kind.symbol)
    desktops.append(next)
    return next
  }

  func rename(_ id: UUID, to name: String) {
    guard let index = desktops.firstIndex(where: { $0.id == id }) else { return }
    desktops[index].name = String(name.prefix(16))
  }

  func setSymbol(_ symbol: String, of id: UUID) {
    guard let index = desktops.firstIndex(where: { $0.id == id }) else { return }
    desktops[index].symbol = symbol
  }

  func setAlerts(_ on: Bool, of id: UUID) {
    guard let index = desktops.firstIndex(where: { $0.id == id }) else { return }
    desktops[index].alerts = on
  }

  /// Puts an app on one desktop and takes it off every other.
  func move(_ app: String, to id: UUID) {
    guard desktops.contains(where: { $0.id == id }) else { return }
    desktops = desktops.map {
      var desktop = $0
      desktop.apps.removeAll { $0 == app }
      if desktop.front == app { desktop.front = nil }
      if desktop.id == id {
        desktop.apps.append(app)
        desktop.front = app
      }
      return desktop
    }
  }

  /// Removes any desktop but the only one. Apps that are on no other desktop move to where you
  /// end up, so none is left hidden with no way back: the desktop you are on, or, if that is the
  /// one going, the one before it. Returns where you end up.
  @discardableResult func remove(_ id: UUID) -> Desktop? {
    guard desktops.count > 1, let index = desktops.firstIndex(where: { $0.id == id }) else { return nil }
    var next = desktops
    let gone = next.remove(at: index)
    let destination = id == current ? max(0, index - 1) : next.firstIndex { $0.id == current } ?? 0
    let elsewhere = Set(next.flatMap(\.apps))
    next[destination].apps += gone.apps.filter { !elsewhere.contains($0) }
    desktops = next
    current = next[destination].id
    return next[destination]
  }
}

import CoreGraphics
import Foundation

/// A named set of apps and windows that is brought out together, like a desktop of its own.
struct Desktop: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  /// Optional so that desktops saved before there were icons still load.
  var symbol: String?
  /// Bundle identifiers of the apps that were on it when it was last left.
  var apps: [String] = []
  /// The one that was in front.
  var front: String?
  /// The window that was in front. Optional so older saves load.
  var frontWindow: CGWindowID?
  /// Whether its apps' notifications show on the shelf. Optional so older saves load.
  var alerts: Bool?

  mutating func leave(_ app: String) {
    apps.removeAll { $0 == app }
    guard front == app else { return }
    front = nil
    frontWindow = nil
  }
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
  private static let windowsKey = "desktops.windows"
  private static let pinsKey = "desktops.pins"
  private static let everywhereKey = "desktops.everywhere"
  private let defaults: UserDefaults

  @Published private(set) var desktops: [Desktop] {
    didSet { defaults.set(try? JSONEncoder().encode(desktops), forKey: Self.key) }
  }
  @Published private(set) var current: UUID {
    didSet { defaults.set(current.uuidString, forKey: Self.currentKey) }
  }

  /// Which desktop each window is on. Not published, as frames change all the time.
  var windows: [DesktopWindow]
  /// Apps put on a desktop as a whole. They open there.
  private(set) var pins: [String: UUID] {
    didSet { defaults.set(pins.mapValues(\.uuidString), forKey: Self.pinsKey) }
  }
  /// Apps that show on every desktop.
  @Published private(set) var everywhere: Set<String> {
    didSet { defaults.set(everywhere.sorted(), forKey: Self.everywhereKey) }
  }
  private var saved: [DesktopWindow]

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    windows = defaults.data(forKey: Self.windowsKey).flatMap { try? JSONDecoder().decode([DesktopWindow].self, from: $0) } ?? []
    self.saved = windows
    pins = (defaults.dictionary(forKey: Self.pinsKey) as? [String: String] ?? [:]).compactMapValues(UUID.init)
    everywhere = Set(defaults.stringArray(forKey: Self.everywhereKey) ?? [])
    var start = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Desktop].self, from: $0) } ?? []
    if start.isEmpty { start = [Desktop(name: "1"), Desktop(name: "2")] }
    // Plain numbers get a name and an icon to start from.
    for (index, kind) in [("Work", "briefcase.fill"), ("Personal", "house.fill")].enumerated()
    where index < start.count && start[index].symbol == nil && start[index].name == "\(index + 1)" {
      start[index].name = kind.0
      start[index].symbol = kind.1
    }
    desktops = start
    let last = defaults.string(forKey: Self.currentKey).flatMap(UUID.init)
    current = start.first { $0.id == last }?.id ?? start[0].id
    defaults.set(try? JSONEncoder().encode(start), forKey: Self.key)
  }

  var active: Desktop? { desktops.first { $0.id == current } }

  /// Writes the windows down. `now` waits until they are, for just before some are moved.
  func saveWindows(now: Bool = false) {
    guard windows != saved else { return }
    saved = windows
    defaults.set(try? JSONEncoder().encode(windows), forKey: Self.windowsKey)
    if now { defaults.synchronize() }
  }

  /// Remembers what is showing on the current desktop.
  func remember(apps: [String], front: String?, window: CGWindowID? = nil) {
    guard let index = desktops.firstIndex(where: { $0.id == current }) else { return }
    var next = desktops[index]
    next.apps = apps
    next.front = front.flatMap { apps.contains($0) ? $0 : nil }
    next.frontWindow = window
    if next != desktops[index] { desktops[index] = next }
  }

  /// Leaves the current desktop, remembering what is on it, for another. Returns the one to show.
  func go(to id: UUID, showing apps: [String], front: String?, window: CGWindowID? = nil) -> Desktop? {
    guard id != current, let target = desktops.first(where: { $0.id == id }) else { return nil }
    remember(apps: apps, front: front, window: window)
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

  func setEverywhere(_ on: Bool, _ app: String) {
    if on { everywhere.insert(app) } else { everywhere.remove(app) }
  }

  /// Puts one window, and the tabs behind it, on a desktop.
  func move(window: CGWindowID, to id: UUID) {
    guard window != 0, desktops.contains(where: { $0.id == id }),
      let app = windows.first(where: { $0.id == window && $0.pid != 0 && $0.desktop != id })?.app
    else { return }
    DesktopRules.move(window, to: id, in: &windows)
    let homes = Set(windows.filter { $0.app == app && $0.pid != 0 }.map(\.desktop))
    desktops = desktops.map {
      var desktop = $0
      if desktop.id == id {
        if !desktop.apps.contains(app) { desktop.apps.append(app) }
        desktop.front = app
        desktop.frontWindow = window
      } else {
        if desktop.frontWindow == window { desktop.frontWindow = nil }
        if !homes.contains(desktop.id) { desktop.leave(app) }
      }
      return desktop
    }
    saveWindows()
  }

  /// Puts an app and all its windows on one desktop and takes it off every other.
  func move(_ app: String, to id: UUID) {
    guard desktops.contains(where: { $0.id == id }) else { return }
    pins[app] = id
    if everywhere.contains(app) { everywhere.remove(app) }
    for at in windows.indices where windows[at].app == app { windows[at].desktop = id }
    desktops = desktops.map {
      var desktop = $0
      desktop.leave(app)
      if desktop.id == id {
        desktop.apps.append(app)
        desktop.front = app
        desktop.frontWindow = nil
      }
      return desktop
    }
    saveWindows()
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
    let end = next[destination].id
    for window in windows where window.desktop == id && window.pid != 0 && !next[destination].apps.contains(window.app) {
      next[destination].apps.append(window.app)
    }
    for at in windows.indices where windows[at].desktop == id { windows[at].desktop = end }
    pins = pins.mapValues { $0 == id ? end : $0 }
    desktops = next
    current = end
    saveWindows()
    return next[destination]
  }
}

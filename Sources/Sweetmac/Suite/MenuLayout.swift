import Foundation

/// How much of the panel's four-column grid a tile takes.
enum TileSize: String, Codable, CaseIterable {
  case small, wide, large, full

  var columns: Int { self == .small ? 1 : self == .full ? 4 : 2 }
  var rows: Int { self == .large ? 2 : 1 }

  var label: String {
    switch self {
    case .small: "Small"
    case .wide: "Wide"
    case .large: "Large"
    case .full: "Full width"
    }
  }
}

/// Which tiles the menu bar panel shows, in what order and how big. Tiles whose utility is off stay
/// in the list, unshown, so they come back where they were.
struct MenuLayout: Codable, Equatable {
  struct Item: Codable, Equatable, Identifiable {
    var id: String
    var size: TileSize
  }

  struct Cell: Equatable {
    var column: Int
    var row: Int
    var columns: Int
    var rows: Int
  }

  static let columns = 4
  static let key = "menuLayout.v1"

  var items: [Item]

  /// The tiles that can be drawn now, each at a size it supports.
  func shown(_ available: [String: [TileSize]]) -> [Item] {
    items.compactMap { item in
      guard let sizes = available[item.id], let first = sizes.first else { return nil }
      return Item(id: item.id, size: sizes.contains(item.size) ? item.size : first)
    }
  }

  func contains(_ id: String) -> Bool { items.contains { $0.id == id } }

  mutating func add(_ id: String, size: TileSize) {
    guard !contains(id) else { return }
    items.append(Item(id: id, size: size))
  }

  mutating func remove(_ id: String) { items.removeAll { $0.id == id } }

  /// The next of the sizes the tile supports, wrapping round.
  mutating func resize(_ id: String, among sizes: [TileSize]) {
    guard !sizes.isEmpty, let index = items.firstIndex(where: { $0.id == id }) else { return }
    let current = sizes.firstIndex(of: items[index].size) ?? 0
    items[index].size = sizes[(current + 1) % sizes.count]
  }

  /// Takes the other tile's place: after it when moving down the list, before it when moving up.
  mutating func move(_ id: String, onto other: String) {
    guard id != other, let from = items.firstIndex(where: { $0.id == id }),
      let to = items.firstIndex(where: { $0.id == other })
    else { return }
    items.insert(items.remove(at: from), at: to)
  }

  /// Each tile goes in the first gap that holds it, reading left to right, top to bottom.
  static func pack(_ items: [Item]) -> (cells: [String: Cell], rows: Int) {
    var taken: Set<Int> = []
    var cells: [String: Cell] = [:]
    var rows = 0
    for item in items {
      let (width, height) = (item.size.columns, item.size.rows)
      var row = 0
      search: while true {
        for column in 0...(columns - width) {
          let wanted = (row..<row + height).flatMap { y in (column..<column + width).map { y * columns + $0 } }
          if taken.isDisjoint(with: wanted) {
            taken.formUnion(wanted)
            cells[item.id] = Cell(column: column, row: row, columns: width, rows: height)
            rows = max(rows, row + height)
            break search
          }
        }
        row += 1
      }
    }
    return (cells, rows)
  }

  /// What a Mac shows before its owner changes anything. The rest waits in the gallery.
  static func standard(_ available: [String: [TileSize]]) -> MenuLayout {
    let wanted: [(String, TileSize)] = [
      ("action.clipboard", .wide), ("action.quick note", .small), ("action.ask", .small),
      ("capture", .full),
      ("focus", .large), ("playing", .large),
      ("switch.awake", .small), ("switch.dark", .small), ("switch.night", .small), ("switch.mute", .small),
      ("brightness", .full), ("volume", .full),
      ("timers", .wide), ("battery", .wide),
      ("calendar", .full),
    ]
    var items = wanted.filter { available[$0.0] != nil }.map { Item(id: $0.0, size: $0.1) }
    // Half of a pair on its own takes the whole row.
    for (one, other) in [("focus", "playing"), ("playing", "focus"), ("timers", "battery"), ("battery", "timers")]
    where available[one] == nil {
      if let index = items.firstIndex(where: { $0.id == other }) {
        items[index].size = other == "playing" ? .full : .wide
      }
    }
    return MenuLayout(items: items)
  }

  static func load(_ defaults: UserDefaults) -> MenuLayout? {
    guard let data = defaults.data(forKey: key), var layout = try? JSONDecoder().decode(MenuLayout.self, from: data)
    else { return nil }
    var seen: Set<String> = []
    layout.items = layout.items.filter { seen.insert($0.id).inserted }
    return layout
  }

  func save(_ defaults: UserDefaults) {
    defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
  }
}

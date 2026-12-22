import AppKit
import Combine
import Foundation
import SQLite3

struct SmartNote: Identifiable, Equatable {
  let id: UUID
  var text: String
  var name: String = ""
  var pinned = false
  var snippet = false
  var modified = Date()
  var title: String {
    if !name.isEmpty { return name }
    let heading = text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(90)) } ?? ""
    let clean = heading.trimmingCharacters(in: CharacterSet(charactersIn: " #\t*_"))
    return clean.isEmpty ? "Untitled" : clean
  }
}

struct ExchangeTable: Codable {
  let base: String
  let date: String
  var rates: [String: Double]

  static func parse(_ data: Data) throws -> Self {
    var table = try JSONDecoder().decode(Self.self, from: data)
    guard table.base == "USD", table.rates["EUR"] != nil,
      table.date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
      table.rates.values.allSatisfy({ $0.isFinite && $0 > 0 })
    else { throw URLError(.cannotParseResponse) }
    table.rates["USD"] = 1
    return table
  }

  // Frankfurter reference rates for first use without an internet connection.
  static let bundled = ExchangeTable(
    base: "USD", date: "2026-12-18",
    rates: [
      "USD": 1, "AUD": 1.546, "BRL": 5.6756, "CAD": 1.4437, "CHF": 0.86818, "CNY": 6.7038,
      "CZK": 22.889,
      "DKK": 6.9839, "EUR": 0.93423, "GBP": 0.78146, "HKD": 7.8352, "HUF": 341.65, "IDR": 18420,
      "ILS": 3.3173, "INR": 92.31, "ISK": 127.43, "JPY": 161.5, "KRW": 1345.05, "MXN": 19.9888,
      "MYR": 4.186, "NOK": 9.9963, "NZD": 1.8674, "PHP": 64.144, "PLN": 4.1464, "RON": 4.9979,
      "SEK": 10.5409, "SGD": 1.3017, "THB": 34.2, "TRY": 51.417, "ZAR": 17.7201,
    ])
}

private final class NoteDatabase {
  private var handle: OpaquePointer?
  let url: URL

  init(directory: URL) throws {
    let manager = FileManager.default
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    url = directory.appendingPathComponent("notes.sqlite")
    guard sqlite3_open(url.path, &handle) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    sqlite3_busy_timeout(handle, 1000)
    try run("PRAGMA secure_delete = ON")
    try run(
      "CREATE TABLE IF NOT EXISTS notes (id TEXT PRIMARY KEY, body TEXT NOT NULL, name TEXT, pinned INTEGER, snippet INTEGER, modified REAL)"
    )
    try run("CREATE TABLE IF NOT EXISTS metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
  }
  deinit { sqlite3_close(handle) }

  private func run(
    _ sql: String, _ parameters: [String] = [], row: ((OpaquePointer) -> Void)? = nil
  ) throws {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
      throw CocoaError(.fileReadCorruptFile)
    }
    defer { sqlite3_finalize(statement) }
    for (offset, value) in parameters.enumerated() {
      guard
        sqlite3_bind_text(
          statement, Int32(offset + 1), value, Int32(value.utf8.count),
          unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
      else { throw CocoaError(.fileWriteUnknown) }
    }
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_ROW: row?(statement)
      case SQLITE_DONE: return
      case SQLITE_FULL: throw CocoaError(.fileWriteOutOfSpace)
      default: throw CocoaError(.fileWriteUnknown)
      }
    }
  }

  private func string(_ statement: OpaquePointer, _ column: Int32) -> String {
    let data = UnsafeBufferPointer(
      start: sqlite3_column_text(statement, column),
      count: Int(sqlite3_column_bytes(statement, column)))
    return String(decoding: data, as: UTF8.self)
  }

  func notes() throws -> [SmartNote] {
    var list: [SmartNote] = []
    try run("SELECT id,body,name,pinned,snippet,modified FROM notes ORDER BY rowid") { statement in
      guard let id = UUID(uuidString: self.string(statement, 0)) else { return }
      list.append(
        SmartNote(
          id: id, text: self.string(statement, 1), name: self.string(statement, 2),
          pinned: sqlite3_column_int(statement, 3) == 1,
          snippet: sqlite3_column_int(statement, 4) == 1,
          modified: Date(timeIntervalSince1970: sqlite3_column_double(statement, 5))))
    }
    return list
  }

  func save(_ note: SmartNote) throws {
    try run(
      """
      INSERT INTO notes(id,body,name,pinned,snippet,modified) VALUES(?,?,?,?,?,?)
      ON CONFLICT(id) DO UPDATE SET body=excluded.body,name=excluded.name,pinned=excluded.pinned,
        snippet=excluded.snippet,modified=excluded.modified
      """,
      [
        note.id.uuidString, note.text, note.name, note.pinned ? "1" : "0", note.snippet ? "1" : "0",
        String(note.modified.timeIntervalSince1970),
      ])
  }
  func remove(_ id: UUID) throws { try run("DELETE FROM notes WHERE id=?", [id.uuidString]) }
  func set(_ key: String, _ value: String) throws {
    try run("INSERT OR REPLACE INTO metadata(key,value) VALUES(?,?)", [key, value])
  }
  func get(_ key: String) throws -> String? {
    var value: String?
    try run("SELECT value FROM metadata WHERE key=?", [key]) { value = self.string($0, 0) }
    return value
  }
}

@MainActor final class Notebook: ObservableObject {
  static let shared = Notebook()
  @Published private(set) var notes = [SmartNote(id: UUID(), text: "")]
  @Published private(set) var position = 0
  @Published private(set) var table = ExchangeTable.bundled
  @Published private(set) var updating = false
  @Published private(set) var rateError: String?
  @Published private(set) var saveError: String?
  @Published private(set) var deleted: SmartNote?
  private var database: NoteDatabase?
  private var dirty = Set<UUID>()
  private var pending: Task<Void, Never>?
  private var refresh: Task<Void, Never>?
  private var refreshTimer: Timer?
  private var lastRefresh = Date.distantPast
  var current: SmartNote { notes[position] }
  var bytes: Int64 {
    guard let url = database?.url else { return 0 }
    return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
  }

  init(
    directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      ".sweet/notes")
  ) {
    do {
      let db = try NoteDatabase(directory: directory)
      let saved = try db.notes()
      database = db
      if !saved.isEmpty { notes = saved }
      let last = try db.get("selection")
      position = notes.firstIndex(where: { $0.id.uuidString == last }) ?? 0
      if let json = try db.get("rates"), let cached = try? ExchangeTable.parse(Data(json.utf8)),
        cached.date >= table.date
      {
        table = cached
        lastRefresh = Date(timeIntervalSince1970: Double(try db.get("checked") ?? "") ?? 0)
      }
    } catch { saveError = "Can’t open the local notes database. \(error.localizedDescription)" }
  }

  func matches(_ query: String, snippetsOnly: Bool = false) -> [SmartNote] {
    notes.filter { note in
      (!snippetsOnly || note.snippet)
        && (query.isEmpty || note.title.localizedCaseInsensitiveContains(query)
          || note.text.localizedCaseInsensitiveContains(query))
    }.sorted { $0.pinned != $1.pinned ? $0.pinned : $0.modified > $1.modified }
  }

  func edit(_ id: UUID, change: (inout SmartNote) -> Void) {
    guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
    change(&notes[index])
    notes[index].modified = Date()
    dirty.insert(id)
    pending?.cancel()
    pending = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
      self?.flush()
    }
  }

  func flush() {
    guard let database else { return }
    do {
      for note in notes where dirty.contains(note.id) {
        try database.save(note)
        dirty.remove(note.id)
      }
      try database.set("selection", current.id.uuidString)
      saveError = nil
    } catch { saveError = "Changes couldn’t be saved. \(error.localizedDescription)" }
  }

  func select(_ id: UUID) {
    guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
    position = i
    flush()
  }

  func move(_ delta: Int) {
    let i = position + delta
    guard notes.indices.contains(i) else {
      NSSound.beep()
      return
    }
    select(notes[i].id)
  }

  func add(text: String = "", name: String = "") {
    let note = SmartNote(id: UUID(), text: text, name: name)
    notes.append(note)
    dirty.insert(note.id)
    select(note.id)
  }

  func removeCurrent() {
    guard let database else { return }
    do {
      let note = current
      try database.remove(note.id)
      deleted = note
      dirty.remove(note.id)
      let old = position
      position = max(0, position - 1)
      if notes.count == 1 {
        notes = [SmartNote(id: UUID(), text: "")]
        dirty.insert(current.id)
      } else {
        notes.remove(at: old)
      }
      flush()
    } catch { saveError = error.localizedDescription }
  }

  func undoDelete() {
    guard let deleted else { return }
    self.deleted = nil
    notes.append(deleted)
    dirty.insert(deleted.id)
    select(deleted.id)
  }

  func configureRefresh(_ enabled: Bool) {
    refreshTimer?.invalidate()
    refreshTimer = nil
    guard enabled else {
      refresh?.cancel()
      return
    }
    refreshIfNeeded()
    refreshTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.refreshIfNeeded() }
    }
  }

  private func refreshIfNeeded() {
    if Date().timeIntervalSince(lastRefresh) >= 43200 { refreshRates() }
  }

  func cacheRates(_ data: Data) throws {
    let next = try ExchangeTable.parse(data)
    guard next.date >= table.date, let database else { throw URLError(.badServerResponse) }
    try database.set("rates", String(decoding: data, as: UTF8.self))
    let checked = Date()
    try database.set("checked", String(checked.timeIntervalSince1970))
    table = next
    lastRefresh = checked
    rateError = nil
  }

  func refreshRates() {
    guard !updating else { return }
    updating = true
    refresh = Task {
      defer { updating = false }
      do {
        var request = URLRequest(
          url: URL(string: "https://api.frankfurter.dev/v1/latest?base=USD")!)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
          throw URLError(.badServerResponse)
        }
        try cacheRates(data)
      } catch {
        if !Task.isCancelled { rateError = "Refresh failed. Using the saved rates." }
      }
    }
  }
}

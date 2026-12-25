import Foundation
import GRDB

/// One finished dictation.
public struct DictationEntry: Identifiable, Equatable, Sendable, Codable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "dictations"

    public var id: String
    public var createdAt: Date
    /// What speech recognition heard.
    public var raw: String
    /// What was inserted.
    public var text: String
    public var appBundleID: String?
    public var appName: String?
    public var styleName: String
    public var audioSeconds: Double
    public var processingSeconds: Double
    public var words: Int
    public var starred: Bool

    public init(
        id: String = UUID().uuidString, createdAt: Date = Date(), raw: String, text: String,
        appBundleID: String? = nil, appName: String? = nil, styleName: String,
        audioSeconds: Double, processingSeconds: Double, starred: Bool = false
    ) {
        self.id = id
        self.createdAt = createdAt
        self.raw = raw
        self.text = text
        self.appBundleID = appBundleID
        self.appName = appName
        self.styleName = styleName
        self.audioSeconds = audioSeconds
        self.processingSeconds = processingSeconds
        self.words = Self.countWords(text)
        self.starred = starred
    }

    public static func countWords(_ text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        return count
    }
}

public struct DictationStats: Equatable, Sendable {
    public var dictations = 0
    public var words = 0
    public var audioSeconds: Double = 0
    public var wordsThisWeek = 0
    public var wordsToday = 0
    /// Words on each of the last fourteen days, oldest first.
    public var lastDays: [Int] = []
    /// The hour of day with the most words.
    public var busiestHour: Int?

    /// An average typing speed to compare against.
    public static let typingWordsPerMinute: Double = 40

    public var wordsPerMinute: Int {
        audioSeconds > 0 ? Int((Double(words) / audioSeconds * 60).rounded()) : 0
    }

    public var minutesSaved: Int {
        max(0, Int(((Double(words) / Self.typingWordsPerMinute) - audioSeconds / 60).rounded()))
    }
}

/// Dictation history in SQLite. Text only; audio is never stored.
public final class DictationHistory: Sendable {
    private let queue: DatabaseQueue

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        queue = try DatabaseQueue(path: directory.appendingPathComponent("history.sqlite").path)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: DictationEntry.databaseTableName) { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull().indexed()
                t.column("raw", .text).notNull()
                t.column("text", .text).notNull()
                t.column("appBundleID", .text)
                t.column("appName", .text)
                t.column("styleName", .text).notNull()
                t.column("audioSeconds", .double).notNull()
                t.column("processingSeconds", .double).notNull()
                t.column("words", .integer).notNull()
                t.column("starred", .boolean).notNull().defaults(to: false)
            }
        }
        // Counts only, kept after the text itself has been pruned.
        migrator.registerMigration("v2") { db in
            try db.create(table: "totals") { t in
                t.column("day", .text).notNull()
                t.column("hour", .integer).notNull()
                t.column("dictations", .integer).notNull()
                t.column("words", .integer).notNull()
                t.column("audioSeconds", .double).notNull()
                t.primaryKey(["day", "hour"])
            }
            let existing = try DictationEntry.fetchAll(db)
            for entry in existing { try DictationHistory.count(entry, in: db) }
        }
        try migrator.migrate(queue)
    }

    public static func openDefault() throws -> DictationHistory {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return try DictationHistory(directory: support.appendingPathComponent("Sweetmac/Dictation", isDirectory: true))
    }

    public func add(_ entry: DictationEntry) throws {
        try queue.write {
            try entry.insert($0)
            try Self.count(entry, in: $0)
        }
    }

    static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func count(_ entry: DictationEntry, in db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO totals (day, hour, dictations, words, audioSeconds) VALUES (?, ?, 1, ?, ?)
                ON CONFLICT(day, hour) DO UPDATE SET dictations = dictations + 1,
                words = words + excluded.words, audioSeconds = audioSeconds + excluded.audioSeconds
                """,
            arguments: [day(entry.createdAt), Calendar.current.component(.hour, from: entry.createdAt), entry.words, entry.audioSeconds]
        )
    }

    /// Replaces an entry's text after the user fixed it.
    public func update(_ id: String, text: String) throws {
        try queue.write {
            try $0.execute(
                sql: "UPDATE dictations SET text = ?, words = ? WHERE id = ?",
                arguments: [text, DictationEntry.countWords(text), id]
            )
        }
    }

    /// Newest first. `query` matches the text, the transcript or the app name.
    public func entries(matching query: String = "", starredOnly: Bool = false, limit: Int = 200) throws -> [DictationEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return try queue.read { db in
            var clauses: [String] = []
            var arguments: [any DatabaseValueConvertible] = []
            if !needle.isEmpty {
                let like = "%" + needle.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "%", with: "\\%")
                    .replacingOccurrences(of: "_", with: "\\_") + "%"
                clauses.append("(text LIKE ? ESCAPE '\\' OR raw LIKE ? ESCAPE '\\' OR appName LIKE ? ESCAPE '\\')")
                arguments += [like, like, like]
            }
            if starredOnly { clauses.append("starred = 1") }
            let filter = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
            arguments.append(limit)
            return try DictationEntry.fetchAll(
                db, sql: "SELECT * FROM dictations \(filter) ORDER BY createdAt DESC LIMIT ?",
                arguments: StatementArguments(arguments)
            )
        }
    }

    public func setStarred(_ id: String, _ starred: Bool) throws {
        try queue.write { try $0.execute(sql: "UPDATE dictations SET starred = ? WHERE id = ?", arguments: [starred, id]) }
    }

    public func delete(_ id: String) throws {
        _ = try queue.write { try DictationEntry.deleteOne($0, key: id) }
    }

    public func deleteAll() throws {
        try queue.write {
            _ = try DictationEntry.deleteAll($0)
            try $0.execute(sql: "DELETE FROM totals")
        }
    }

    /// Drops entries older than `days`. Starred entries stay. 0 keeps all.
    public func prune(days: Int, now: Date = Date()) throws {
        guard days > 0 else { return }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        try queue.write {
            try $0.execute(sql: "DELETE FROM dictations WHERE starred = 0 AND createdAt < ?", arguments: [cutoff])
        }
    }

    /// Totals over everything dictated, including text already pruned.
    public func stats(now: Date = Date()) throws -> DictationStats {
        try queue.read { db in
            var stats = DictationStats()
            if let row = try Row.fetchOne(db, sql: "SELECT COALESCE(SUM(dictations),0) AS n, COALESCE(SUM(words),0) AS w, COALESCE(SUM(audioSeconds),0) AS s FROM totals") {
                stats.dictations = row["n"]
                stats.words = row["w"]
                stats.audioSeconds = row["s"]
            }
            let days = (0..<14).reversed().map { Self.day(now.addingTimeInterval(-Double($0) * 86_400)) }
            var perDay: [String: Int] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT day, SUM(words) AS w FROM totals WHERE day >= ? GROUP BY day", arguments: [days[0]]) {
                perDay[row["day"]] = row["w"]
            }
            stats.lastDays = days.map { perDay[$0] ?? 0 }
            stats.wordsToday = stats.lastDays.last ?? 0
            stats.wordsThisWeek = stats.lastDays.suffix(7).reduce(0, +)
            stats.busiestHour = try Int.fetchOne(db, sql: "SELECT hour FROM totals GROUP BY hour ORDER BY SUM(words) DESC LIMIT 1")
            return stats
        }
    }
}

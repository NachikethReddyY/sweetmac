import Foundation

/// The dictionary as a spreadsheet: one word per row, with the ways it gets
/// misheard in the second column, separated by semicolons.
public enum VocabularyCSV {
    public static func export(_ entries: [VocabularyEntry]) -> String {
        let rows = entries.map { "\(quoted($0.term)),\(quoted($0.soundsLike.joined(separator: "; ")))" }
        return (["term,heard_as"] + rows).joined(separator: "\n") + "\n"
    }

    private static func quoted(_ field: String) -> String {
        // A leading =, +, - or @ would run as a formula in a spreadsheet.
        let safe = field.first.map { "=+-@".contains($0) } == true ? "'" + field : field
        guard safe.contains(where: { ",\"\n\r;".contains($0) }) || safe != field else { return safe }
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Reads rows of `term, heard_as, …`. A header row is skipped.
    public static func entries(from text: String) -> [VocabularyEntry] {
        var result: [VocabularyEntry] = []
        for (index, row) in rows(text).enumerated() {
            let cells = row.map { cell in
                var value = cell.trimmingCharacters(in: .whitespacesAndNewlines)
                if value.count > 1, value.first == "'", "=+-@".contains(value.dropFirst().first ?? " ") { value.removeFirst() }
                return value
            }
            guard let term = cells.first, !term.isEmpty else { continue }
            if index == 0, ["term", "word", "vocabulary"].contains(term.lowercased()) { continue }
            let aliases = cells.dropFirst()
                .flatMap { $0.split(separator: ";") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            result.append(VocabularyEntry(term: term, soundsLike: aliases))
        }
        return result
    }

    private static func rows(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], cell = ""
        var inQuotes = false
        var characters = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{FEFF}", with: "").makeIterator()
        var pending = characters.next()
        while let character = pending {
            pending = characters.next()
            if inQuotes {
                if character == "\"" {
                    if pending == "\"" {
                        cell.append("\"")
                        pending = characters.next()
                    } else {
                        inQuotes = false
                    }
                } else {
                    cell.append(character)
                }
            } else if character == "\"" {
                inQuotes = true
            } else if character == "," {
                row.append(cell)
                cell = ""
            } else if character == "\n" || character == "\r" {
                rows.append(row + [cell])
                row = []
                cell = ""
            } else {
                cell.append(character)
            }
        }
        if !cell.isEmpty || !row.isEmpty { rows.append(row + [cell]) }
        return rows
    }
}

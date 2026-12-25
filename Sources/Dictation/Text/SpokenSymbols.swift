import Foundation

/// Turns spoken names of symbols into the characters, joined to their
/// neighbours the way written text joins them: "hashtag release" is
/// "#release", and "https colon slash slash example dot com" is
/// "https://example.com".
public enum SpokenSymbols {
    private enum Join {
        /// "#release"
        case next
        /// "my_variable"
        case both
        /// "done: thanks"
        case previous
        /// "bread & butter"
        case apart
    }

    private static let symbols: [(spoken: [String], symbol: String, join: Join)] = [
        (["forward", "slash"], "/", .both), (["forwardslash"], "/", .both),
        (["backward", "slash"], "\\", .both), (["back", "slash"], "\\", .both), (["backslash"], "\\", .both),
        (["double", "slash"], "//", .both), (["slash"], "/", .both),
        (["hash", "tag"], "#", .next), (["hashtag"], "#", .next), (["hash", "sign"], "#", .next), (["pound", "sign"], "#", .next),
        (["at", "sign"], "@", .both), (["at", "symbol"], "@", .both),
        (["underscore"], "_", .both), (["under", "score"], "_", .both), (["hyphen"], "-", .both),
        (["semicolon"], ";", .previous), (["semi", "colon"], ";", .previous), (["colon"], ":", .previous),
        (["comma"], ",", .previous), (["question", "mark"], "?", .previous),
        (["exclamation", "mark"], "!", .previous), (["exclamation", "point"], "!", .previous),
        (["open", "parenthesis"], "(", .next), (["close", "parenthesis"], ")", .previous),
        (["open", "bracket"], "[", .next), (["close", "bracket"], "]", .previous),
        (["open", "brace"], "{", .next), (["close", "brace"], "}", .previous),
        (["dollar", "sign"], "$", .next), (["percent", "sign"], "%", .previous),
        (["asterisk"], "*", .both), (["tilde"], "~", .next),
        (["ampersand"], "&", .apart), (["equals", "sign"], "=", .apart), (["plus", "sign"], "+", .apart),
    ]

    /// Endings that make "name dot ending" an address or a file name.
    private static let endings: Set<String> = [
        "com", "org", "net", "io", "ai", "app", "dev", "co", "edu", "gov", "in", "sg", "uk", "us", "me", "xyz",
        "so", "sh", "gg", "tv", "swift", "py", "js", "ts", "tsx", "jsx", "json", "md", "txt", "pdf", "png", "jpg",
        "csv", "html", "css", "yml", "yaml", "toml", "rs", "go", "java", "kt", "c", "h", "cpp", "zip", "env",
    ]
    private static let schemes: Set<String> = ["http", "https", "ftp", "mailto", "file", "ssh"]
    /// Characters whose count a later model pass must not reduce.
    static let protected = "/\\#@_"

    private struct Word {
        var core: String
        var trailing: String
        var key: String { core.lowercased() }
    }

    private static func words(_ line: Substring) -> [Word] {
        line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { piece in
            var core = String(piece), trailing = ""
            while let last = core.last, ".,;:!?".contains(last), core.count > 1 {
                trailing.insert(last, at: trailing.startIndex)
                core.removeLast()
            }
            return Word(core: core, trailing: trailing)
        }
    }

    public static func apply(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { convert($0) }.joined(separator: "\n")
    }

    private static func convert(_ line: Substring) -> String {
        let list = joinSpelledSchemes(words(line))
        var changed = false
        var output: [(text: String, gap: Bool)] = []
        var glueNext = false
        var inAddress = false
        var index = 0

        func push(_ text: String, space: Bool) {
            output.append((text, space))
        }
        /// Drops the comma or full stop a speech model put before a symbol.
        func stripBefore() {
            guard var last = output.popLast() else { return }
            while let end = last.text.last, ".,".contains(end), last.text.count > 1 { last.text.removeLast() }
            output.append(last)
        }

        while index < list.count {
            let word = list[index]
            // "example dot com"
            if word.key == "dot", index + 1 < list.count, !output.isEmpty, word.trailing.isEmpty || word.trailing == "." {
                let following = list[index + 1]
                if endings.contains(following.key) || inAddress || output.last?.text.lowercased().hasSuffix("www") == true {
                    stripBefore()
                    push(".", space: false)
                    push(following.key + following.trailing, space: false)
                    inAddress = following.trailing.isEmpty
                    changed = true
                    glueNext = false
                    index += 2
                    continue
                }
            }
            if let match = symbols.first(where: { entry in
                entry.spoken.count <= list.count - index
                    && entry.spoken.indices.allSatisfy { list[index + $0].key == entry.spoken[$0] }
            }) {
                var join = match.join
                // "https colon" starts an address.
                if match.symbol == ":", let previous = output.last?.text.lowercased(), schemes.contains(previous) {
                    join = .both
                    inAddress = true
                }
                if match.symbol.hasPrefix("/"), output.last?.text.hasSuffix(":") == true || output.last?.text.hasSuffix("/") == true {
                    join = .both
                    inAddress = true
                }
                let trailing = list[index + match.spoken.count - 1].trailing.filter { !",.".contains($0) || match.join == .previous && false }
                switch join {
                case .next:
                    push(match.symbol, space: !glueNext && !output.isEmpty)
                    glueNext = true
                case .both:
                    stripBefore()
                    push(match.symbol, space: output.isEmpty)
                    glueNext = true
                case .previous:
                    stripBefore()
                    push(match.symbol, space: output.isEmpty)
                    glueNext = false
                case .apart:
                    push(match.symbol, space: !output.isEmpty)
                    glueNext = false
                }
                if !trailing.isEmpty { push(trailing, space: false) }
                changed = true
                index += match.spoken.count
                continue
            }
            var written = word.core + word.trailing
            // Inside an address, spoken capitals are not part of it.
            if inAddress, glueNext { written = written.lowercased() }
            push(written, space: !glueNext && !output.isEmpty)
            if !glueNext { inAddress = false }
            if !word.trailing.isEmpty { inAddress = false }
            glueNext = false
            index += 1
        }
        guard changed else { return String(line) }
        var result = ""
        for piece in output { result += (piece.gap && !result.isEmpty ? " " : "") + piece.text }
        return tidyAddress(result)
    }

    /// "h t t p s" arrives as letters.
    private static func joinSpelledSchemes(_ list: [Word]) -> [Word] {
        var result: [Word] = []
        var index = 0
        while index < list.count {
            var matched = false
            for scheme in ["https", "http", "www"] where index + scheme.count <= list.count {
                let letters = list[index..<index + scheme.count]
                if zip(letters, scheme).allSatisfy({ $0.key == String($1) }) {
                    result.append(Word(core: scheme, trailing: letters.last!.trailing))
                    index += scheme.count
                    matched = true
                    break
                }
            }
            if !matched {
                result.append(list[index])
                index += 1
            }
        }
        return result
    }

    /// A dictation that is only an address, path or tag gets no full stop.
    private static func tidyAddress(_ text: String) -> String {
        guard !text.contains(" "), text.last == ".", text.dropLast().contains(where: { "/#@_.\\".contains($0) }) else {
            return text.replacingOccurrences(of: "Https://", with: "https://").replacingOccurrences(of: "Http://", with: "http://")
        }
        return tidyAddress(String(text.dropLast()))
    }

    /// Whether a rewrite lost symbols that were put there.
    static func lost(from before: String, in after: String) -> Bool {
        protected.contains { symbol in
            after.filter { $0 == symbol }.count < before.filter { $0 == symbol }.count
        }
    }
}

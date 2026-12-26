import Foundation

/// The rules for what is completed and what of the model's reply is shown.
enum CompletionText {
  /// Terminals run what is typed and password managers hold secrets, so neither is completed to begin with.
  static let excludedByDefault = [
    "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty",
    "com.github.wez.wezterm", "com.mitchellh.ghostty", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio",
    "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7",
    "com.bitwarden.desktop", "com.lastpass.lastpassmacdesktop", "com.dashlane.dashlanephonefinal",
    "org.keepassxc.keepassxc", "in.sinew.Enpass-Desktop", "me.proton.pass.electron", "com.nordsec.nordpass",
    "com.markmcguill.strongbox.mac", "com.hicknhacksoftware.MacPass", "com.keepersecurity.passwordmanager",
  ]

  static let contextLimit = 500

  /// Only at the end of a line, with a little written and nothing selected.
  static func wants(_ context: CompletionContext) -> Bool {
    !context.isSecure && !context.hasSelection && (context.after.first?.isNewline ?? true)
      && context.before.suffix(40).filter(\.isLetter).count >= 3
      && context.before.last?.isNewline == false
  }

  /// The end of the text, cut at a word, which is all the model sees.
  static func tail(_ before: String) -> String {
    guard before.count > contextLimit else { return before }
    let cut = before.suffix(contextLimit)
    return String(cut.drop { !$0.isWhitespace }.drop { $0.isWhitespace })
  }

  private static let refusals = [
    "i'm sorry, but", "i am sorry, but", "i cannot assist", "i can't assist", "i cannot help with",
    "i can't help with", "i cannot fulfill", "i can't fulfill", "as an ai", "as a language model", "i apologize, but",
    "sure, here", "certainly! here", "here is the", "here's the", "continuation:", "output:",
  ]

  /// What to show after `before`, or nil when the reply is not a continuation.
  static func clean(_ reply: String, after before: String, maxWords: Int = 8, isWord: (String) -> Bool) -> String? {
    let line = reply.drop { $0.isNewline }.prefix { !$0.isNewline }
    var text = String(line)
    while text.last?.isWhitespace == true { text.removeLast() }
    let quotes: Set<Character> = ["\"", "“", "”", "`"]
    if let first = text.drop(while: \.isWhitespace).first, quotes.contains(first) {
      text = String(text.drop(while: \.isWhitespace).dropFirst())
      if let last = text.last, quotes.contains(last) { text.removeLast() }
    }
    for lead in ["...", "…"] where text.hasPrefix(lead) { text.removeFirst(lead.count) }
    let lower = text.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespaces)
    guard !refusals.contains(where: lower.hasPrefix) else { return nil }

    // The model sometimes says the end of the text again before going on.
    let echoed = overlap(before, text)
    if echoed > 0 { text.removeFirst(echoed) }
    guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }

    if before.last?.isWhitespace == true {
      text = String(text.drop(while: \.isWhitespace))
    } else if echoed == 0, let first = text.first, first.isLetter || first.isNumber {
      // Either the rest of a half-typed word, or the next word.
      let partial = String(before.reversed().prefix { $0.isLetter }.reversed())
      let head = String(text.prefix { $0.isLetter })
      let finishes = !partial.isEmpty && !head.isEmpty && isWord(partial + head) && !(isWord(partial) && isWord(head))
      if !finishes { text = " " + text }
    }

    // Stop at the end of a sentence and after a few words.
    var result = "", words = 0, inWord = false
    var rest = Substring(text)
    while let character = rest.popFirst() {
      if character.isWhitespace {
        inWord = false
      } else if !inWord {
        inWord = true
        words += 1
        if words > maxWords { break }
      }
      result.append(character)
      if ".!?".contains(character), rest.first?.isWhitespace ?? true { break }
    }
    while result.last?.isWhitespace == true { result.removeLast() }
    return result.contains { $0.isLetter || $0.isNumber } ? result : nil
  }

  /// How many characters at the start of `reply` repeat the end of `before`, on whole words.
  private static func overlap(_ before: String, _ reply: String) -> Int {
    let old = Array(before.suffix(200).lowercased()), new = Array(reply.lowercased())
    guard old.count == before.suffix(200).count, new.count == reply.count else { return 0 }
    var length = min(old.count, new.count)
    while length > 0 {
      let start = old.count - length
      // It has to begin a word in the text, and one short word is more likely meant.
      if (start == 0 || old[start - 1].isWhitespace), old[start...].elementsEqual(new[..<length]),
         length >= 4 || old.last?.isWhitespace == false {
        return length
      }
      length -= 1
    }
    return 0
  }

  /// The next word of a suggestion, with the space before it and any punctuation after it.
  static func firstWord(_ suggestion: String) -> String {
    let space = suggestion.prefix(while: \.isWhitespace)
    return String(space) + String(suggestion.dropFirst(space.count).prefix { !$0.isWhitespace })
  }
}

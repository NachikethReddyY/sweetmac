import AppKit
import CoreServices

/// The apps on this Mac, for opening one by name.
@MainActor final class AppIndex {
  static let shared = AppIndex()
  struct Entry: Equatable, Sendable {
    let name: String
    let url: URL
  }

  private(set) var apps: [Entry] = []
  private var looked = Date.distantPast
  private var work: Task<Void, Never>?

  /// Looks again if it has been a minute, off the main thread.
  func refresh(done: @escaping @MainActor () -> Void = {}) {
    guard work == nil, Date().timeIntervalSince(looked) > 60 else { return }
    work = Task {
      let found = await Task.detached { Self.installed() }.value
      apps = found
      looked = Date()
      work = nil
      done()
    }
  }

  /// The usual places, and one folder down in each.
  nonisolated static func installed() -> [Entry] {
    let files = FileManager.default
    var folders = ["/Applications", "/System/Applications", files.homeDirectoryForCurrentUser.path + "/Applications"]
      .map { URL(fileURLWithPath: $0, isDirectory: true) }
    folders += folders.flatMap { contents($0).filter { $0.hasDirectoryPath && $0.pathExtension.isEmpty } }
    var found = folders.flatMap(contents).filter { $0.pathExtension == "app" }
    found.append(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
    var seen: Set<String> = []
    return found.filter { seen.insert($0.resolvingSymlinksInPath().path).inserted }.map {
      let name = files.displayName(atPath: $0.path)
      return Entry(name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name, url: $0)
    }
  }

  private nonisolated static func contents(_ folder: URL) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
  }

  /// Lower is closer. The start of the name, then the start of a word, its initials, then anywhere.
  nonisolated static func rank(_ name: String, _ query: String) -> Int? {
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    if name.compare(query, options: options) == .orderedSame { return 0 }
    if name.range(of: query, options: options.union(.anchored)) != nil { return 1 }
    let words = name.split { !$0.isLetter && !$0.isNumber }
    if words.contains(where: { $0.range(of: query, options: options.union(.anchored)) != nil }) { return 2 }
    let initials = String(words.compactMap(\.first))
    if query.count > 1, initials.range(of: query, options: options.union(.anchored)) != nil { return 3 }
    return query.count > 2 && name.range(of: query, options: options) != nil ? 4 : nil
  }

  nonisolated static func search(_ query: String, in apps: [Entry]) -> [Entry] {
    apps.compactMap { app in rank(app.name, query).map { (app, $0) } }
      .sorted { ($0.1, $0.0.name.count, $0.0.name) < ($1.1, $1.0.name.count, $1.0.name) }
      .prefix(4).map(\.0)
  }

  static func open(_ url: URL) {
    NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
      if error != nil { DispatchQueue.main.async { NSSound.beep() } }
    }
  }
}

/// Finds files by name with the index Spotlight already keeps.
enum FileSearch {
  static let key = "findFiles"

  /// Every word has to be in the name. Nil when there is nothing to look for.
  static func query(_ text: String) -> String? {
    let words = FindQuery.words(text).map { word in
      ["\\", "\"", "*", "?"].reduce(word) { $0.replacingOccurrences(of: $1, with: "\\" + $1) }
    }
    guard !words.isEmpty else { return nil }
    return words.map { "kMDItemFSName == \"*\($0)*\"cd" }.joined(separator: " && ")
  }

  /// Files in the home folder, the latest changed first. Blocks, so call it off the main thread.
  static func find(_ text: String, limit: Int) -> [URL] {
    guard let words = query(text), let search = MDQueryCreate(nil, words as CFString, nil, nil) else { return [] }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    MDQuerySetSearchScope(search, [home] as CFArray, 0)
    MDQuerySetMaxCount(search, 300)
    guard MDQueryExecute(search, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
    var found: [(URL, Date)] = []
    for index in 0..<MDQueryGetResultCount(search) {
      guard let raw = MDQueryGetResultAtIndex(search, index) else { continue }
      let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
      guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String, !path.hasPrefix(home + "/Library/") else { continue }
      let date = MDItemCopyAttribute(item, kMDItemFSContentChangeDate) as? Date ?? .distantPast
      found.append((URL(fileURLWithPath: path), date))
    }
    return found.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
  }
}

/// Where words are looked up on the web. Nothing is sent until the result is chosen.
enum WebSearch: String, CaseIterable, Identifiable {
  case google = "Google", duckDuckGo = "DuckDuckGo", bing = "Bing", off = "Off"
  static let key = "findWeb"
  var id: Self { self }
  static var chosen: WebSearch { UserDefaults.standard.string(forKey: key).flatMap(WebSearch.init) ?? .google }

  func link(_ text: String) -> URL? {
    let page =
      switch self {
      case .google: "https://www.google.com/search"
      case .duckDuckGo: "https://duckduckgo.com/"
      case .bing: "https://www.bing.com/search"
      case .off: ""
      }
    guard self != .off, var parts = URLComponents(string: page) else { return nil }
    parts.queryItems = [URLQueryItem(name: "q", value: String(text.prefix(500)))]
    // A plus is a space in a query, so a real one has to be spelled out.
    parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    return parts.url
  }
}

import Foundation

/// Looks over the session logs of Claude Code and Codex. It only ever reads them: nothing is
/// added to either one, and nothing leaves the Mac.
actor AgentReader {
  /// Sessions untouched for longer than this are not shown.
  static let recent: TimeInterval = 1800
  private static let tail: UInt64 = 768 * 1024
  private let home: URL
  private var seen: [String: (Date, AgentSession?)] = [:]
  /// What was read of the logs still being worked on, so a quiet one isn't read again.
  private var held: [String: (Date, [String])] = [:]
  /// Where each Codex session was started, which its log says once at the top.
  private var folders: [String: String] = [:]

  init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

  func sessions(now: Date = .now) -> [AgentSession] {
    let claude = logs(in: home.appending(path: ".claude/projects"), depth: 2, now: now)
    let codex = logs(in: home.appending(path: ".codex/sessions"), depth: 4, now: now)
    var found: [AgentSession] = []
    var next: [String: (Date, AgentSession?)] = [:]
    for (url, modified, kind) in claude.map({ ($0.0, $0.1, AgentSession.Kind.claude) })
      + codex.map({ ($0.0, $0.1, AgentSession.Kind.codex) })
    {
      var session: AgentSession?
      // A log that hasn't changed is only read again while its state can still run out.
      if let old = seen[url.path], old.0 == modified, old.1?.state != .working {
        session = old.1
      } else {
        let lines = held[url.path].flatMap { $0.0 == modified ? $0.1 : nil } ?? Self.lines(url)
        held[url.path] = (modified, lines)
        let id = url.deletingPathExtension().lastPathComponent
        session =
          kind == .claude
          ? AgentLog.claude(lines, id: id, modified: modified, now: now)
          : AgentLog.codex(lines, id: id, folder: folder(of: url), modified: modified, now: now)
      }
      next[url.path] = (modified, session)
      if let session { found.append(session) }
    }
    seen = next
    held = held.filter { next[$0.key]?.1?.state == .working }
    return found.sorted {
      ($0.state == .working ? 0 : 1, $1.updated) < ($1.state == .working ? 0 : 1, $0.updated)
    }
  }

  /// The newest few logs exactly `depth` levels down, which leaves out the helpers' own logs.
  private func logs(in root: URL, depth: Int, now: Date) -> [(URL, Date)] {
    var folders = [root]
    for _ in 1..<depth {
      folders = folders.flatMap {
        (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? []
      }
    }
    let files = folders.flatMap {
      (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    }
    return Array(
      files.compactMap { url -> (URL, Date)? in
        guard url.pathExtension == "jsonl",
          let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
          now.timeIntervalSince(modified) < Self.recent
        else { return nil }
        return (url, modified)
      }
      .sorted { $0.1 > $1.1 }.prefix(4))
  }

  private func folder(of url: URL) -> String {
    if let folder = folders[url.path] { return folder }
    var folder = ""
    if let file = try? FileHandle(forReadingFrom: url), let head = try? file.read(upToCount: 256 * 1024),
      let range = String(decoding: head, as: UTF8.self).range(of: #""cwd":"[^"]+""#, options: .regularExpression)
    {
      let text = String(decoding: head, as: UTF8.self)[range]
      folder = URL(fileURLWithPath: String(text.dropFirst(7).dropLast())).lastPathComponent
    }
    folders[url.path] = folder
    return folder
  }

  /// The end of a log, which may be many megabytes. A first line cut in half is skipped by the parser.
  static func lines(_ url: URL) -> [String] {
    guard let file = try? FileHandle(forReadingFrom: url), let length = try? file.seekToEnd() else { return [] }
    defer { try? file.close() }
    try? file.seek(toOffset: length > tail ? length - tail : 0)
    let data = (try? file.readToEnd()) ?? Data()
    // Split as bytes: finding the characters first takes many times longer.
    return data.split(separator: 0x0A).map { String(decoding: $0, as: UTF8.self) }
  }
}

/// Keeps the list current while it is wanted.
@MainActor final class AgentMonitor: ObservableObject {
  @Published private(set) var sessions: [AgentSession] = []
  /// An agent that was working has just finished.
  var finished: ((AgentSession) -> Void)?
  private let reader = AgentReader()
  private var loop: Task<Void, Never>?

  var working: [AgentSession] { sessions.filter { $0.state == .working } }

  func start() {
    guard loop == nil else { return }
    loop = Task { [weak self] in
      while !Task.isCancelled {
        guard let reader = self?.reader else { return }
        let found = await reader.sessions()
        guard !Task.isCancelled else { return }
        self?.take(found)
        try? await Task.sleep(for: .seconds(2))
      }
    }
  }

  func stop() {
    loop?.cancel()
    loop = nil
    sessions = []
  }

  private func take(_ found: [AgentSession]) {
    guard found != sessions else { return }
    let was = Set(working.map(\.id))
    sessions = found
    if let done = found.first(where: { was.contains($0.id) && $0.state == .done }) { finished?(done) }
  }
}

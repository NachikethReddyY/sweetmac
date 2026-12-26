import Foundation

/// One thing an agent did.
struct AgentStep: Equatable, Identifiable {
  var id: String
  var text: String
  var done = false
  /// The command or file it is about, and when it began.
  var detail = ""
  var started: Date?
  /// What it asked, if this step is a question.
  var asks = ""
}

/// What an agent's session is up to, read from the log it keeps.
struct AgentSession: Equatable, Identifiable {
  enum Kind: String { case claude = "Claude", codex = "Codex" }
  enum State: Equatable { case working, done, idle }

  var id: String
  var kind: Kind
  var title = ""
  var folder = ""
  var steps: [AgentStep] = []
  /// The last thing it said.
  var message = ""
  var state = State.idle
  var updated = Date.distantPast
  /// When it was last asked for something. The part of the log that is read may start after that,
  /// and then this is as far back as it goes.
  var began: Date?
  var beganBefore = false

  var name: String { title.isEmpty ? (folder.isEmpty ? kind.rawValue : folder) : title }
}

/// Turns the last lines of a session log into what to show. Lines it doesn't know are skipped,
/// so a newer log format shows less rather than breaking.
enum AgentLog {
  /// How long a tool may run, or a model think, without writing anything before it isn't
  /// believed to be working any more.
  static let toolPatience: TimeInterval = 600
  static let thoughtPatience: TimeInterval = 180
  private static let kept = 4

  private enum Turn { case unknown, asked, tool, over }

  static func claude(_ lines: [String], id: String, modified: Date, now: Date = .now) -> AgentSession? {
    var session = AgentSession(id: id, kind: .claude, updated: modified)
    var turn = Turn.unknown
    var pending: Set<String> = []
    var custom = "", generated = "", prompt = ""
    var spoke = false
    for line in lines {
      guard let record = object(line), record["isSidechain"] as? Bool != true else { continue }
      if session.began == nil, let time = date(record["timestamp"]) {
        session.began = time
        session.beganBefore = !(record["parentUuid"] is NSNull)
      }
      if let cwd = record["cwd"] as? String { session.folder = URL(fileURLWithPath: cwd).lastPathComponent }
      switch record["type"] as? String {
      case "custom-title": custom = record["customTitle"] as? String ?? custom
      case "ai-title": generated = record["aiTitle"] as? String ?? generated
      case "last-prompt": prompt = record["lastPrompt"] as? String ?? prompt
      case "assistant":
        guard let message = record["message"] as? [String: Any] else { continue }
        spoke = true
        for part in message["content"] as? [[String: Any]] ?? [] {
          if part["type"] as? String == "text", let text = part["text"] as? String, !text.isEmpty {
            session.message = text
          } else if part["type"] as? String == "tool_use", let use = part["id"] as? String {
            pending.insert(use)
            let input = part["input"] as? [String: Any] ?? [:]
            var step = AgentStep(id: use, text: describe(part["name"] as? String ?? "Tool", input))
            step.detail = detail(input)
            step.asks = asked(input)
            step.started = date(record["timestamp"])
            session.steps.append(step)
          }
        }
        let stop = message["stop_reason"] as? String
        turn = stop == "end_turn" || stop == "stop_sequence" ? .over : pending.isEmpty ? .asked : .tool
      case "user":
        guard record["isMeta"] as? Bool != true, let message = record["message"] as? [String: Any] else { continue }
        spoke = true
        let parts = message["content"] as? [[String: Any]] ?? []
        let results = parts.compactMap { $0["tool_use_id"] as? String }
        for use in results {
          pending.remove(use)
          if let index = session.steps.firstIndex(where: { $0.id == use }) { session.steps[index].done = true }
        }
        let text = message["content"] as? String ?? parts.compactMap { $0["text"] as? String }.joined()
        if text.hasPrefix("[Request interrupted") {
          turn = .over
          pending = []
        } else {
          if turn == .over, let time = date(record["timestamp"]) {
            session.began = time
            session.beganBefore = false
          }
          turn = pending.isEmpty ? .asked : .tool
        }
      default: break
      }
    }
    guard spoke else { return nil }
    session.title = first(custom.isEmpty ? (generated.isEmpty ? prompt : generated) : custom)
    return finish(session, turn: turn, now: now)
  }

  static func codex(_ lines: [String], id: String, folder: String, modified: Date, now: Date = .now) -> AgentSession? {
    var session = AgentSession(id: id, kind: .codex, folder: folder, updated: modified)
    var turn = Turn.unknown
    var pending: Set<String> = []
    var spoke = false
    for line in lines {
      guard let record = object(line), let payload = record["payload"] as? [String: Any] else { continue }
      let type = payload["type"] as? String
      if type == "task_started" || session.began == nil, let time = date(record["timestamp"]) {
        session.began = time
        session.beganBefore = type != "task_started"
      }
      if record["type"] as? String == "turn_context", let cwd = payload["cwd"] as? String {
        session.folder = URL(fileURLWithPath: cwd).lastPathComponent
      }
      switch (record["type"] as? String, type) {
      case ("event_msg", "task_started"):
        turn = .asked
        pending = []
        spoke = true
      case ("event_msg", "task_complete"), ("event_msg", "turn_aborted"):
        turn = .over
        pending = []
        spoke = true
        if let said = payload["last_agent_message"] as? String, !said.isEmpty { session.message = said }
      case ("response_item", "message"):
        let text = (payload["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
        if payload["role"] as? String == "assistant", !text.isEmpty {
          session.message = text
          spoke = true
        } else if payload["role"] as? String == "user", !text.hasPrefix("<"), !text.isEmpty {
          session.title = first(text)
          turn = .asked
          spoke = true
        }
      case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
        guard let call = payload["call_id"] as? String else { continue }
        let raw = payload["arguments"] as? String ?? payload["input"] as? String ?? ""
        pending.insert(call)
        var step = AgentStep(id: call, text: describe(codex: payload["name"] as? String ?? "Tool", raw))
        step.detail = step.text.hasPrefix("Run ") ? String(step.text.dropFirst(4)) : ""
        step.asks = asked(object(raw) ?? [:])
        step.started = date(record["timestamp"])
        session.steps.append(step)
        turn = .tool
        spoke = true
      case ("response_item", "function_call_output"), ("response_item", "custom_tool_call_output"):
        guard let call = payload["call_id"] as? String else { continue }
        pending.remove(call)
        if let index = session.steps.firstIndex(where: { $0.id == call }) { session.steps[index].done = true }
        if turn != .over { turn = pending.isEmpty ? .asked : .tool }
      default: break
      }
    }
    guard spoke else { return nil }
    return finish(session, turn: turn, now: now)
  }

  private static func finish(_ session: AgentSession, turn: Turn, now: Date) -> AgentSession {
    var session = session
    let age = now.timeIntervalSince(session.updated)
    switch turn {
    case .over:
      session.state = .done
      for index in session.steps.indices { session.steps[index].done = true }
    case .tool: session.state = age < toolPatience ? .working : .idle
    case .asked: session.state = age < thoughtPatience ? .working : .idle
    case .unknown: session.state = .idle
    }
    session.steps = Array(session.steps.suffix(kept))
    session.message = String(session.message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(220))
    return session
  }

  private static func object(_ line: String) -> [String: Any]? {
    try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
  }

  /// The first line, without the markup a pasted prompt may start with.
  private static func first(_ text: String) -> String {
    let line = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty && !$0.hasPrefix("<") } ?? ""
    return String(line.prefix(80))
  }

  private static func detail(_ input: [String: Any]) -> String {
    if let command = input["command"] as? String { return first(command) }
    if let path = input["file_path"] as? String { return URL(fileURLWithPath: path).lastPathComponent }
    return first(input["pattern"] as? String ?? input["query"] as? String ?? input["url"] as? String ?? "")
  }

  /// The first question of a tool that asks some.
  private static func asked(_ input: [String: Any]) -> String {
    let question = (input["questions"] as? [[String: Any]])?.first?["question"] as? String
    return String((question ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
  }

  private static func date(_ value: Any?) -> Date? {
    guard let text = value as? String else { return nil }
    return try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
  }

  static func describe(_ tool: String, _ input: [String: Any]) -> String {
    func value(_ key: String) -> String? { (input[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    let file = value("file_path").map { URL(fileURLWithPath: $0).lastPathComponent }
    switch tool {
    case "Bash": return value("description") ?? "Run \(first(value("command") ?? "a command"))"
    case "Read", "Edit", "Write": return "\(tool) \(file ?? "a file")"
    case "Grep", "Glob": return "Search \(value("pattern") ?? "")"
    case "Task", "Agent": return value("description") ?? "Start a helper"
    case "WebFetch", "WebSearch": return "Look up \(value("query") ?? value("url") ?? "the web")"
    default:
      // Connected tools are named mcp__server__tool.
      let short = tool.components(separatedBy: "__").last ?? tool
      return short.replacingOccurrences(of: "_", with: " ").capitalizedFirst
    }
  }

  static func describe(codex tool: String, _ input: String) -> String {
    if tool == "exec" || tool == "shell" || tool == "exec_command",
      let range = input.range(of: #"cmd["']?\s*:\s*["'`]([^"'`\n\\]+)"#, options: .regularExpression)
    {
      let match = input[range]
      let command = match.drop { $0 != ":" }.dropFirst().drop { " \"'`".contains($0) }
      return "Run \(first(String(command)))"
    }
    if tool == "exec" || tool == "shell" { return "Run a command" }
    return tool.replacingOccurrences(of: "_", with: " ").capitalizedFirst
  }
}

private extension String {
  var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

import Foundation

/// A coding agent already installed on this Mac, run to write a plugin.
enum Harness: String, CaseIterable, Identifiable {
  case claude = "Claude Code", codex = "Codex", openCode = "OpenCode"
  var id: Self { self }

  var mark: AgentLogo.Mark {
    switch self {
    case .claude: .claude
    case .codex: .codex
    case .openCode: .openCode
    }
  }

  var command: String {
    switch self {
    case .claude: "claude"
    case .codex: "codex"
    case .openCode: "opencode"
    }
  }

  /// How far it can reach while working.
  var limits: String {
    switch self {
    case .claude: "Can only read and write files in the plugin’s folder. It can’t run commands."
    case .codex: "Runs in Codex’s sandbox, which only writes inside the plugin’s folder."
    case .openCode:
      "Asked to refuse commands and other folders, but OpenCode has no sandbox. Your own OpenCode settings also apply."
    }
  }

  /// Where command line tools get installed; an app launched from the Dock doesn't have the shell's PATH.
  static var searchPaths: [String] {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return [
      "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.bun/bin", "\(home)/.npm-global/bin",
      "\(home)/.opencode/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
    ]
  }

  static var environment: [String: String] {
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = searchPaths.joined(separator: ":")
    environment["CLAUDECODE"] = nil
    return environment
  }

  var path: String? {
    Self.searchPaths.map { "\($0)/\(command)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  static var installed: [Harness] { allCases.filter { $0.path != nil } }

  func arguments(prompt: String, folder: URL) -> [String] {
    switch self {
    case .claude:
      // The prompt comes first: the tool lists that follow would swallow it.
      ["-p", prompt, "--permission-mode", "acceptEdits", "--tools", "Read,Write,Edit,Glob,Grep",
       "--setting-sources", "", "--strict-mcp-config", "--output-format", "stream-json", "--verbose"]
    case .codex:
      ["exec", "--sandbox", "workspace-write", "--skip-git-repo-check", "--json", "-C", folder.path, prompt]
    case .openCode:
      ["run", "--format", "json", prompt]
    }
  }

  /// What the agent is told about plugins, ahead of what was asked.
  static func brief(_ request: String, editing: Bool) -> String {
    """
    You are \(editing ? "changing" : "writing") a Sweetmac notch plugin in the current folder. Work only in this folder.

    A plugin is exactly:
    - plugin.json: {"name": "...", "summary": "one line", "symbol": "an SF Symbol name", "script": "main.sh", "every": 30}
      "every" is seconds between runs while the card is visible (at least 2).
    - the script it names, in this folder: .sh (zsh), .py (python3) or .js (node). Standard macOS tools only, no installs.

    The script prints one card to standard output and exits within 10 seconds. Either plain text (first line is the
    title, each further line a row) or JSON:
    {"title": "big text", "subtitle": "small text",
     "rows": [{"label": "...", "value": "...", "symbol": "SF Symbol", "url": "opened on click"}],
     "actions": [{"title": "button", "arg": "passed to the script as its first argument"}]}
    The card is small: a short title and about four rows. Keep any saved state in the folder named by
    $SWEETMAC_PLUGIN_DATA, never in the plugin folder. The person reads the code before turning it on, so keep it
    short and plain.

    The request:
    \(request)
    """
  }

  /// One line of the agent's output as something to show, or nil for bookkeeping.
  static func readable(_ line: String) -> String? {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    guard trimmed.first == "{", let json = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any]
    else { return trimmed }
    let type = json["type"] as? String ?? ""
    func file(_ input: Any?) -> String {
      let input = input as? [String: Any]
      let path = input?["file_path"] as? String ?? input?["filePath"] as? String ?? input?["path"] as? String
      return path.map { " " + ($0 as NSString).lastPathComponent } ?? ""
    }
    // Claude Code
    if type == "assistant", let content = (json["message"] as? [String: Any])?["content"] as? [[String: Any]] {
      let parts = content.compactMap { part -> String? in
        switch part["type"] as? String {
        case "text": part["text"] as? String
        case "tool_use": "→ \(part["name"] as? String ?? "Tool")\(file(part["input"]))"
        default: nil
        }
      }
      return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
    if type == "result" { return json["is_error"] as? Bool == true ? json["result"] as? String : nil }
    // Codex
    if type == "item.completed", let item = json["item"] as? [String: Any] {
      switch item["type"] as? String {
      case "agent_message": return item["text"] as? String
      case "command_execution": return "→ \(item["command"] as? String ?? "Command")"
      case "file_change":
        return (item["changes"] as? [[String: Any]])?.map { "→ Edit\(file($0))" }.joined(separator: "\n")
      default: return nil
      }
    }
    // OpenCode
    if let part = json["part"] as? [String: Any] {
      if type == "text" { return part["text"] as? String }
      if type == "tool_use" {
        return "→ \(part["tool"] as? String ?? "Tool")\(file((part["state"] as? [String: Any])?["input"]))"
      }
    }
    if type == "error" || type == "turn.failed" {
      let error = json["error"] as? [String: Any]
      return json["message"] as? String ?? error?["message"] as? String
        ?? (error?["data"] as? [String: Any])?["message"] as? String ?? "Something went wrong."
    }
    return nil
  }
}

/// One run of an agent, with what it says as it goes.
@MainActor final class PluginBuilder: ObservableObject {
  static let shared = PluginBuilder()

  @Published private(set) var log: [String] = []
  @Published private(set) var running = false
  /// The folder the last run worked in.
  @Published private(set) var made: String?
  private var process: Process?

  func start(_ harness: Harness, request: String, plugin: String?) {
    guard !running, let path = harness.path else { return }
    let store = PluginStore.shared
    let name = plugin ?? store.freeName(request)
    let folder = store.root.appendingPathComponent(name, isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    } catch {
      log = [error.localizedDescription]
      return
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = harness.arguments(prompt: Harness.brief(request, editing: plugin != nil), folder: folder)
    process.currentDirectoryURL = folder
    var environment = Harness.environment
    environment["PWD"] = folder.path
    if harness == .openCode {
      environment["OPENCODE_CONFIG_CONTENT"] = #"{"permission":{"bash":"deny","external_directory":"deny","webfetch":"deny"}}"#
    }
    process.environment = environment
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    process.standardInput = FileHandle.nullDevice
    do { try process.run() } catch {
      log = [error.localizedDescription]
      return
    }
    self.process = process
    running = true
    made = nil
    log = ["\(harness.rawValue) is working…"]
    Task {
      do {
        for try await line in pipe.fileHandleForReading.bytes.lines {
          if let text = Harness.readable(line) { log = Array((log + [text]).suffix(200)) }
        }
      } catch {
        log.append(error.localizedDescription)
      }
      while process.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
      finish(folder, status: process.terminationStatus)
    }
  }

  private func finish(_ folder: URL, status: Int32) {
    running = false
    process = nil
    let store = PluginStore.shared
    store.reload()
    if store.plugins.contains(where: { $0.id == folder.lastPathComponent }) {
      made = folder.lastPathComponent
      log.append(status == 0 ? "Done. Read it below, then turn it on." : "Stopped early. Check the code before using it.")
    } else {
      log.append("No plugin was made (code \(status)).")
      if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
        try? FileManager.default.removeItem(at: folder)
      }
    }
  }

  func stop() { process?.terminate() }
}

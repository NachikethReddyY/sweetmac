import Foundation

/// The models Claude Code offers under these short names.
enum SkyModel: String, CaseIterable, Identifiable {
  case opus, sonnet, haiku
  var id: Self { self }
}

/// Why there is no answer, in words for the panel.
enum SkyProblem: Error, Equatable {
  case notInstalled, signedOut, unsafe, offline, timeout, died
  /// The plan's limit, or anything else, as Claude Code put it.
  case limit(String), other(String)

  var message: String {
    switch self {
    case .notInstalled:
      "Claude Code isn’t installed. Install it, sign in by running “claude” in Terminal, then ask again."
    case .signedOut: "Claude Code isn’t signed in. Open Terminal, run “claude auth login”, then ask again."
    case .unsafe: "Claude Code had tools it shouldn’t have here, so Sky High stopped it."
    case .offline: "Can’t reach Claude. Check your internet connection, then ask again."
    case .timeout: "Claude took too long to answer. Ask again."
    case .died: "Claude Code stopped unexpectedly. Ask again."
    case .limit(let text): "You’ve reached the limit of your Claude plan. \(text)"
    case .other(let text): text.isEmpty ? "Claude couldn’t answer. Ask again." : "Claude couldn’t answer: \(text)"
    }
  }
}

/// How Claude Code is started, and what its output means.
enum SkyAgent {
  static let guide = URL(string: "https://code.claude.com/docs/en/setup")!

  /// Every limit is here. Without them the agent has a shell, your files and your connected accounts.
  static func arguments(model: SkyModel) -> [String] {
    [
      "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
      // No tools, no servers, none of your settings, hooks, skills or browser, and nothing saved.
      "--tools", "", "--strict-mcp-config", "--setting-sources", "", "--disable-slash-commands", "--no-chrome",
      "--no-session-persistence",
      "--model", model.rawValue, "--system-prompt", SkyPrompt.system,
    ]
  }

  /// Only what it needs to run and sign in, so nothing in Sweetmac's own environment can widen what it may do.
  static func environment(_ own: [String: String] = Harness.environment) -> [String: String] {
    let kept = [
      "PATH", "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "CLAUDE_CONFIG_DIR", "NODE_EXTRA_CA_CERTS",
      "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "https_proxy", "http_proxy", "no_proxy",
    ]
    var environment = own.filter { kept.contains($0.key) }
    environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
    environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
    return environment
  }

  /// Claude Code only lists its tools once it has a message. This one it answers itself, without asking Claude,
  /// so the list can be checked before anything from the screen is sent.
  static let greeting = SkyPrompt.message("/context")
  static let interrupt = SkyPrompt.line([
    "type": "control_request", "request_id": "stop", "request": ["subtype": "interrupt"],
  ])

  enum Event: Equatable {
    /// It has said what it can use: nothing, or something.
    case safe, unsafe
    case began
    case text(String)
    case retrying(offline: Bool)
    /// A reason that comes just ahead of the end.
    case trouble(SkyProblem)
    case finished(String)
    case failed(SkyProblem)
  }

  /// One line of output, or nil for bookkeeping.
  static func event(_ line: String) -> Event? {
    guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
    switch json["type"] as? String {
    case "system":
      switch json["subtype"] as? String {
      case "init":
        // A list that is missing counts as one that isn't empty.
        let tools = json["tools"] as? [Any], servers = json["mcp_servers"] as? [Any]
        return tools?.isEmpty == true && servers?.isEmpty == true ? .safe : .unsafe
      case "api_retry":
        return .retrying(offline: json["error_status"] as? Int == nil && json["attempt"] as? Int ?? 0 >= 4)
      default: return nil
      }
    case "stream_event":
      let event = json["event"] as? [String: Any]
      switch event?["type"] as? String {
      case "message_start": return .began
      case "content_block_start":
        let kind = (event?["content_block"] as? [String: Any])?["type"] as? String ?? ""
        return kind.hasSuffix("tool_use") ? .unsafe : nil
      case "content_block_delta":
        let delta = event?["delta"] as? [String: Any]
        return delta?["type"] as? String == "text_delta" ? (delta?["text"] as? String).map(Event.text) : nil
      default: return nil
      }
    case "assistant":
      guard let error = json["error"] as? String else { return nil }
      let content = (json["message"] as? [String: Any])?["content"] as? [[String: Any]]
      return .trouble(problem(error, status: nil, text: content?.first?["text"] as? String ?? ""))
    case "result":
      let text = json["result"] as? String ?? ""
      guard json["is_error"] as? Bool == true || json["subtype"] as? String != "success" else { return .finished(text) }
      return .failed(problem(json["api_error"] as? String ?? "", status: json["api_error_status"] as? Int, text: text))
    default: return nil
    }
  }

  static func problem(_ code: String, status: Int?, text: String) -> SkyProblem {
    let words = text.lowercased()
    if status == 401 || ["authentication_failed", "no_credential"].contains(code) || words.contains("/login") {
      return .signedOut
    }
    if status == 429 || ["rate_limit", "billing_error"].contains(code) || words.contains("limit reached")
      || words.range(of: #"hit your .*limit"#, options: .regularExpression) != nil
    { return .limit(text) }
    if words.contains("unable to connect") || words.contains("connection error") { return .offline }
    return .other(text)
  }

  /// Whether Claude Code has an account, by asking it. Nil when it doesn't say.
  static func signedIn() async -> Bool? {
    guard let path = Harness.claude.path else { return nil }
    return await Task.detached { () -> Bool? in
      let process = Process(), pipe = Pipe()
      process.executableURL = URL(fileURLWithPath: path)
      process.arguments = ["auth", "status"]
      process.environment = environment()
      process.currentDirectoryURL = FileManager.default.temporaryDirectory
      process.standardOutput = pipe
      process.standardError = FileHandle.nullDevice
      process.standardInput = FileHandle.nullDevice
      guard (try? process.run()) != nil else { return nil }
      DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if process.isRunning { process.terminate() } }
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["loggedIn"] as? Bool
    }.value
  }
}

/// Puts lines back together from the pieces a pipe delivers.
struct SkyLines {
  private var rest = Data()

  mutating func add(_ data: Data) -> [String] {
    rest += data
    var parts = rest.split(separator: 10, omittingEmptySubsequences: false)
    rest = Data(parts.removeLast())
    return parts.filter { !$0.isEmpty }.map { String(decoding: $0, as: UTF8.self) }
  }
}

/// One conversation: a Claude Code process that stays for the follow-up questions.
@MainActor final class SkySession {
  enum State { case checking, idle, answering, stopping, ended }

  private(set) var state = State.checking { didSet { heard = ProcessInfo.processInfo.systemUptime } }
  /// Only what belongs to an answer, and at most one failure, after which it is over.
  private let on: (SkyAgent.Event) -> Void
  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  /// A picture is more than a pipe holds, so writing would make the app wait.
  private let writing = DispatchQueue(label: "Sky High input")
  private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SkyHigh-\(UUID().uuidString)")
  private var lines = SkyLines()
  private var checked = false
  private var trouble: SkyProblem?
  private var heard = ProcessInfo.processInfo.systemUptime
  private var watch: Task<Void, Never>?

  init(path: String, arguments: [String], on: @escaping (SkyAgent.Event) -> Void) throws {
    self.on = on
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.environment = SkyAgent.environment()
    process.currentDirectoryURL = folder
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    // Writing to a process that has gone must fail, not end Sweetmac.
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    output.fileHandleForReading.readabilityHandler = { [weak self] handle in
      let data = handle.availableData
      if data.isEmpty { handle.readabilityHandler = nil }
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(data) } }
    }
    do { try process.run() } catch {
      output.fileHandleForReading.readabilityHandler = nil
      try? FileManager.default.removeItem(at: folder)
      throw error
    }
    write(SkyAgent.greeting)
    watch = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        self?.checkTime()
      }
    }
  }

  var pid: pid_t { process.processIdentifier }

  /// Refused until the process has shown that it has no tools.
  func ask(_ message: Data) {
    guard state == .idle, checked else { return }
    trouble = nil
    state = .answering
    write(message)
  }

  /// Stops the answer and keeps the conversation.
  func stop() {
    guard state == .answering else { return }
    state = .stopping
    write(SkyAgent.interrupt)
  }

  /// Ends the process. `now` waits for it to go, for when the app is quitting.
  func end(now: Bool = false) {
    guard state != .ended else { return }
    state = .ended
    watch?.cancel()
    output.fileHandleForReading.readabilityHandler = nil
    let process = process, input = input
    process.terminate()
    writing.async { try? input.fileHandleForWriting.close() }
    let kill = { if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) } }
    if now {
      for _ in 0..<50 where process.isRunning { usleep(10_000) }
      kill()
    } else {
      DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: kill)
    }
    try? FileManager.default.removeItem(at: folder)
  }

  private func write(_ data: Data) {
    let handle = input.fileHandleForWriting
    // A failure shows up as the end of its output.
    writing.async { try? handle.write(contentsOf: data) }
  }

  private func fail(_ problem: SkyProblem) {
    guard state != .ended else { return }
    end()
    on(.failed(problem))
  }

  private func receive(_ data: Data) {
    guard state != .ended else { return }
    guard !data.isEmpty else { return fail(trouble ?? .died) }
    for line in lines.add(data) where state != .ended { handle(SkyAgent.event(line)) }
  }

  private func handle(_ event: SkyAgent.Event?) {
    if case .retrying(let offline) = event {
      // Not a sign of life: the time limit still applies.
      if offline { fail(.offline) } else if state == .answering { on(.retrying(offline: false)) }
      return
    }
    heard = ProcessInfo.processInfo.systemUptime
    switch event {
    case .safe: checked = true
    case .unsafe: fail(.unsafe)
    case .trouble(let problem): trouble = problem
    case .finished, .failed:
      let before = state
      if before == .checking {
        if case .failed(let problem) = event { return fail(problem) }
        guard checked else { return fail(.unsafe) }
      }
      state = .idle
      guard before == .answering, let event else { return }
      if case .failed(let problem) = event, let trouble, case .other = problem { on(.failed(trouble)) } else { on(event) }
    case .began, .text: if state == .answering, let event { on(event) }
    case .retrying, nil: break
    }
  }

  private func checkTime() {
    let quiet = ProcessInfo.processInfo.systemUptime - heard
    switch state {
    case .checking where quiet > 30, .answering where quiet > 90, .stopping where quiet > 5: fail(.timeout)
    default: break
    }
  }
}

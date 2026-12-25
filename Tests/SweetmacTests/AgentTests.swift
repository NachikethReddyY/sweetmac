import XCTest

@testable import Sweetmac

final class AgentTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_000_000)

  private func line(_ value: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self)
  }
  private func use(_ id: String, _ tool: String, _ input: [String: Any]) -> String {
    line([
      "type": "assistant", "cwd": "/a/shop",
      "message": ["stop_reason": "tool_use", "content": [["type": "tool_use", "id": id, "name": tool, "input": input]]],
    ])
  }
  private func result(_ id: String) -> String {
    line(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": id]]]])
  }

  func testClaudeAtWork() throws {
    let lines = [
      "half a line\"}",
      line(["type": "last-prompt", "lastPrompt": "Dark mode\nfor the site"]),
      use("1", "Read", ["file_path": "/a/shop/Header.tsx"]), result("1"),
      use("2", "Bash", ["command": "npm run build"]),
    ]
    let session = try XCTUnwrap(AgentLog.claude(lines, id: "s", modified: now, now: now))
    XCTAssertEqual(session.state, .working)
    XCTAssertEqual(session.name, "Dark mode")
    XCTAssertEqual(session.folder, "shop")
    XCTAssertEqual(session.steps.map(\.text), ["Read Header.tsx", "Run npm run build"])
    XCTAssertEqual(session.steps.map(\.done), [true, false])
    // A tool that has written nothing for long enough is no longer believed to be running.
    let later = try XCTUnwrap(AgentLog.claude(lines, id: "s", modified: now, now: now + 3600))
    XCTAssertEqual(later.state, .idle)
  }

  func testClaudeFinishedOrInterruptedAndHelpersAreLeftOut() throws {
    let done = [
      use("1", "Edit", ["file_path": "/x/A.swift"]), result("1"),
      line(["type": "assistant", "isSidechain": true, "message": ["content": [["type": "text", "text": "helper"]]]]),
      line(["type": "assistant", "message": ["stop_reason": "end_turn", "content": [["type": "text", "text": " All set. "]]]]),
    ]
    let session = try XCTUnwrap(AgentLog.claude(done, id: "s", modified: now, now: now))
    XCTAssertEqual(session.state, .done)
    XCTAssertEqual(session.message, "All set.")
    let stopped = [
      use("1", "Bash", ["command": "sleep 9"]),
      line(["type": "user", "message": ["content": [["type": "text", "text": "[Request interrupted by user]"]]]]),
    ]
    XCTAssertEqual(AgentLog.claude(stopped, id: "s", modified: now, now: now)?.state, .done)
    XCTAssertNil(AgentLog.claude([line(["type": "mode"])], id: "s", modified: now, now: now))
  }

  func testCodex() throws {
    func item(_ type: String, _ payload: [String: Any]) -> String { line(["type": type, "payload": payload]) }
    var lines = [
      item("event_msg", ["type": "task_started"]),
      item("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": "Fix the tests"]]]),
      item("response_item", ["type": "custom_tool_call", "call_id": "c", "name": "exec", "input": "await tools.exec_command({cmd: \"swift test\"})"]),
    ]
    let busy = try XCTUnwrap(AgentLog.codex(lines, id: "r", folder: "app", modified: now, now: now))
    XCTAssertEqual(busy.state, .working)
    XCTAssertEqual(busy.name, "Fix the tests")
    XCTAssertEqual(busy.steps.map(\.text), ["Run swift test"])
    lines += [
      item("response_item", ["type": "custom_tool_call_output", "call_id": "c"]),
      item("event_msg", ["type": "task_complete", "last_agent_message": "Fixed."]),
    ]
    let done = try XCTUnwrap(AgentLog.codex(lines, id: "r", folder: "app", modified: now, now: now))
    XCTAssertEqual(done.state, .done)
    XCTAssertEqual(done.message, "Fixed.")
  }

  func testReaderSkipsHelpersAndOldSessions() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let project = home.appending(path: ".claude/projects/p")
    try FileManager.default.createDirectory(at: project.appending(path: "s/subagents"), withIntermediateDirectories: true)
    let text = Data(use("1", "Read", ["file_path": "/a/B"]).utf8)
    try text.write(to: project.appending(path: "s.jsonl"))
    try text.write(to: project.appending(path: "s/subagents/helper.jsonl"))
    try text.write(to: project.appending(path: "old.jsonl"))
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: project.appending(path: "old.jsonl").path)
    let found = await AgentReader(home: home).sessions()
    XCTAssertEqual(found.map(\.id), ["s"])
  }
}

final class FileDragTests: XCTestCase {
  func testAFilesPictureIsUnderThePointerAndACardHangsBesideIt() {
    let point = CGPoint(x: 500, y: 300)
    XCTAssertEqual(
      FileDrag.frame(at: point, size: CGSize(width: 64, height: 40), centred: true),
      CGRect(x: 468, y: 280, width: 64, height: 40))
    XCTAssertEqual(
      FileDrag.frame(at: point, size: CGSize(width: 150, height: 142), centred: false),
      CGRect(x: 405, y: 171, width: 150, height: 142))
  }
}

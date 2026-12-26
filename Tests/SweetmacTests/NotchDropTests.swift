import AppKit
import XCTest

@testable import Sweetmac

final class NotchDropTests: XCTestCase {
  private var folder = FileManager.default.temporaryDirectory

  override func setUp() {
    folder = FileManager.default.temporaryDirectory.appending(path: "notch-drop-\(UUID().uuidString)")
  }
  override func tearDown() { try? FileManager.default.removeItem(at: folder) }

  func testTextAndLinksBecomeFilesThatCanBeDraggedOut() throws {
    let note = try XCTUnwrap(NotchDrop.keep(text: "Buy: tea/coffee\nand milk", in: folder))
    XCTAssertEqual(note.lastPathComponent, "Buy- tea-coffee.txt")
    XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "Buy: tea/coffee\nand milk")
    // Never over what is there.
    XCTAssertEqual(NotchDrop.keep(text: "Buy: tea/coffee", in: folder)?.lastPathComponent, "Buy- tea-coffee 2.txt")
    let link = try XCTUnwrap(NotchDrop.keep(text: " https://example.com/a?b=1 ", in: folder))
    XCTAssertEqual(link.lastPathComponent, "example.com.webloc")
    let saved = try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: link))
    XCTAssertEqual(saved["URL"], "https://example.com/a?b=1")
    XCTAssertNil(NotchDrop.keep(text: "  \n ", in: folder))
    XCTAssertEqual(NotchDrop.keep(text: "../..", in: folder)?.deletingLastPathComponent().path, folder.path)
  }

  func testATextProviderIsKept() async throws {
    let file = await NotchDrop.file(from: NSItemProvider(object: "hello there" as NSString), saveTo: folder)
    XCTAssertEqual(file?.lastPathComponent, "hello there.txt")
  }

  @MainActor func testFinderPasteboardKeepsOriginalFilesInsteadOfTextContents() {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let files = [folder.appending(path: "A note.txt"), folder.appending(path: "B #2.txt")]
    let items = files.map { file in
      let item = NSPasteboardItem()
      item.setString(file.absoluteString, forType: .fileURL)
      item.setString("Contents of the file", forType: .string)
      return item
    }
    XCTAssertTrue(pasteboard.writeObjects(items))
    XCTAssertEqual(NotchDrop.fileURLs(from: pasteboard), files)
  }

  @MainActor func testOnlyACarriedThingNearTheNotchOpensTheShelf() {
    let pasteboard = NSPasteboard(name: .init("notch-drop-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    let watch = NotchDragWatch(pasteboard: pasteboard)
    watch.zone = { CGRect(x: 0, y: 900, width: 400, height: 100) }
    var seen: [Bool] = []
    watch.changed = { seen.append($0) }
    let near = CGPoint(x: 200, y: 1000)
    // A window being moved carries nothing.
    watch.handle(.leftMouseDown, at: .zero)
    watch.handle(.leftMouseDragged, at: near)
    XCTAssertEqual(seen, [])
    watch.handle(.leftMouseDown, at: .zero)
    pasteboard.clearContents()
    pasteboard.setString("hello", forType: .string)
    watch.handle(.leftMouseDragged, at: CGPoint(x: 200, y: 500))
    XCTAssertEqual(seen, [])
    watch.handle(.leftMouseDragged, at: near)
    watch.handle(.leftMouseDragged, at: near)
    watch.handle(.leftMouseUp, at: near)
    XCTAssertEqual(seen, [true, false])
  }

  @MainActor func testActivitiesCanBeLeftOutAndAreRemembered() throws {
    _ = NSApplication.shared
    let suite = "notch-drop-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let controller = NotchController(defaults: defaults)
    XCTAssertTrue(controller.arrangement.announces(.music))
    controller.arrangement.announce(.music, false)
    let again = NotchController(defaults: defaults)
    XCTAssertFalse(again.arrangement.announces(.music))
    XCTAssertTrue(again.arrangement.announces(.focus))
  }

  func testTheQuestionAnAgentAsksIsRead() throws {
    let record: [String: Any] = [
      "type": "assistant",
      "message": [
        "stop_reason": "tool_use",
        "content": [
          [
            "type": "tool_use", "id": "1", "name": "AskUserQuestion",
            "input": ["questions": [["question": "Which colour?"]]],
          ]
        ],
      ],
    ]
    let line = String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self)
    let session = try XCTUnwrap(AgentLog.claude([line], id: "s", modified: .now))
    XCTAssertEqual(session.askedText, "Which colour?")
  }
}

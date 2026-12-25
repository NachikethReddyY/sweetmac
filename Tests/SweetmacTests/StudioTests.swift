import XCTest

@testable import Sweetmac

@MainActor final class StudioTests: XCTestCase {
  private var root: URL!
  private var defaults: UserDefaults!
  private let suite = "StudioTests"

  override func setUp() async throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("studio-\(UUID().uuidString)/Plugins")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defaults = UserDefaults(suiteName: suite)
    defaults.removePersistentDomain(forName: suite)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    defaults.removePersistentDomain(forName: suite)
  }

  func testAPluginStaysOffUntilAllowedAndAnyChangeTurnsItOff() throws {
    let store = PluginStore(root: root, defaults: defaults)
    store.add(PluginStarter.all[0])
    var plugin = try XCTUnwrap(store.plugins.first)
    XCTAssertFalse(store.isOn(plugin))
    store.turnOn(plugin)
    XCTAssertTrue(store.isOn(plugin))
    XCTAssertFalse(store.changed(plugin))
    try Data("extra".utf8).write(to: plugin.folder.appendingPathComponent("helper.sh"))
    store.reload()
    plugin = try XCTUnwrap(store.plugins.first)
    XCTAssertFalse(store.isOn(plugin))
    XCTAssertTrue(store.changed(plugin))
  }

  func testLinksAndOutsideScriptsAreNotLoaded() throws {
    let folder = root.appendingPathComponent("sly")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"name":"Sly","script":"../other.sh"}"#.utf8).write(to: folder.appendingPathComponent("plugin.json"))
    try Data().write(to: root.appendingPathComponent("other.sh"))
    XCTAssertNil(PluginStore.load(folder))
    try Data(#"{"name":"Sly","script":"main.sh"}"#.utf8).write(to: folder.appendingPathComponent("plugin.json"))
    try FileManager.default.createSymbolicLink(
      at: folder.appendingPathComponent("main.sh"), withDestinationURL: root.appendingPathComponent("other.sh"))
    XCTAssertNil(PluginStore.load(folder))
  }

  func testStartersPrintACard() async throws {
    let store = PluginStore(root: root, defaults: defaults)
    PluginStarter.all.forEach(store.add)
    XCTAssertEqual(store.plugins.count, PluginStarter.all.count)
    for plugin in store.plugins {
      let result = await PluginStore.execute(plugin, argument: nil, data: root.appendingPathComponent("data"))
      let card = PluginOutput.parse(try result.get())
      XCTAssertFalse(card.title.isEmpty, plugin.id)
      XCTAssertFalse(card.rows.isEmpty, plugin.id)
    }
  }

  func testCardsFromJSONAndPlainText() {
    let card = PluginOutput.parse(#"{"title":"3","rows":[{"label":"a","value":"1"}],"actions":[{"title":"Go","arg":"go"}]}"#)
    XCTAssertEqual(card.title, "3")
    XCTAssertEqual(card.rows, [.init(label: "a", value: "1")])
    XCTAssertEqual(card.actions, [.init(title: "Go", arg: "go")])
    let text = PluginOutput.parse("Head\n\none\ntwo\n")
    XCTAssertEqual(text.title, "Head")
    XCTAssertEqual(text.rows.map(\.label), ["one", "two"])
  }

  func testAgentLinesBecomeReadable() {
    XCTAssertEqual(
      Harness.readable(
        #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/x/main.sh"}}]}}"#),
      "→ Write main.sh")
    XCTAssertEqual(Harness.readable(#"{"type":"item.completed","item":{"type":"agent_message","text":"Done"}}"#), "Done")
    XCTAssertEqual(Harness.readable(#"{"type":"text","part":{"text":"Hi"}}"#), "Hi")
    XCTAssertEqual(Harness.readable("plain warning"), "plain warning")
    XCTAssertNil(Harness.readable(#"{"type":"system","subtype":"init"}"#))
  }

  func testFolderNames() throws {
    let store = PluginStore(root: root, defaults: defaults)
    XCTAssertEqual(store.freeName("Show my ../../ GitHub reviews, please"), "show-my-github-reviews")
    try FileManager.default.createDirectory(at: root.appendingPathComponent("plugin"), withIntermediateDirectories: true)
    XCTAssertEqual(store.freeName("✨"), "plugin-2")
  }

  func testLayoutKeepsNewThingsAndReorders() {
    var layout = NotchLayout(pages: ["Tray", "Nook", "Gone"], widgets: ["To-dos"])
    XCTAssertEqual(Array(layout.orderedPages.prefix(2)), [.tray, .nook])
    XCTAssertEqual(layout.orderedPages.count, NotchTab.allCases.count)
    XCTAssertEqual(layout.orderedWidgets.first, .todos)
    XCTAssertEqual(layout.orderedWidgets.count, NookWidget.allCases.count)
    var list = ["a", "b", "c"]
    NotchLayout.move("a", onto: "c", in: &list)
    XCTAssertEqual(list, ["b", "c", "a"])
    XCTAssertEqual(NotchLayout().nookSize.width, 783)
    layout.hiddenWidgets = ["Player", "System", "Timer", "To-dos"]
    XCTAssertEqual(layout.nookSize.width, 420)
  }

  func testOptionalBlocksStartOffAndOnlyFitWhileThereIsRoom() {
    var layout = NotchLayout()
    XCTAssertFalse(layout.shows(.mirror))
    layout.show(.mirror, true)
    XCTAssertTrue(layout.shows(.mirror))
    NookWidget.allCases.forEach { layout.show($0, true) }
    XCTAssertLessThanOrEqual(layout.nookSize.width, NotchLayout.widest)
    XCTAssertLessThan(layout.shownWidgets.count, NookWidget.allCases.count)
    layout.widths["Player"] = 9999
    XCTAssertEqual(layout.width(.player), NotchLayout.range(.player).upperBound)
  }

  func testSideButtonsMoveBetweenSidesAndOldLayoutsStillLoad() throws {
    var sides = NotchLayout()
    sides.place("Mute", onLeft: false, before: "Settings")
    XCTAssertEqual(sides.right, ["Mute", "Settings"])
    sides.place("Mute", onLeft: true)
    XCTAssertEqual(sides.left, ["Mute"])
    XCTAssertEqual(sides.right, ["Settings"])
    ["Notes", "Studio", "Clipboard"].forEach { sides.place($0, onLeft: true) }
    XCTAssertEqual(sides.left.count, NotchLayout.perSide)
    let old = try JSONDecoder().decode(NotchLayout.self, from: Data(#"{"pages":["Tray"]}"#.utf8))
    XCTAssertEqual(old.orderedPages.first, .tray)
    XCTAssertTrue(old.glass)
  }
}

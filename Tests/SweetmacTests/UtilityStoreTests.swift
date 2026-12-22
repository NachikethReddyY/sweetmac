import SwiftUI
import XCTest

@testable import Sweetmac

final class UtilityStoreTests: XCTestCase {
  func testInstallDisableAndUninstall() throws {
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = UtilityStore(defaults: defaults)
    var changes = [Bool]()
    let observation = store.clipboardEnabled.sink { changes.append($0) }
    store.setEnabled(false, for: .clipboard)
    XCTAssertEqual(UtilityStore(defaults: defaults).state(for: .clipboard), .disabled)
    store.uninstall(.clipboard)
    store.uninstall(.care)
    store.setEnabled(true, for: .clipboard)
    let empty = UtilityStore(defaults: defaults)
    XCTAssertFalse(empty.isInstalled(.clipboard))
    XCTAssertFalse(empty.isInstalled(.care))
    store.install(.clipboard)
    XCTAssertTrue(UtilityStore(defaults: defaults).isEnabled(.clipboard))
    XCTAssertEqual(changes, [true, false, true])
    observation.cancel()
  }

  @MainActor func testEverySidebarRowOpensItsPage() async throws {
    _ = NSApplication.shared
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let navigation = SuiteNavigation()
    let host = NSHostingView(
      rootView: SuiteView(
        navigation: navigation, history: History(), care: CareModel(),
        converter: ConverterModel(), store: UtilityStore(defaults: defaults)))
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 960, height: 680), styleMask: .titled,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(500))
    func table(_ view: NSView) -> NSTableView? {
      view as? NSTableView ?? view.subviews.lazy.compactMap(table).first
    }
    let sidebar = try XCTUnwrap(table(host))
    func open(_ row: Int) async throws -> SuitePage {
      sidebar.selectRowIndexes([row], byExtendingSelection: false)
      try await Task.sleep(for: .milliseconds(200))
      return navigation.page
    }
    var pages: [SuitePage] = []
    for row in 0..<sidebar.numberOfRows {
      let page = try await open(row)
      if pages.last != page { pages.append(page) }
    }
    XCTAssertEqual(pages, [.library, .clipboard, .care, .permissions, .general])
    let discover = try await open(0)
    XCTAssertEqual(discover, .library)
  }

  func testDisableUnloadsWithoutErasingData() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = History(directory: directory)
    history.insert(.text("existing"))
    history.setActive(false)
    XCTAssertTrue(history.clips.isEmpty)
    history.insert(.text("ignored"))
    XCTAssertTrue(history.clips.isEmpty)
    let disabled = History(directory: directory, active: false)
    XCTAssertTrue(disabled.clips.isEmpty)
    disabled.setActive(true)
    XCTAssertEqual(disabled.clips.map(\.payload), [.text("existing")])
  }

  @MainActor func testMenuBarMark() throws {
    let icon = Brand.menuIcon()
    XCTAssertTrue(icon.isTemplate)
    XCTAssertEqual(icon.size.width, 18)
    XCTAssertNotNil(icon.tiffRepresentation)
  }
}

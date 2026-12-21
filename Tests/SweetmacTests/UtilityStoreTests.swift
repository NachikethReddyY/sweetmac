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

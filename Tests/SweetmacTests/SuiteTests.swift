import SwiftUI
import XCTest

@testable import Sweetmac

final class SuiteTests: XCTestCase {
  func testClipboardPreferences() throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let history = History(preferences: defaults)
    history.captureImages = false
    history.captureText = false
    history.pasteOnReturn = false
    history.insert(.text("skip"))
    history.insert(.image(Data([1])))
    history.insert(.files([URL(fileURLWithPath: "/tmp/example")]))
    XCTAssertEqual(history.clips.count, 1)
    history.paused = true
    let restored = History(preferences: defaults)
    XCTAssertTrue(restored.paused)
    XCTAssertFalse(restored.pasteOnReturn)
    restored.paused = false
    XCTAssertFalse(restored.accepts(.text("skip")))
    XCTAssertFalse(restored.accepts(.image(Data())))
    XCTAssertTrue(restored.accepts(.files([])))
  }

  @MainActor func testSuiteLayout() throws {
    _ = NSApplication.shared
    for page in SuitePage.allCases {
      let navigation = SuiteNavigation()
      navigation.page = page
      let root = SuiteView(
        navigation: navigation, history: History(), care: CareModel(), converter: ConverterModel())
      let controller = NSHostingController(rootView: root)
      let window = NSWindow(contentViewController: controller)
      window.appearance = NSAppearance(named: page == .care || page == .general ? .darkAqua : .aqua)
      window.setContentSize(NSSize(width: 940, height: 660))
      let view = controller.view
      window.displayIfNeeded()
      view.layoutSubtreeIfNeeded()
      XCTAssertEqual(view.bounds.width, 940)
      if let path = ProcessInfo.processInfo.environment["SUITE_CAPTURE"] {
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(
          to: URL(fileURLWithPath: path + String(describing: page) + ".png"))
      }
    }
  }
}

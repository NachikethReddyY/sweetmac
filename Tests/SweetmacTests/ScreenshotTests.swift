import SwiftUI
import XCTest

@testable import Sweetmac

final class ScreenshotTests: XCTestCase {
  func testPickerOptions() {
    XCTAssertEqual(ShotMode.area.arguments(shadow: true, cursor: true), ["-i"])
    XCTAssertEqual(ShotMode.window.arguments(shadow: false, cursor: true), ["-i", "-W", "-o"])
    XCTAssertEqual(ShotMode.display.arguments(shadow: false, cursor: false), ["-m"])
    XCTAssertEqual(ShotMode.display.arguments(shadow: true, cursor: true), ["-m", "-C"])
  }

  @MainActor func testPNGPreservesRetinaPixels() throws {
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 160,
        pixelsHigh: 90, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = NSSize(width: 80, height: 45)
    let image = NSImage(size: bitmap.size)
    image.addRepresentation(bitmap)
    let result = try XCTUnwrap(NSBitmapImageRep(data: ScreenshotController.png(image)))
    XCTAssertEqual(result.pixelsWide, 160)
    XCTAssertEqual(result.pixelsHigh, 90)
  }

  @MainActor func testPreviewAndRecognition() async throws {
    _ = NSApplication.shared
    let size = NSSize(width: 600, height: 120)
    let image = NSImage(size: size, flipped: false) { rect in
      NSColor.white.setFill()
      rect.fill()
      ("Sample Text" as NSString).draw(
        at: NSPoint(x: 36, y: 24),
        withAttributes: [.font: NSFont.systemFont(ofSize: 52), .foregroundColor: NSColor.black])
      return true
    }
    let view = NSHostingView(rootView: ShotPreview(image: image, controller: .shared))
    XCTAssertEqual(view.fittingSize.width, 264, accuracy: 1)
    XCTAssertGreaterThan(view.fittingSize.height, 100)
    let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let text = try await ScreenshotController.recognize(pixels)
    XCTAssertTrue(text.contains("Sample Text"), text)
  }

  @MainActor func testSaving() throws {
    XCTAssertNil(ScreenshotController.saveFolder("ask"))
    XCTAssertEqual(ScreenshotController.saveFolder("")?.lastPathComponent, "Desktop")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("source.webp")
    try Data("one".utf8).write(to: file)
    let first = try ScreenshotController.place(file, in: folder, name: "Shot 1.0")
    let second = try ScreenshotController.place(file, in: folder, name: "Shot 1.0")
    XCTAssertEqual(first.lastPathComponent, "Shot 1.0.webp")
    XCTAssertEqual(second.lastPathComponent, "Shot 1.0 2.webp")
  }

  func testCardLayout() {
    var layout = ShotCardLayout.standard
    layout[.topLeft] = .copy
    XCTAssertEqual(layout[.topLeft], .copy)
    XCTAssertEqual(layout[.first], .pin, "Actions swap instead of repeating")
    layout[.second] = .none
    layout[.first] = .none
    XCTAssertEqual(ShotCardLayout(rawValue: layout.rawValue), layout)
    XCTAssertNil(ShotCardLayout(rawValue: "copy,unknown"))
  }

  @MainActor func testShortcuts() throws {
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let shortcuts = ShotShortcuts(defaults: defaults)
    XCTAssertEqual(Set(shortcuts.keys.values.map(\.label)).count, ShotCommand.allCases.count)
    for command in ShotCommand.allCases {
      XCTAssertEqual(ShotCommand(hotKeyID: command.hotKeyID), command)
    }
    XCTAssertNil(ShotCommand(hotKeyID: 1))
    shortcuts.set(ShotCommand.area.standard, for: .window)
    XCTAssertNotNil(shortcuts.problems[.window])
    XCTAssertEqual(shortcuts.keys[.window], ShotCommand.window.standard)
    shortcuts.set(nil, for: .area)
    shortcuts.set(ShotCommand.area.standard, for: .window)
    XCTAssertNil(shortcuts.problems[.window])
    let saved = ShotShortcuts(defaults: defaults)
    XCTAssertNil(saved.keys[.area])
    XCTAssertEqual(saved.keys[.window], ShotCommand.area.standard)
    saved.reset()
    XCTAssertEqual(saved.keys[.area], ShotCommand.area.standard)
  }

  @MainActor func testInstalledPage() throws {
    _ = NSApplication.shared
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = UtilityStore(defaults: defaults)
    XCTAssertFalse(store.isInstalled(.screenshot))
    store.install(.screenshot)
    XCTAssertTrue(UtilityStore(defaults: defaults).isEnabled(.screenshot))
    let navigation = SuiteNavigation()
    navigation.page = .screenshot
    let root = SuiteView(
      navigation: navigation, history: History(), care: CareModel(),
      converter: ConverterModel(), store: store)
    let view = NSHostingView(rootView: root)
    view.frame.size = NSSize(width: 820, height: 570)
    view.layoutSubtreeIfNeeded()
    XCTAssertEqual(view.bounds.width, 820)
    store.setEnabled(false, for: .screenshot)
    XCTAssertEqual(store.state(for: .screenshot), .disabled)
    store.uninstall(.screenshot)
    XCTAssertFalse(store.isInstalled(.screenshot))
  }
}

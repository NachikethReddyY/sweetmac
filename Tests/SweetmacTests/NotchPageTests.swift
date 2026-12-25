import SwiftUI
import XCTest

@testable import Sweetmac

final class NotchPageTests: XCTestCase {
  func testPrompterCountsInOnceAndKeepsItsPlace() {
    let start = Date(timeIntervalSince1970: 100)
    var run = PrompterRun()
    run.start(at: start)
    XCTAssertEqual(run.offset(at: start + 2, speed: 1), 0)
    XCTAssertEqual(run.offset(at: start + 5, speed: 1), 2 * PrompterRun.pace)
    run.pause(at: start + 5, speed: 1)
    XCTAssertEqual(run.offset(at: start + 60, speed: 1), 2 * PrompterRun.pace)
    // Going on from the middle needs no countdown.
    run.start(at: start + 60)
    XCTAssertNil(run.countdown)
    XCTAssertEqual(run.offset(at: start + 61, speed: 2), 4 * PrompterRun.pace)
  }

  func testTheRulerFollowsTheFingersAndStaysInRange() {
    XCTAssertEqual(Slide.position(from: 25, moved: -16), 27)
    XCTAssertEqual(Slide.position(from: 25, moved: 12), 23.5)
    XCTAssertEqual(Slide.position(from: 2, moved: 400), 1)
    XCTAssertEqual(Slide.position(from: 80, moved: -400), 90)
  }

  func testOnlyMeetingLinksAreOfferedToJoin() {
    XCTAssertEqual(
      MeetingLink.first(in: [nil, "Room 4", "Join: https://us02web.zoom.us/j/123?pwd=a <end>"])?.absoluteString,
      "https://us02web.zoom.us/j/123?pwd=a")
    XCTAssertEqual(
      MeetingLink.first(in: ["https://meet.google.com/abc-defg"])?.absoluteString, "https://meet.google.com/abc-defg")
    XCTAssertNil(MeetingLink.first(in: ["https://example.com/zoom.us/x", "https://zoom.us.evil.example/j/1"]))
  }

  @MainActor func testTodosAndTrayAreKept() throws {
    let suite = "notch-test-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let folder = FileManager.default.temporaryDirectory.appending(path: suite)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "a.txt")
    try Data("a".utf8).write(to: file)

    let shelf = NotchShelf(defaults: defaults)
    shelf.add(todo: "  Ship  ")
    shelf.add(todo: "   ")
    shelf.add(files: [file, file, folder.appending(path: "gone.txt")])
    let again = NotchShelf(defaults: defaults)
    XCTAssertEqual(again.todos.map(\.title), ["Ship"])
    // A file that has since gone isn't shown.
    XCTAssertEqual(again.files.map(\.lastPathComponent), ["a.txt"])
    again.toggle(again.todos[0].id)
    again.clearDone()
    XCTAssertTrue(again.todos.isEmpty)
    again.remove(files: Set(again.files))
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
  }

  func testConvertingNeverWritesOverAFile() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let png = folder.appending(path: "p.png")
    let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    XCTAssertEqual(NotchShelf.convert(png, to: .jpeg)?.lastPathComponent, "p.jpeg")
    XCTAssertEqual(NotchShelf.convert(png, to: .jpeg)?.lastPathComponent, "p 2.jpeg")
    XCTAssertEqual(NotchShelf.convert(png, to: .png)?.lastPathComponent, "p 2.png")
    XCTAssertEqual(NotchShelf.convert(png, to: .pdf)?.lastPathComponent, "p.pdf")
  }
}

/// Draws each page off screen, to be looked at. `NOTCH_SHOTS=folder swift test --filter NotchShots`
final class NotchShots: XCTestCase {
  @MainActor func testDrawEveryPage() throws {
    guard let folder = ProcessInfo.processInfo.environment["NOTCH_SHOTS"] else {
      throw XCTSkip("Set NOTCH_SHOTS to a folder to draw the notch’s pages.")
    }
    _ = NSApplication.shared
    let suite = "notch-shots-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let controller = NotchController(defaults: defaults)
    controller.shelf.add(todo: "Ship the build")
    controller.shelf.add(todo: "Water the plants")
    controller.shelf.toggle(controller.shelf.todos[1].id)
    controller.shelf.script =
      "Hi, I’m recording this right under my camera. The words I’m reading sit in the notch, so my eyes stay on you."
    controller.shelf.add(files: ["README.md", "Package.swift", "build.sh"].map {
      URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: $0)
    })
    controller.agents.start()
    defer { controller.agents.stop() }
    let focusWas = UtilityStore.shared.state(for: .focus)
    UtilityStore.shared.install(.focus)
    UtilityStore.shared.setEnabled(true, for: .focus)
    defer { if focusWas == .available { UtilityStore.shared.uninstall(.focus) } }
    controller.arrangement.left = [NotchAction.mute.rawValue]
    controller.setExpanded(true)
    defer { controller.setExpanded(false) }
    func draw<Content: View>(_ view: Content, _ size: CGSize, _ name: String) throws {
      let host = NSHostingView(rootView: view)
      let window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      host.safeAreaRegions = []
      window.contentView = host
      window.orderFrontRegardless()
      RunLoop.current.run(until: Date().addingTimeInterval(1.5))
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
      window.orderOut(nil)
    }
    let page = CGSize(width: 760, height: 640)
    try draw(NotchLayoutEditor().background(Color(nsColor: .windowBackgroundColor)), page, "editor")
    print("left actions", controller.actions(left: true), controller.arrangement.left)
    try draw(NotchWidgets().background(Color(nsColor: .windowBackgroundColor)), page, "widgets")
    try draw(StudioView().background(Color(nsColor: .windowBackgroundColor)), page, "studio")
    for tab in NotchTab.allCases {
      controller.show(tab)
      let size = CGSize(
        width: max(controller.size.width + controller.sides, 520) + 24, height: controller.size.height + 68)
      try draw(
        NotchView(controller: controller, media: controller.media, agents: controller.agents, shelf: controller.shelf)
          .background(Color(red: 0.3, green: 0.42, blue: 0.54)), size, "page-\(tab.rawValue)")
    }
  }
}

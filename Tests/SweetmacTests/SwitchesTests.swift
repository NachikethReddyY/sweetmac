import SwiftUI
import XCTest

@testable import Sweetmac

final class SwitchesTests: XCTestCase {
  private let now = Date()

  func testASessionKeepsAwakeUntilItEnds() {
    let rules = AwakeRules()
    XCTAssertEqual(rules.reason(until: now.addingTimeInterval(60), in: .init(), now: now), .session)
    XCTAssertNil(rules.reason(until: now, in: .init(), now: now))
    XCTAssertNil(rules.reason(until: nil, in: .init(), now: now))
  }

  func testTriggersAndTheLowBatteryCutOff() {
    var rules = AwakeRules()
    rules.apps = ["a"]
    XCTAssertEqual(rules.reason(until: nil, in: .init(running: ["a", "b"]), now: now), .app("a"))
    rules.whilePluggedIn = true
    XCTAssertEqual(rules.reason(until: nil, in: .init(), now: now), .pluggedIn)
    XCTAssertNil(rules.reason(until: .distantFuture, in: .init(pluggedIn: false, battery: 15), now: now))
    rules.stopOnLowBattery = false
    XCTAssertEqual(rules.reason(until: .distantFuture, in: .init(pluggedIn: false, battery: 15), now: now), .session)
  }
}

/// Draws the switches off screen and holds a real sleep assertion. `SWITCH_SHOTS=folder swift test --filter SwitchShots`
final class SwitchShots: XCTestCase {
  @MainActor func testDrawAndKeepAwake() throws {
    guard let folder = ProcessInfo.processInfo.environment["SWITCH_SHOTS"] else {
      throw XCTSkip("Set SWITCH_SHOTS to a folder to draw the switches.")
    }
    _ = NSApplication.shared
    func held() throws -> String {
      let process = Process()
      let pipe = Pipe()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
      process.arguments = ["-g", "assertions"]
      process.standardOutput = pipe
      try process.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      return String(decoding: data, as: UTF8.self).split(separator: "\n")
        .filter { $0.contains("Sweetmac is keeping") }.joined(separator: "\n")
    }
    let awake = KeepAwake.shared
    awake.setEnabled(true)
    let was = awake.rules
    defer {
      awake.rules = was
      awake.setEnabled(false)
    }
    // The test must hold whatever the battery is at.
    awake.rules.stopOnLowBattery = false
    awake.rules.displayMaySleep = false
    awake.start(minutes: 15)
    XCTAssertTrue(try held().contains("PreventUserIdleDisplaySleep"))
    awake.rules.displayMaySleep = true
    XCTAssertTrue(try held().contains("PreventUserIdleSystemSleep"))
    awake.rules.displayMaySleep = false
    MacSwitches.shared.refresh()
    print("available:", MacSwitches.shared.available.map(\.rawValue), "on:", MacSwitches.shared.on.map(\.rawValue))

    func draw<Content: View>(_ view: Content, _ size: CGSize, _ name: String) throws {
      let host = NSHostingView(rootView: view)
      let window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.orderFrontRegardless()
      RunLoop.current.run(until: Date().addingTimeInterval(1))
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
      window.orderOut(nil)
    }
    try draw(SwitchesView(), CGSize(width: 640, height: 1000), "page")
    try draw(SwitchGrid().frame(width: 276).padding(12).background(Color(nsColor: .windowBackgroundColor)), CGSize(width: 300, height: 140), "grid")

    awake.stop()
    XCTAssertEqual(try held(), "")
  }
}

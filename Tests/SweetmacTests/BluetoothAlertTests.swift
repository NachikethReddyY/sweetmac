import SwiftUI
import XCTest

@testable import Sweetmac

@MainActor final class BluetoothAlertTests: XCTestCase {
  private var alerts: [DeviceAlert] = []
  private var waits: [@MainActor () -> Void] = []
  private var level: Int?

  private func watch() -> DeviceWatch {
    let watch = DeviceWatch()
    watch.alert = { [unowned self] in alerts.append($0) }
    watch.later = { [unowned self] _, work in waits.append(work) }
    return watch
  }

  private func pods() -> DeviceWatch.Device {
    .init(id: "a", name: "AirPods Pro", kind: .airpodsPro) { [unowned self] in level }
  }

  private func elapse() {
    let now = waits
    waits = []
    now.forEach { $0() }
  }

  func testConnectWaitsForTheBatteryThenDisconnectSays() {
    let watch = watch()
    watch.connected(pods())
    watch.connected(pods())
    XCTAssertTrue(alerts.isEmpty)
    elapse()
    XCTAssertEqual(alerts.map(\.battery), [nil])
    level = 80
    elapse()
    XCTAssertEqual(alerts.map(\.battery), [nil, 80])
    watch.disconnected("a")
    watch.disconnected("a")
    XCTAssertEqual(alerts.map(\.status), ["Connected", "Connected", "Disconnected"])
  }

  func testOnesAlreadyThereAreQuietAndGoingBeforeSettlingSaysNothingMore() {
    let watch = watch()
    watch.connected(pods(), quietly: true)
    elapse()
    XCTAssertTrue(alerts.isEmpty)
    watch.disconnected("a")
    watch.connected(pods())
    watch.disconnected("a")
    elapse()
    XCTAssertEqual(alerts.map(\.connected), [false, false])
  }

  func testLowBatteryWarnsOnceUntilCharged() {
    let watch = watch()
    level = 60
    watch.connected(pods(), quietly: true)
    watch.recheck()
    XCTAssertTrue(alerts.isEmpty)
    level = 15
    watch.recheck()
    watch.recheck()
    XCTAssertEqual(alerts.map(\.low), [true])
    level = 90
    watch.recheck()
    level = 10
    watch.recheck()
    XCTAssertEqual(alerts.count, 2)
  }

  func testKindsAndTheIsland() {
    XCTAssertEqual(DeviceAlert.Kind.audio(name: "Sam’s AirPods Max", minor: 6), .airpodsMax)
    XCTAssertEqual(DeviceAlert.Kind.audio(name: "Flip", minor: 5), .speaker)
    XCTAssertEqual(DeviceAlert.Kind.audio(name: "WH-1000", minor: 1), .headphones)
    XCTAssertEqual(DeviceAlert.Kind.input(usage: 6), .keyboard)
    XCTAssertNil(DeviceAlert.Kind.input(usage: 128))
    var alert = DeviceAlert(id: "a", name: "Mouse", kind: .mouse, battery: 12)
    var stack = IslandStack()
    stack.post(.device(alert), now: .now)
    XCTAssertFalse(NotchFlash.device(alert).droplet)
    XCTAssertEqual(NotchFlash.device(alert).rank, 3)
    alert.connected = false
    stack.post(.device(alert), now: .now)
    XCTAssertEqual(stack.current?.flash, .device(alert))
    XCTAssertTrue(stack.queue.isEmpty)
    XCTAssertTrue(NotchLayout().announces(.devices))
  }

  func testRender() throws {
    guard let folder = ProcessInfo.processInfo.environment["BT_SHOTS"] else { throw XCTSkip("BT_SHOTS") }
    let cases: [DeviceAlert] = [
      .init(id: "1", name: "Sam’s AirPods Pro", kind: .airpodsPro, battery: 82),
      .init(id: "2", name: "Magic Mouse", kind: .mouse, battery: 14),
      .init(id: "3", name: "Magic Keyboard", kind: .keyboard, connected: false),
      .init(id: "4", name: "A very long loudspeaker name from the living room", kind: .speaker),
    ]
    let view = VStack(spacing: 8) {
      ForEach(cases, id: \.id) { device in
        IslandBanner(flash: .device(device)).frame(width: 380).background(.black, in: RoundedRectangle(cornerRadius: 20))
      }
    }.padding(12).background(Color.gray).environment(\.colorScheme, .dark)
    let host = NSHostingView(rootView: view)
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.setFrameOrigin(CGPoint(x: -5000, y: -5000))
    window.orderFrontRegardless()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5))
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      .write(to: URL(fileURLWithPath: folder).appendingPathComponent("devices.png"))
    window.orderOut(nil)
  }
}

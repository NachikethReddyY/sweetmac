import SwiftUI
import XCTest

@testable import Sweetmac

private let claude = LiveKind.agent(.claude)
private let codex = LiveKind.agent(.codex)

private func session(
  _ id: String = "a", _ kind: AgentSession.Kind = .claude, _ state: AgentSession.State = .working,
  steps: [AgentStep] = []
) -> AgentSession {
  AgentSession(id: id, kind: kind, title: "Fix the checkout", folder: "shop", steps: steps, state: state)
}

final class IslandStackTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_000)

  private func stack(_ kinds: LiveKind...) -> IslandStack {
    var stack = IslandStack()
    for index in kinds.indices {
      stack.sync(kinds[...index].map { ($0, false) }, now: now + Double(index))
    }
    return stack
  }

  func testWhatNeedsYouComesFirstThenTheLatest() {
    var stack = stack(.music, .focus, claude)
    XCTAssertEqual(stack.order, [claude, .focus, .music])
    stack.sync([(.music, false), (.focus, false), (claude, false), (codex, true)], now: now + 9)
    XCTAssertEqual(stack.shown, codex)
    // Once answered it takes its place by when it started.
    stack.sync([(.music, false), (.focus, false), (claude, false), (codex, false)], now: now + 10)
    XCTAssertEqual(stack.order, [codex, claude, .focus, .music])
  }

  func testScrollingTurnsTheStackAndStays() {
    var stack = stack(.music, claude)
    XCTAssertTrue(stack.step(1))
    XCTAssertEqual(stack.shown, .music)
    // Something new doesn't take over from a choice made by hand, but says that it is there.
    let joined = stack.sync([(.music, false), (claude, false), (.focus, false)], now: now + 5)
    XCTAssertEqual(joined, [.focus])
    XCTAssertEqual(stack.shown, .music)
    XCTAssertTrue(NotchFlash.joined(.focus).droplet)
    // It goes round.
    stack.step(1)
    XCTAssertEqual(stack.shown, .focus)
    stack.step(-1)
    XCTAssertEqual(stack.shown, .music)
    // One that needs you does.
    stack.sync([(.music, false), (claude, true), (.focus, false)], now: now + 6)
    XCTAssertEqual(stack.shown, claude)
    var alone = self.stack(.music)
    XCTAssertFalse(alone.step(1))
  }

  func testBatteryAlertWaitsForTheIslandAndCanBeDismissed() {
    let now = Date()
    let alert = NotchFlash.batteryNotice(.warm(40))
    var stack = IslandStack()
    stack.cover()
    XCTAssertFalse(stack.post(alert, now: now))
    XCTAssertNil(stack.current)
    stack.blocked = false
    XCTAssertTrue(stack.advance(now: now))
    XCTAssertEqual(stack.current?.flash, alert)
    XCTAssertFalse(alert.droplet)
    XCTAssertEqual(stack.wait, 10)
    stack.withdraw(source: alert.source, now: now)
    XCTAssertNil(stack.current)
  }

  func testNewsTurnsBackIntoWhatWasThere() {
    var stack = stack(.music)
    XCTAssertTrue(stack.post(.agent(session("a", .claude, .done)), now: now))
    XCTAssertEqual(stack.current?.flash.droplet, false)
    XCTAssertEqual(stack.wait, 4)
    XCTAssertFalse(stack.expire(now: now + 4), "Only droplets merge")
    XCTAssertNil(stack.current)
    XCTAssertEqual(stack.shown, .music)
  }

  func testNewsQueuesByImportanceAndNeverInterrupts() {
    var stack = stack(.music)
    let first = NotchFlash.agent(session("a", .claude, .done))
    let second = NotchFlash.agent(session("b", .claude, .done))
    let asks = NotchFlash.asks(session("c"))
    let charging = NotchFlash.power(.init(percent: 50, pluggedIn: true))
    stack.post(first, now: now)
    XCTAssertFalse(stack.post(charging, now: now))
    XCTAssertFalse(stack.post(second, now: now))
    XCTAssertFalse(stack.post(asks, now: now))
    XCTAssertEqual(stack.current?.flash, first)
    XCTAssertEqual(stack.queue.map(\.flash), [asks, second, charging])
    stack.expire(now: now + 4)
    XCTAssertEqual(stack.current?.flash, asks)
    // The same agent says something new in its place, whether shown or waiting.
    let done = NotchFlash.agent(session("c", .claude, .done))
    XCTAssertTrue(stack.post(done, now: now + 5))
    XCTAssertEqual(stack.current?.flash, done)
    XCTAssertEqual(stack.queue.count, 2)
    stack.post(.power(.init(percent: 51, pluggedIn: true)), now: now + 5)
    XCTAssertEqual(stack.queue.count, 2)
    // News that waited too long is dropped.
    stack.expire(now: now + 200)
    XCTAssertNil(stack.current)
  }

  func testADropletGoesHomeBeforeTheNext() {
    var stack = stack(.music)
    stack.post(.power(.init(percent: 50, pluggedIn: true)), now: now)
    stack.post(.agent(session("a", .claude, .done)), now: now)
    XCTAssertFalse(stack.expire(now: now + 2.6))
    XCTAssertTrue(stack.rejoining)
    XCTAssertEqual(stack.wait, IslandStack.homeward)
    XCTAssertTrue(stack.expire(now: now + 3), "It has merged")
    XCTAssertEqual(stack.current?.flash.agent, .claude)
    XCTAssertFalse(stack.rejoining)
  }

  func testVolumeAnswersAtOnceAndGivesWayAgain() {
    var stack = stack(.music)
    let charging = NotchFlash.power(.init(percent: 50, pluggedIn: true))
    stack.post(charging, now: now)
    stack.expire(now: now + 2.6)
    // Halfway home.
    XCTAssertTrue(stack.post(.level(.volume(0.5, muted: false)), now: now + 2.7))
    XCTAssertFalse(stack.rejoining)
    XCTAssertTrue(stack.post(.level(.volume(0.6, muted: false)), now: now + 2.8))
    XCTAssertEqual(stack.queue.map(\.flash), [charging])
    stack.expire(now: now + 4)
    XCTAssertEqual(stack.current?.flash, charging)
    // The same news coming halfway home turns it round.
    stack.expire(now: now + 7)
    XCTAssertTrue(stack.rejoining)
    XCTAssertTrue(stack.post(charging, now: now + 7.1))
    XCTAssertFalse(stack.rejoining)
  }

  func testWhatEndsWhileCoveredIsGoneWhenTheNewsLeaves() {
    var stack = stack(.focus, .music)
    stack.post(.agent(session("a", .claude, .done)), now: now)
    stack.sync([(.focus, false)], now: now + 1)
    XCTAssertNotNil(stack.current)
    stack.expire(now: now + 4)
    XCTAssertEqual(stack.shown, .focus)
    stack.sync([], now: now + 5)
    XCTAssertNil(stack.shown)
  }

  func testOpeningTheIslandPausesUnreadNews() {
    var stack = stack(.music)
    let done = NotchFlash.agent(session("a", .claude, .done))
    stack.post(done, now: now)
    stack.cover()
    XCTAssertNil(stack.current)
    XCTAssertFalse(stack.advance(now: now + 1))
    stack.blocked = false
    XCTAssertTrue(stack.advance(now: now + 2))
    XCTAssertEqual(stack.current?.flash, done)
  }

  func testWhileSomethingIsOpenNewsWaitsAndTheOpenOneStays() {
    var stack = stack(claude, .music)
    stack.step(1)
    stack.kept = stack.shown
    stack.cover()
    let done = NotchFlash.agent(session("x", .codex, .done))
    XCTAssertFalse(stack.post(done, now: now))
    XCTAssertFalse(stack.post(.level(.brightness(0.5)), now: now))
    XCTAssertNil(stack.current)
    // Claude stops, but its card doesn't change under the pointer.
    stack.sync([(claude, false), (.music, false), (codex, true)], now: now)
    XCTAssertEqual(stack.shown, claude)
    stack.kept = nil
    stack.blocked = false
    XCTAssertTrue(stack.advance(now: now + 1))
    XCTAssertEqual(stack.current?.flash, done)
    XCTAssertEqual(stack.shown, codex)
  }

  func testOnlyGlancesLeaveAsDroplets() {
    XCTAssertTrue(NotchFlash.power(.init(percent: 50, pluggedIn: false)).droplet)
    for flash in [
      NotchFlash.power(.init(percent: 20, pluggedIn: false)), .level(.brightness(1)), .asks(session()), .agent(session()),
    ] { XCTAssertFalse(flash.droplet) }
  }
}

final class IslandHoverTests: XCTestCase {
  func testAShortWaitBeforeOpeningAndNoneTwice() {
    var hover = IslandHover()
    XCTAssertEqual(hover.move(to: .item(.left)), .after(0.14))
    // Moving about on the same thing doesn't start the wait again.
    XCTAssertEqual(hover.move(to: .item(.left)), .same)
    XCTAssertNil(hover.open)
    // Brushed past.
    XCTAssertEqual(hover.move(to: nil), .settled)
    XCTAssertEqual(hover.move(to: .notch), .after(0.18))
    hover.settle()
    XCTAssertEqual(hover.open, .panel)
  }

  func testSlippingOffAndBackKeepsItOpen() {
    var hover = IslandHover()
    _ = hover.move(to: .item(.left))
    hover.settle()
    XCTAssertEqual(hover.open, .card(.left))
    XCTAssertEqual(hover.move(to: nil), .after(0.3))
    XCTAssertEqual(hover.move(to: .item(.left)), .settled)
    // Crossing the camera takes a moment's rest there.
    XCTAssertEqual(hover.move(to: .notch), .after(0.35))
    hover.settle()
    XCTAssertEqual(hover.open, .panel)
    XCTAssertEqual(hover.move(to: nil), .after(0.3))
    hover.settle()
    XCTAssertNil(hover.open)
  }

  func testNewsOpensNothingAndClicksAreFollowed() {
    var hover = IslandHover()
    XCTAssertEqual(hover.move(to: .news), .settled)
    hover.set(.panel)
    XCTAssertEqual(hover.move(to: .notch), .settled)
    hover.set(nil)
    // Closed by a click with the pointer still there: it stays closed until the pointer has left.
    XCTAssertEqual(hover.move(to: .notch), .same)
    XCTAssertEqual(hover.move(to: .notch, again: true), .after(0.18))
  }
}

final class IslandLayoutTests: XCTestCase {
  private func layout(_ face: IslandLayout.Face, notch: Bool = true) -> IslandLayout {
    IslandLayout(metrics: notch ? .init() : .init(height: 24, physical: false), screen: 1470, face: face)
  }

  func testACardGrowsOutOfItsOwnPlaceBesideTheCamera() {
    for side in [IslandHover.Side.left, .right] {
      let compact = layout(.compact(wing: 60))
      var open = layout(.tucked)
      open.side = side
      let home = open.home(wing: 60)
      // It starts within the island, and the open card still covers where the pointer was.
      XCTAssertLessThanOrEqual(home.maxX, compact.edge)
      XCTAssertGreaterThanOrEqual(home.minX, -compact.edge)
      for x in stride(from: home.minX + 1, to: home.maxX, by: 4) {
        let point = CGPoint(x: x, y: 16)
        XCTAssertEqual(compact.hit(point), .item(side))
        XCTAssertEqual(open.hit(point), .item(side), "\(x)")
      }
      // The card is one shape with the notch, from the top of the screen, without taking over the
      // camera's hit area.
      XCTAssertEqual(open.card.minY, 0)
      XCTAssertLessThanOrEqual(open.card.minX, -open.camera / 2)
      XCTAssertGreaterThanOrEqual(open.card.maxX, open.camera / 2)
      XCTAssertGreaterThanOrEqual(open.content.minY, open.metrics.height - 8)
      XCTAssertEqual(open.hit(CGPoint(x: 0, y: 16)), .notch)
      XCTAssertEqual(open.hit(CGPoint(x: side == .left ? -86 : 86, y: 16)), .notch)
      XCTAssertLessThan(abs(open.card.midX) - open.card.width / 2, open.camera / 2)
      // Nothing on the other side of the camera.
      let other: CGFloat = side == .left ? 1 : -1
      XCTAssertNil(open.hit(CGPoint(x: other * (open.camera / 2 + 40), y: 60)))
    }
  }

  func testWithoutANotchTheCardHangsInTheMiddle() {
    let compact = layout(.compact(wing: 60), notch: false)
    let open = layout(.tucked, notch: false)
    XCTAssertEqual(open.card.midX, 0)
    XCTAssertEqual(open.body.height, 0)
    for x in stride(from: -compact.edge, through: compact.edge, by: 5) {
      XCTAssertNotEqual(compact.hit(CGPoint(x: x, y: 10)), .notch)
      XCTAssertEqual(open.hit(CGPoint(x: x, y: 10)), .item(.left))
    }
    // Even on a narrow screen it stays on it.
    let small = IslandLayout(metrics: .init(physical: true), screen: 800, face: .tucked)
    XCTAssertGreaterThanOrEqual(small.card.minX, -400)
  }

  func testNewsIsHeldAndEverythingElseLetsThePointerThrough() {
    var glance = layout(.compact(wing: 60))
    XCTAssertNil(glance.hit(CGPoint(x: glance.beadOut.midX, y: 16)))
    glance.bead = .ball
    XCTAssertEqual(glance.hit(CGPoint(x: glance.beadOut.midX, y: 16)), .news)
    XCTAssertGreaterThan(glance.beadOut.minX, glance.edge)
    XCTAssertLessThan(glance.beadHome.maxX, glance.edge)
    XCTAssertNil(glance.hit(CGPoint(x: -glance.beadOut.midX, y: 16)))
    XCTAssertEqual(layout(.banner).hit(CGPoint(x: 100, y: 60)), .news)
    XCTAssertNil(layout(.bare).hit(CGPoint(x: 100, y: 10)))
    XCTAssertEqual(layout(.bare).hit(CGPoint(x: 0, y: 0)), .notch)
  }

  func testPendantKeepsTheCompactIslandAndReservesItsOwnRoom() {
    var island = layout(.compact(wing: 60))
    let compact = island.body
    island.pendant = .level
    let level = island.pendantOut(.level)
    XCTAssertEqual(island.body, compact)
    XCTAssertGreaterThan(level.minY, compact.height)
    XCTAssertGreaterThan(island.window.height, level.maxY)
    XCTAssertNil(island.hit(CGPoint(x: 0, y: level.midY)))

    island.pendant = .completion
    let completion = island.pendantOut(.completion)
    XCTAssertEqual(island.hit(CGPoint(x: 0, y: completion.midY)), .news)
    XCTAssertEqual(island.hit(CGPoint(x: 0, y: compact.height / 2)), .notch)
  }

  func testTheWindowHoldsWhateverIsOut() {
    var open = layout(.tucked)
    XCTAssertGreaterThanOrEqual(open.window.width / 2, -open.card.minX)
    XCTAssertGreaterThanOrEqual(open.window.height, open.card.maxY)
    open = layout(.compact(wing: 60))
    open.bead = .wide
    XCTAssertGreaterThanOrEqual(open.window.width / 2, open.beadOut.maxX)
    // Nothing going on takes no more of the menu bar than the notch.
    XCTAssertEqual(layout(.bare).window, CGSize(width: 185, height: 32))
  }

  func testTheNeckThinsGivesWayAndIsTheSameOnBothSides() {
    let layout = { var layout = self.layout(.compact(wing: 60)); layout.bead = .ball; return layout }()
    func shape(_ progress: CGFloat) -> DropletShape {
      DropletShape(blob: .between(layout.beadHome, layout.beadOut, radius: layout.ball / 2, at: progress), edge: layout.edge)
    }
    let steps = stride(from: 0, through: 1, by: 0.02).map(shape)
    let out = steps.drop { $0.gap < 0 }
    for (one, next) in zip(out, out.dropFirst()) { XCTAssertGreaterThanOrEqual(one.waist + 0.01, next.waist) }
    XCTAssertGreaterThan(try XCTUnwrap(out.first).waist, 4)
    XCTAssertEqual(try XCTUnwrap(steps.last).waist, 0)
    let frame = CGRect(x: 0, y: 0, width: 800, height: 60)
    for step in steps {
      let right = step.path(in: frame).boundingRect
      XCTAssertTrue([right.minX, right.maxX, right.minY, right.maxY].allSatisfy(\.isFinite))
      var turned = step
      turned.edge = -step.edge
      turned.blob.rect.origin.x = -step.blob.rect.maxX
      let left = turned.path(in: frame).boundingRect
      XCTAssertEqual(800 - left.minX, right.maxX, accuracy: 0.5)
    }
  }
}

final class LiveItemTests: XCTestCase {
  func testAgentsThatNeedYouAreToldApart() {
    let asking = session("b", steps: [.init(id: "1", text: "AskUserQuestion")])
    XCTAssertEqual(asking.question, "Has a question for you")
    XCTAssertNil(session(steps: [.init(id: "1", text: "AskUserQuestion", done: true)]).question)
    XCTAssertNil(session("b", .claude, .done, steps: [.init(id: "1", text: "AskUserQuestion")]).question)
    let items = LiveItem.agents([session("a"), asking, session("c", .codex, .done)])
    XCTAssertEqual(items.map(\.kind), [claude, codex])
    XCTAssertEqual(items.map(\.active), [true, false])
    guard case .agent(_, let sessions) = items[0] else { return XCTFail() }
    XCTAssertEqual(sessions.map(\.id), ["b", "a"])
  }

  func testHowLongATurnHasRun() throws {
    func line(_ value: [String: Any]) -> String {
      String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }
    func at(_ minute: Int) -> String { String(format: "2026-01-01T10:%02d:00.000Z", minute) }
    let start = try Date("2026-01-01T10:00:00Z", strategy: .iso8601)
    let ask: (Int, Any) -> String = {
      line(["type": "user", "timestamp": at($0), "parentUuid": $1, "message": ["content": "Fix it"]])
    }
    let work = line([
      "type": "assistant", "timestamp": at(2),
      "message": ["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "1", "name": "Bash", "input": ["command": "ls"]]]],
    ])
    let end = line(["type": "assistant", "timestamp": at(9), "message": ["stop_reason": "end_turn", "content": []]])
    let first = try XCTUnwrap(AgentLog.claude([ask(1, NSNull()), work], id: "s", modified: start + 120, now: start + 120))
    XCTAssertEqual(first.began, start + 60)
    XCTAssertFalse(first.beganBefore)
    // The log was cut, so it is at least this long.
    let cut = try XCTUnwrap(AgentLog.claude([work], id: "s", modified: start + 120, now: start + 180))
    XCTAssertEqual(LiveText.running(cut, now: start + 180), "Working for over 1 min · this step 1 min")
    let again = try XCTUnwrap(
      AgentLog.claude([work, end, ask(20, "x")], id: "s", modified: start + 1200, now: start + 1200))
    XCTAssertEqual(again.began, start + 1200)
    XCTAssertEqual([5, 65, 3725].map(LiveText.span), ["5 s", "1 min", "1 h 2 min"])
  }
}

/// `TOGETHER_SHOTS=folder swift test --filter IslandShots`. The window is never put on a screen.
final class IslandShots: XCTestCase {
  @MainActor private final class Stage {
    let controller: NotchController
    let host: NSView
    let window: NSWindow
    let size: CGSize

    init(_ controller: NotchController, dark: Bool, size: CGSize = CGSize(width: 960, height: 200), notch: Bool = true) {
      self.controller = controller
      self.size = size
      let view = ZStack(alignment: .top) {
        VStack(spacing: 0) {
          (dark ? Color(red: 0.13, green: 0.16, blue: 0.24) : Color(red: 0.62, green: 0.78, blue: 0.88)).frame(height: 32)
          dark ? Color(white: 0.12) : Color.white
        }
        NotchView(controller: controller, media: controller.media, agents: controller.agents, shelf: controller.shelf)
        // The camera housing, which on a real screen has no pixels.
        if notch { UnevenRoundedRectangle(bottomLeadingRadius: 9, bottomTrailingRadius: 9).fill(.black).frame(width: 185, height: 32) }
      }.frame(width: size.width, height: size.height)
      let host = NSHostingView(rootView: view)
      host.safeAreaRegions = []
      host.frame = CGRect(origin: .zero, size: size)
      self.host = host
      window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless, backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
    }

    func wait(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    func picture() throws -> NSBitmapImageRep {
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      return bitmap
    }

    /// Pictures at these seconds after `begin`, one under another.
    func strip(_ times: [Double], begin: () -> Void) throws -> [NSBitmapImageRep] {
      let start = Date()
      begin()
      return try times.map { time in
        let left = time - Date().timeIntervalSince(start)
        if left > 0 { wait(left) }
        return try picture()
      }
    }
  }

  @MainActor private func save(_ pictures: [NSBitmapImageRep], columns: Int, height: CGFloat, _ name: String) throws {
    let folder = try XCTUnwrap(ProcessInfo.processInfo.environment["TOGETHER_SHOTS"])
    let width = pictures[0].size.width
    let rows = (pictures.count + columns - 1) / columns
    let total = CGSize(width: CGFloat(columns) * (width + 8), height: CGFloat(rows) * (height + 8))
    let sheet = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(total.width * 2), pixelsHigh: Int(total.height * 2), bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: sheet))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: 2, y: 2)
    for (index, picture) in pictures.enumerated() {
      let x = CGFloat(index % columns) * (width + 8)
      let y = total.height - CGFloat(index / columns + 1) * (height + 8) + 8
      context.cgContext.saveGState()
      context.cgContext.clip(to: CGRect(x: x, y: y, width: width, height: height))
      picture.draw(in: CGRect(x: x, y: y + height - picture.size.height, width: width, height: picture.size.height))
      context.cgContext.restoreGState()
    }
    NSGraphicsContext.restoreGraphicsState()
    try XCTUnwrap(sheet.representation(using: .png, properties: [:]))
      .write(to: URL(fileURLWithPath: folder).appending(path: "island-\(name).png"))
  }

  private static func agent(asking: Bool = false, done: Bool = false) -> LiveItem {
    let now = Date()
    var one = AgentSession(
      id: "1", kind: .claude, title: "Add a gift option to checkout", folder: "shop",
      steps: [.init(id: "s", text: "Run the checkout tests", detail: "npm test -- checkout", started: now - 48)],
      message: "The gift option is in, with a note field and tests.", state: done ? .done : .working)
    if asking { one.steps = [.init(id: "s", text: "AskUserQuestion", started: now - 48)] }
    one.began = now - 760
    let two = AgentSession(id: "2", kind: .claude, title: "Tidy the changelog", folder: "docs", state: .working)
    return .agent(.claude, asking || done ? [one] : [one, two])
  }
  private static let video = LiveItem.music(LiveTrack(title: "How rivers find their way", artist: "youtube.com", playing: true, source: .init(place: .tab(browser: "b", window: "1", tab: "1"), title: "", detail: "")))
  private static let song = LiveItem.music(LiveTrack(title: "Slow Tide", artist: "The Made-Up Band", playing: true))
  private static let focus = LiveItem.focus(LiveTimer(title: "Focus", detail: "25 minutes", time: "18:42", left: 0.75))
  private static let tea = LiveItem.reminder(LiveTimer(title: "Tea", detail: "5 minute timer", time: "3:07", left: 0.62))

  @MainActor private func controller(_ items: [LiveItem], _ defaults: UserDefaults) -> NotchController {
    let controller = NotchController(defaults: defaults)
    controller.sample = { items }
    return controller
  }

  @MainActor func testDrawIsland() throws {
    guard ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] != nil else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw the island.")
    }
    _ = NSApplication.shared
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "island-shots"))
    defer { defaults.removePersistentDomain(forName: "island-shots") }
    let done = AgentSession(id: "1", kind: .claude, title: "Add a gift option to checkout", state: .done)

    // Hovering Claude, and leaving.
    var strip: [NSBitmapImageRep] = []
    var stage = Stage(controller([Self.agent()], defaults), dark: false)
    stage.wait(0.6)
    strip = try stage.strip([0, 0.06, 0.12, 0.18, 0.26, 0.36, 0.5, 0.8]) { stage.controller.setCard(.left) }
    strip += try stage.strip([0.05, 0.12, 0.2, 0.5]) { stage.controller.setCard(nil) }
    try save(strip, columns: 2, height: 176, "hover")

    // A video, Claude finishes, back to the video.
    stage = Stage(controller([Self.video], defaults), dark: false)
    stage.wait(0.6)
    strip = try stage.strip([0, 0.06, 0.13, 0.22, 0.35, 0.8, 4.05, 4.1, 4.16, 4.6]) { stage.controller.present(.agent(done)) }
    try save(strip, columns: 2, height: 96, "finished")

    // The droplet.
    strip = try stage.strip(
      [0, 0.06, 0.1, 0.14, 0.18, 0.22, 0.28, 0.36, 0.7, 2.68, 2.74, 2.8, 2.86, 2.92, 2.98, 3.06, 3.12, 3.6]
    ) { stage.controller.present(.power(.init(percent: 62, pluggedIn: true))) }
    try save(strip, columns: 2, height: 44, "droplet")

    // Each kind, open.
    for dark in [false, true] {
      var cards: [NSBitmapImageRep] = []
      for (item, side) in [
        (Self.agent(), IslandHover.Side.left), (Self.agent(asking: true), .left), (Self.agent(done: true), .left),
        (Self.song, .left), (Self.video, .right), (Self.focus, .right), (Self.tea, .left),
      ] {
        let stage = Stage(controller([item], defaults), dark: dark)
        stage.controller.setCard(side)
        stage.wait(1)
        cards.append(try stage.picture())
      }
      try save(cards, columns: 2, height: 190, "cards-\(dark ? "dark" : "light")")
      // Closed, with others waiting.
      var closed: [NSBitmapImageRep] = []
      for items in [[Self.agent()], [Self.agent(asking: true), Self.song], [Self.song, Self.agent()], [Self.focus], [Self.tea, Self.song, Self.focus]] {
        let stage = Stage(controller(items, defaults), dark: dark)
        stage.controller.present(.level(.volume(0.4, muted: false)))
        stage.wait(0.5)
        if items.count == 1 { closed.append(try stage.picture()) }
        stage.wait(1.5)
        closed.append(try stage.picture())
      }
      for flash in [NotchFlash.asks({ var one = done; one.state = .working; one.steps = [.init(id: "", text: "ExitPlanMode")]; return one }()), .power(.init(percent: 12, pluggedIn: false))] {
        let stage = Stage(controller([], defaults), dark: dark)
        stage.controller.present(flash)
        stage.wait(1)
        closed.append(try stage.picture())
      }
      try save(closed, columns: 2, height: 96, "closed-\(dark ? "dark" : "light")")
    }
  }
}

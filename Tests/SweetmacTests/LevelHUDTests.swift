import SwiftUI
import XCTest

@testable import Sweetmac

final class LevelHUDTests: XCTestCase {
  func testMediaKeys() {
    XCTAssertEqual(LevelKeyEvent.media(0x0001_0A00)?.key, .volumeDown)
    XCTAssertEqual(LevelKeyEvent.media(0x0007_0A00)?.down, true)
    XCTAssertEqual(LevelKeyEvent.media(0x0000_0B00)?.down, false)
    XCTAssertEqual(LevelKeyEvent.media(0x0002_0A00)?.key, .brightnessUp)
    XCTAssertEqual(LevelKeyEvent.media(0x0003_0A01)?.key, .brightnessDown)
    XCTAssertEqual(LevelKeyEvent.media(0x0003_0A01)?.repeats, true)
    XCTAssertNil(LevelKeyEvent.media(0x0010_0A00))
  }

  /// Real events, made but never posted.
  @MainActor func testReadingEvents() throws {
    let media = try XCTUnwrap(
      NSEvent.otherEvent(
        with: .systemDefined, location: .zero, modifierFlags: [.option, .shift], timestamp: 5, windowNumber: 0,
        context: nil, subtype: 8, data1: 0x0002_0A00, data2: -1)?.cgEvent)
    let read = LevelKeys.read(media.type, media)
    XCTAssertEqual(read?.key, .brightnessUp)
    XCTAssertEqual(read?.form, .media)
    XCTAssertEqual(read?.down, true)
    XCTAssertEqual(LevelKey.brightnessUp.step(media.flags), 1 / 64)
    for (code, key) in [(CGKeyCode(144), LevelKey.brightnessUp), (145, .brightnessDown)] {
      for down in [true, false] {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down))
        let read = LevelKeys.read(event.type, event)
        XCTAssertEqual(read?.key, key)
        XCTAssertEqual(read?.form, .ordinary)
        XCTAssertEqual(read?.down, down)
      }
    }
    let letter = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
    XCTAssertNil(LevelKeys.read(letter.type, letter))
  }

  func testSteps() {
    XCTAssertEqual(LevelKey.volumeUp.step([]), 1 / 16)
    XCTAssertEqual(LevelKey.brightnessDown.step(.maskSecondaryFn), -1 / 16)
    XCTAssertEqual(LevelKey.brightnessUp.step([.maskAlternate, .maskShift]), 1 / 64)
    XCTAssertEqual(LevelKey.volumeDown.step([.maskAlternate, .maskShift]), -1 / 64)
    XCTAssertEqual(LevelKey.mute.step([]), 0)
    for key in [LevelKey.volumeUp, .volumeDown, .mute, .brightnessUp, .brightnessDown] {
      XCTAssertNil(key.step(.maskAlternate))
      XCTAssertNil(key.step([.maskAlternate, .maskSecondaryFn]))
    }
    XCTAssertNil(LevelKey.brightnessDown.step(.maskCommand))
  }

  private func count(_ events: [LevelKeyEvent?], take: Bool = true) -> (steps: Int, swallowed: [Bool]) {
    var tracker = LevelKeyTracker()
    var steps = 0
    let swallowed = events.compactMap { $0 }.map { event in
      tracker.swallows(event) {
        steps += 1
        return take
      }
    }
    return (steps, swallowed)
  }

  func testOnePressInBothFormsStepsOnce() {
    let press: [LevelKeyEvent?] = [
      .media(0x0002_0A00, time: 1), .ordinary(144, down: true, time: 1.002),
      .media(0x0002_0B00, time: 1.08), .ordinary(144, down: false, time: 1.081),
    ]
    XCTAssertEqual(count(press).steps, 1)
    XCTAssertEqual(count(press).swallowed, [true, true, true, true])
    // Left to macOS, both forms are.
    XCTAssertEqual(count(press, take: false).steps, 1)
    XCTAssertEqual(count(press, take: false).swallowed, [false, false, false, false])
  }

  func testHoldingAndQuickPresses() {
    var held: [LevelKeyEvent?] = []
    for beat in 0..<5 {
      let time = beat == 0 ? 1 : 1.4 + Double(beat) * 0.08
      held.append(.ordinary(145, down: true, repeats: beat > 0, time: time))
      held.append(.media(beat > 0 ? 0x0003_0A01 : 0x0003_0A00, time: time + 0.003))
    }
    XCTAssertEqual(count(held).steps, 5)
    XCTAssertFalse(count(held).swallowed.contains(false))
    let quick: [LevelKeyEvent?] = [
      .media(0x0002_0A00, time: 1), .media(0x0002_0B00, time: 1.03),
      .media(0x0002_0A00, time: 1.06), .media(0x0002_0B00, time: 1.09),
    ]
    XCTAssertEqual(count(quick).steps, 2)
    let mute: [LevelKeyEvent?] = [.media(0x0007_0A00), .media(0x0007_0A01, time: 0.5), .media(0x0007_0B00, time: 1)]
    XCTAssertEqual(count(mute).steps, 1)
    XCTAssertEqual(count(mute).swallowed, [true, true, true])
    // Let go of a key that went down before we were listening.
    XCTAssertEqual(count([.media(0x0002_0B00)]).swallowed, [false])
  }

  func testFastPressesBothFormsCanSwapOrder() {
    let events: [LevelKeyEvent?] = [
      .media(0x0002_0A00, time: 1), .ordinary(144, down: true, time: 1.003),
      .media(0x0002_0B00, time: 1.023), .ordinary(144, down: false, time: 1.026),
      .ordinary(144, down: true, time: 1.05), .media(0x0002_0A00, time: 1.053),
      .ordinary(144, down: false, time: 1.073), .media(0x0002_0B00, time: 1.076),
    ]
    var tracker = LevelKeyTracker()
    var handled: [LevelKeyEvent.Form] = []
    for event in events.compactMap({ $0 }) {
      XCTAssertTrue(tracker.swallows(event) {
        handled.append(event.form)
        return true
      })
    }
    XCTAssertEqual(handled, [.media, .ordinary])
  }

  @MainActor func testReplacesUnlessTurnedOff() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "level-tests"))
    defer { defaults.removePersistentDomain(forName: "level-tests") }
    defaults.removePersistentDomain(forName: "level-tests")
    XCTAssertTrue(NotchController(defaults: defaults).replaceVolume)
    defaults.set(false, forKey: "notchReplaceVolume")
    XCTAssertFalse(NotchController(defaults: defaults).replaceVolume)
    XCTAssertFalse(NotchController(defaults: defaults).replacingVolume)
  }

  func testWhereItShows() {
    XCTAssertEqual(LevelRules.place(notch: true, open: false), .island)
    XCTAssertEqual(LevelRules.place(notch: true, open: true), .openIsland)
    XCTAssertEqual(LevelRules.place(notch: false, open: true), .pill)
    XCTAssertEqual(LevelRules.place(notch: false, open: false), .pill)
    XCTAssertEqual(LevelRules.display(pointer: 2, builtIn: 1) { _ in true }, 2)
    XCTAssertEqual(LevelRules.display(pointer: 2, builtIn: 1) { $0 == 1 }, 1)
    XCTAssertNil(LevelRules.display(pointer: 2, builtIn: nil) { _ in false })
    // A screen to the left of and above the main one.
    let screen = CGRect(x: -1920, y: 300, width: 1920, height: 1080)
    let pill = LevelRules.frame(on: screen, below: 24).insetBy(dx: LevelPill.margin, dy: LevelPill.margin)
    XCTAssertEqual(pill.midX, screen.midX)
    XCTAssertEqual(pill.maxY, screen.maxY - 32)
    XCTAssertEqual(pill.size, LevelPill.size)
  }

  func testWhatItSays() {
    XCTAssertEqual(SoundOrLight.volume(0.5, muted: true).percent, "0%")
    XCTAssertEqual(SoundOrLight.volume(0.5, muted: true).symbol, "speaker.slash.fill")
    XCTAssertEqual(SoundOrLight.brightness(0.4375).percent, "44%")
  }

  @MainActor func testWindowStaysOutOfTheWay() {
    _ = NSApplication.shared
    let panel = LevelHUD().panel
    XCTAssertTrue(panel.ignoresMouseEvents)
    XCTAssertFalse(panel.canBecomeKey)
    XCTAssertFalse(panel.canBecomeMain)
    XCTAssertTrue(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
  }

  /// Off every screen, so nothing is seen.
  @MainActor func testAppearsStaysForQuickPressesAndGoes() throws {
    _ = NSApplication.shared
    let hud = LevelHUD()
    let screen = CGRect(x: -9000, y: -9000, width: 1440, height: 900)
    func wait(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    func middle() throws -> CGFloat {
      let host = try XCTUnwrap(hud.panel.contentView)
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      return try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)).alphaComponent
    }
    XCTAssertFalse(hud.panel.isVisible)
    hud.show(.brightness(0.2), on: screen, below: 24)
    wait(1)
    XCTAssertGreaterThan(try middle(), 0.4)
    // Another press before it goes keeps it there.
    hud.show(.brightness(0.3), on: screen, below: 24)
    wait(1)
    XCTAssertTrue(hud.panel.isVisible)
    XCTAssertGreaterThan(try middle(), 0.4)
    // One while it is fading brings it back.
    hud.hide()
    wait(0.05)
    hud.show(.volume(0.3, muted: false), on: screen, below: 24)
    wait(0.6)
    XCTAssertTrue(hud.panel.isVisible)
    XCTAssertGreaterThan(try middle(), 0.4)
    wait(1.4)
    XCTAssertFalse(hud.panel.isVisible)
    // And again after it has gone, with the same window.
    hud.show(.brightness(0.4), on: screen, below: 24)
    wait(0.4)
    XCTAssertGreaterThan(try middle(), 0.4)
    hud.panel.orderOut(nil)
  }

  /// Only reads, and only where there is a display that can be changed.
  func testReadingBrightness() throws {
    let screens = try XCTUnwrap(ScreenBrightness.shared)
    XCTAssertNil(screens.level(999_999))
    guard let level = screens.level(CGMainDisplayID()) else { throw XCTSkip("This display has no brightness control.") }
    XCTAssertTrue((0...1).contains(level))
  }

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawLevels`
  @MainActor func testDrawLevels() throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw these.")
    }
    _ = NSApplication.shared
    func draw(_ view: some View, _ size: CGSize, _ name: String, before: () -> Void = {}) throws {
      for dark in [false, true] {
        before()
        let host = NSHostingView(rootView: view.background(dark ? Color(white: 0.08) : .white))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
          contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless,
          backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
          .write(to: URL(fileURLWithPath: folder).appending(path: "level-\(name)-\(dark ? "dark" : "light").png"))
      }
    }
    let levels: [SoundOrLight] = [
      .brightness(0.44), .brightness(1), .volume(0.62, muted: false), .volume(0.02, muted: false),
      .volume(0.5, muted: true),
    ]
    try draw(
      VStack(spacing: 0) {
        ForEach(levels.indices, id: \.self) { LevelPill(model: .init(level: levels[$0], showing: true)) }
      }, CGSize(width: LevelPill.window.width, height: LevelPill.window.height * 5), "pill")
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "level-tests"))
    defer { defaults.removePersistentDomain(forName: "level-tests") }
    let controller = NotchController(defaults: defaults)
    for (name, level) in [("brightness", SoundOrLight.brightness(0.44)), ("volume", .volume(0.62, muted: false))] {
      try draw(
        NotchView(controller: controller, media: controller.media, agents: controller.agents, shelf: controller.shelf),
        CGSize(width: 460, height: 100), "notch-\(name)"
      ) { controller.present(.level(level)) }
    }
    let layout = { IslandLayout(metrics: .init(), face: $0) }
    let panel = CGSize(width: 640, height: 190)
    for (name, face) in [("panel", IslandLayout.Face.panel(panel, window: panel)), ("card", .tucked)] {
      try draw(
        OpenIslandLevel(level: .brightness(0.44), layout: layout(face)).foregroundStyle(.white)
          .frame(width: 900, height: 160, alignment: .top).background(Color(white: 0.3)),
        CGSize(width: 900, height: 160), "open-\(name)")
    }
  }
}

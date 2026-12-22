import SwiftUI
import XCTest

@testable import Sweetmac

final class HyperTests: XCTestCase {
  private let key = HyperMachine.keyCode

  func testHoldAddsModifiers() {
    var machine = HyperMachine()
    XCTAssertEqual(machine.handle(.keyDown, key: 40, time: 0), .pass)
    XCTAssertEqual(machine.handle(.keyDown, key: key, time: 1), .swallow)
    XCTAssertEqual(machine.handle(.keyDown, key: key, time: 1.1), .swallow)
    XCTAssertEqual(machine.handle(.keyDown, key: 40, time: 1.1), .add(HyperModifiers.all.flags))
    XCTAssertEqual(machine.handle(.keyUp, key: 40, time: 1.15), .add(HyperModifiers.all.flags))
    XCTAssertEqual(machine.handle(.keyUp, key: key, time: 1.2), .swallow, "Used, so not a tap")
    XCTAssertEqual(machine.handle(.keyDown, key: 40, time: 1.3), .pass)
  }

  func testTap() {
    var machine = HyperMachine()
    _ = machine.handle(.keyDown, key: key, time: 0)
    // Releasing a key typed just before must not cancel the tap.
    _ = machine.handle(.keyUp, key: 40, time: 0.05)
    XCTAssertEqual(machine.handle(.keyUp, key: key, time: 0.1), .tap)
    _ = machine.handle(.keyDown, key: key, time: 1)
    XCTAssertEqual(machine.handle(.keyUp, key: key, time: 2), .swallow, "Too long for a tap")
    _ = machine.handle(.keyDown, key: key, time: 3)
    _ = machine.handle(.leftMouseDown, key: -1, time: 3.1)
    XCTAssertEqual(machine.handle(.keyUp, key: key, time: 3.2), .swallow, "Used with a click")
    _ = machine.handle(.keyDown, key: key, time: 4)
    machine.release()
    XCTAssertEqual(machine.handle(.keyDown, key: 40, time: 4.1), .pass)
    XCTAssertEqual(machine.handle(.keyUp, key: key, time: 4.2), .swallow)
  }

  func testFlags() {
    XCTAssertTrue(
      HyperModifiers.all.flags.contains([.maskControl, .maskAlternate, .maskShift, .maskCommand]))
    XCTAssertFalse(HyperModifiers.noShift.flags.contains(.maskShift))
    XCTAssertEqual(
      HyperModifiers.control.flags.intersection([.maskControl, .maskAlternate, .maskCommand]),
      .maskControl)
  }

  func testShortcutFieldsAcceptHyper() throws {
    func shortcut(_ key: Int, _ flags: CGEventFlags) throws -> NoteShortcut? {
      let event = try XCTUnwrap(
        CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true))
      event.flags = flags
      return NoteShortcut.from(try XCTUnwrap(NSEvent(cgEvent: event)))
    }
    let hyper = HyperModifiers.all.flags
    let digits = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
    for (digit, key) in digits.enumerated() {
      let found = try XCTUnwrap(try shortcut(key, hyper))
      XCTAssertEqual(found.key, UInt32(key))
      XCTAssertEqual(found.label, "⌃⌥⇧⌘\(digit)")
    }
    XCTAssertEqual(try shortcut(12, hyper)?.label, "⌃⌥⇧⌘Q")
    XCTAssertEqual(try shortcut(43, hyper)?.label, "⌃⌥⇧⌘,")
    XCTAssertEqual(try shortcut(123, hyper)?.label, "⌃⌥⇧⌘←")
    XCTAssertEqual(try shortcut(96, hyper)?.label, "⌃⌥⇧⌘F5")
    XCTAssertEqual(try shortcut(49, .maskAlternate)?.label, "⌥Space")
    XCTAssertNil(try shortcut(12, []), "A modifier is still required")
  }

  func testMappingKeepsOtherTools() {
    let other: [String: UInt64] = [
      HyperMapping.source: 0x7_0000_0064, HyperMapping.destination: 0x7_0000_0035,
    ]
    let on = HyperMapping.merged([other], trigger: .capsLock)
    XCTAssertEqual(on.count, 2)
    let moved = HyperMapping.merged(on, trigger: .rightCommand)
    XCTAssertEqual(moved.count, 2)
    XCTAssertEqual(moved.last?[HyperMapping.source], HyperTrigger.rightCommand.usage)
    XCTAssertEqual(HyperMapping.merged(moved, trigger: nil), [other])
  }

  @MainActor func testSettings() async throws {
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let hyper = HyperController(defaults: defaults)
    XCTAssertEqual(hyper.tap, .capsLock)
    hyper.modifiers = .noShift
    hyper.trigger = .rightOption
    XCTAssertEqual(hyper.tap, .nothing)
    let again = HyperController(defaults: defaults)
    XCTAssertEqual(again.trigger, .rightOption)
    XCTAssertEqual(again.modifiers, .noShift)

    guard let path = ProcessInfo.processInfo.environment["SWEET_SHOT_SAMPLE"] else { return }
    _ = NSApplication.shared
    let store = UtilityStore(defaults: defaults)
    for name in ["HyperGet", "Hyper", "Permissions"] {
      if name == "Hyper" { store.install(.hyperkey) }
      let navigation = SuiteNavigation()
      navigation.page = name == "Permissions" ? .permissions : .hyperkey
      let host = NSHostingView(
        rootView: SuiteView(
          navigation: navigation, history: History(), care: CareModel(),
          converter: ConverterModel(), store: store))
      host.sizingOptions = []
      let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 960, height: 720),
        styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.center()
      window.orderFrontRegardless()
      try await Task.sleep(for: .seconds(1))
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
      process.arguments = [
        "-x", "-o", "-l", String(window.windowNumber),
        path + "/\(name).png",
      ]
      try process.run()
      process.waitUntilExit()
      window.close()
    }
  }

  /// Sends unused keys through the real listener: F18 held, then F19.
  func testLiveListener() throws {
    guard ProcessInfo.processInfo.environment["SWEET_HYPER_LIVE"] != nil else {
      throw XCTSkip("Set SWEET_HYPER_LIVE to post test keys. Needs Accessibility access.")
    }
    let engine = HyperEngine()
    engine.configure(.all, tap: .nothing)
    var changes: [Bool] = []
    engine.onChange = { held, _ in changes.append(held) }
    XCTAssertTrue(engine.start())
    defer { engine.stop() }
    final class Seen { var flags: [CGEventFlags] = []; var trigger = 0 }
    let seen = Seen()
    // A second listener after the first sees what apps would receive.
    let tap = try XCTUnwrap(
      CGEvent.tapCreate(
        tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
        eventsOfInterest: 1 << CGEventType.keyDown.rawValue,
        callback: { _, _, event, context in
          let seen = Unmanaged<Seen>.fromOpaque(context!).takeUnretainedValue()
          let code = event.getIntegerValueField(.keyboardEventKeycode)
          if code == 80 { seen.flags.append(event.flags) }
          if code == HyperMachine.keyCode { seen.trigger += 1 }
          return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(seen).toOpaque()))
    CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    defer { CFMachPortInvalidate(tap) }
    let keys = [(79, true), (80, true), (80, false), (79, false), (80, true), (80, false)]
    for (index, (code, down)) in keys.enumerated() {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)
      // A real keyboard reports only its own modifiers. The last two inherit the session's, as
      // keys posted by other apps do, to prove nothing is left held.
      if index < 4 { event?.flags = [] }
      event?.post(tap: .cghidEventTap)
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    XCTAssertEqual(seen.trigger, 0, "Apps never see the trigger")
    XCTAssertEqual(seen.flags.count, 2)
    let all: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
    XCTAssertTrue(seen.flags.first?.contains(all) == true)
    XCTAssertEqual(seen.flags.last?.intersection(all), [])
    XCTAssertEqual(CGEventSource.flagsState(.combinedSessionState).intersection(all), [])
    XCTAssertEqual(CGEventSource.flagsState(.hidSystemState).intersection(all), [])
    XCTAssertEqual(changes.first { $0 }, true)
    XCTAssertEqual(changes.last, false)
  }
}

import Carbon.HIToolbox
import SwiftUI
import XCTest

@testable import Sweetmac

final class AppKeysTests: XCTestCase {
  private typealias Machine = AppKeysMachine

  private static let codes: [Character: Int] = [
    "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "f": kVK_ANSI_F, "h": kVK_ANSI_H, "q": kVK_ANSI_Q, "s": kVK_ANSI_S,
    "t": kVK_ANSI_T, "x": kVK_ANSI_X, "z": kVK_ANSI_Z,
  ]
  private static let left = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20)
  private static let right = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40)
  private static let rightCommand = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10)

  private func apps() -> AppSearch {
    var search = AppSearch()
    search.apps = ["Slack", "Safari", "Terminal", "Calendar", "Calculator", "Xcode", "Visual Studio Code", "Adobe Photoshop 2025", "Firefox"]
      .map { AppSearch.App(id: $0, name: $0, url: URL(fileURLWithPath: "/\($0).app")) }
    return search
  }

  /// s, t and c have apps. x does not, though Xcode could be opened.
  private func machine(_ key: AppKey = .rightOption, letters: Set<Character> = ["s", "t", "c"]) -> Machine {
    var machine = Machine()
    machine.key = key
    machine.letters = letters
    machine.desktops = 3
    machine.switcher = true
    let search = apps()
    machine.matches = { search.matches($0, strict: $1) }
    return machine
  }

  private func held(_ key: AppKey = .rightOption) -> Machine {
    var machine = machine(key)
    XCTAssertEqual(hold(&machine).effects, [.began])
    return machine
  }

  @discardableResult private func hold(_ machine: inout Machine) -> Machine.Reply {
    switch machine.key {
    case .rightCommand: machine.modifiers(code: 54, flags: Self.rightCommand)
    case .capsLock: machine.down(.init(code: kVK_F18), at: 0)
    default: machine.modifiers(code: 61, flags: Self.right)
    }
  }

  private func release(_ machine: inout Machine) -> Machine.Reply {
    machine.key == .capsLock ? machine.up(kVK_F18) : machine.modifiers(code: machine.key.codes[0], flags: [])
  }

  private func press(
    _ machine: inout Machine, _ letter: Character, _ time: Double = 0, extra: CGEventFlags = [], repeats: Bool = false
  ) -> Machine.Reply {
    machine.down(.init(code: Self.codes[letter]!, letter: letter, flags: machine.key.flags.union(extra), repeats: repeats), at: time)
  }

  private func press(_ machine: inout Machine, code: Int, extra: CGEventFlags = [], repeats: Bool = false) -> Machine.Reply {
    machine.down(.init(code: code, flags: machine.key.flags.union(extra), repeats: repeats), at: 0)
  }

  // MARK: The key

  func testRegisteredAppRingChordPassesThrough() {
    var machine = held()
    machine.hinted = true
    let chord = Machine.Press(code: kVK_ANSI_S, letter: "s", flags: machine.key.flags, opensAppRing: true)
    XCTAssertEqual(machine.down(chord, at: 0), .init(effects: [.found([], pick: 0)]))
    XCTAssertEqual(machine.up(kVK_ANSI_S), .init())
    XCTAssertFalse(release(&machine).effects.contains(.jump("s")))
    XCTAssertEqual(hold(&machine).effects, [.began])
    XCTAssertEqual(press(&machine, "s").effects, [.jump("s")])
  }

  func testLeftIsNotRight() {
    var machine = machine()
    XCTAssertEqual(machine.modifiers(code: 58, flags: Self.left), .init())
    XCTAssertFalse(machine.held)
    XCTAssertEqual(press(&machine, "s"), .init())
    // Right added to left counts, and letting go of the left leaves it held.
    XCTAssertEqual(machine.modifiers(code: 61, flags: Self.left.union(Self.right)).effects, [.began])
    _ = machine.modifiers(code: 58, flags: Self.right)
    XCTAssertTrue(machine.held)
    // The right one up while the left stays down is still a release.
    XCTAssertEqual(machine.modifiers(code: 61, flags: Self.left).effects, [.ended])
    XCTAssertFalse(machine.held)
  }

  func testEveryKeyTellsItsOwnBits() {
    let bits: [(AppKey, UInt64, UInt64)] = [
      (.rightOption, 0x40, 0x20), (.rightCommand, 0x10, 0x8), (.rightControl, 0x2000, 0x1), (.rightShift, 0x4, 0x2),
    ]
    for (key, mine, twin) in bits {
      XCTAssertTrue(key.isDown(in: CGEventFlags(rawValue: key.flags.rawValue | mine)), key.rawValue)
      XCTAssertFalse(key.isDown(in: CGEventFlags(rawValue: key.flags.rawValue | twin)), key.rawValue)
    }
    XCTAssertTrue(AppKey.function.begins(code: 63, flags: .maskSecondaryFn))
    // Arrow keys carry the Fn flag without Fn.
    XCTAssertFalse(AppKey.function.begins(code: 123, flags: .maskSecondaryFn))
  }

  func testPairNeedsBothLeftKeysAndNothingElse() {
    let control: UInt64 = CGEventFlags.maskControl.rawValue | 0x1, option: UInt64 = CGEventFlags.maskAlternate.rawValue | 0x20
    let both = CGEventFlags(rawValue: control | option)
    var machine = machine(.controlOption)
    _ = machine.modifiers(code: 59, flags: CGEventFlags(rawValue: control))
    XCTAssertFalse(machine.held)
    _ = machine.modifiers(code: 58, flags: both.union(.maskShift))
    XCTAssertFalse(machine.held)
    _ = machine.modifiers(code: 58, flags: both)
    XCTAssertTrue(machine.held)
    // A letter without an app is a shortcut, which goes through at once.
    XCTAssertEqual(press(&machine, "x"), .init())
    XCTAssertEqual(machine.modifiers(code: 59, flags: CGEventFlags(rawValue: option)).effects, [.ended])
  }

  func testAloneItDoesNothing() {
    var machine = held()
    XCTAssertEqual(release(&machine), .init(effects: [.ended]))
    XCTAssertFalse(machine.needsKeys)
  }

  func testCapsLockThroughHyperKey() {
    var machine = held(.capsLock)
    XCTAssertEqual(press(&machine, "s"), .init(way: .swallow, effects: [.jump("s")]))
    // Without an app it stays a Hyper shortcut.
    XCTAssertEqual(press(&machine, "x"), .init())
    XCTAssertEqual(machine.down(.init(code: kVK_F18, repeats: true), at: 1), .init())
    XCTAssertEqual(release(&machine), .init(effects: [.ended]))
    XCTAssertTrue(machine.needsKeys)
  }

  // MARK: Letters

  func testLetterIsSwallowedDownRepeatAndUp() {
    var machine = held()
    XCTAssertEqual(press(&machine, "s"), .init(way: .swallow, effects: [.jump("s")]))
    XCTAssertEqual(press(&machine, "s", 0.5, repeats: true), .init(way: .swallow))
    XCTAssertEqual(machine.up(kVK_ANSI_S), .init(way: .swallow))
    XCTAssertEqual(machine.up(kVK_ANSI_S), .init())
  }

  func testKeyReleasedBeforeTheLetter() {
    var machine = held()
    _ = press(&machine, "s")
    XCTAssertEqual(release(&machine).effects, [.ended])
    // Still listening, until the letter is up too.
    XCTAssertTrue(machine.needsKeys)
    XCTAssertEqual(press(&machine, "s", repeats: true), .init(way: .swallow))
    XCTAssertEqual(press(&machine, "t"), .init())
    XCTAssertEqual(machine.up(kVK_ANSI_S), .init(way: .swallow))
    XCTAssertFalse(machine.needsKeys)
  }

  func testLostReleaseDoesNotStick() {
    var machine = held()
    _ = press(&machine, "s")
    machine.forget()
    XCTAssertFalse(machine.held)
    XCTAssertEqual(machine.up(kVK_ANSI_S).way, .swallow)
    // The release arriving late is nothing.
    XCTAssertEqual(release(&machine), .init())
    // A letter whose own release was lost types again.
    hold(&machine)
    _ = press(&machine, "s")
    machine.forget()
    XCTAssertEqual(press(&machine, "s"), .init())
    XCTAssertEqual(machine.up(kVK_ANSI_S), .init())
    XCTAssertFalse(machine.needsKeys)
  }

  func testUnassignedLetterIsTypedInTheEnd() {
    // Up before the key is let go.
    var machine = held()
    XCTAssertEqual(press(&machine, "x"), .init(way: .swallow))
    XCTAssertEqual(machine.up(kVK_ANSI_X).way, .swallow)
    XCTAssertEqual(release(&machine), .init(replay: true, effects: [.ended]))
    // Down for longer than the key: its release goes to the app as well.
    hold(&machine)
    _ = press(&machine, "x")
    XCTAssertEqual(release(&machine), .init(replay: false, effects: [.ended]))
    XCTAssertEqual(machine.up(kVK_ANSI_X), .init())
    // Held down, it repeats.
    hold(&machine)
    _ = press(&machine, "x")
    XCTAssertEqual(press(&machine, "x", repeats: true), .init(replay: false))
    XCTAssertEqual(press(&machine, "x", repeats: true), .init())
    // Twice in a row is typing too.
    _ = release(&machine)
    hold(&machine)
    _ = press(&machine, "x")
    _ = machine.up(kVK_ANSI_X)
    XCTAssertEqual(press(&machine, "x", 0.2), .init(replay: true))
  }

  func testNothingInstalledPassesAtOnce() {
    var machine = held()
    XCTAssertEqual(press(&machine, "z"), .init())
    machine.searches = false
    XCTAssertEqual(press(&machine, "x"), .init())
  }

  func testWithheldLettersKeepTheirOrder() {
    var machine = held()
    _ = press(&machine, "x")
    // An arrow means nothing here, so both go through, the letter first.
    XCTAssertEqual(press(&machine, code: kVK_LeftArrow), .init(replay: false))
    _ = press(&machine, "x", 1)
    // No app has “xz”.
    XCTAssertEqual(press(&machine, "z", 1.1), .init(replay: false))
  }

  func testOtherModifiersPassThrough() {
    var machine = held()
    XCTAssertEqual(press(&machine, "s", extra: .maskControl), .init())
    XCTAssertEqual(press(&machine, "s", extra: .maskShift), .init())
    XCTAssertEqual(press(&machine, code: kVK_Return), .init())
  }

  func testAssigning() {
    var machine = held()
    XCTAssertEqual(press(&machine, "q", extra: .maskCommand), .init(way: .swallow, effects: [.assign("q")]))
    XCTAssertEqual(machine.up(kVK_ANSI_Q).way, .swallow)
    var other = held(.rightCommand)
    XCTAssertEqual(press(&other, "q", extra: .maskAlternate).effects, [.assign("q")])
  }

  // MARK: Searching

  func testFirstLetterActsAndMoreRefine() {
    var machine = held()
    XCTAssertEqual(press(&machine, "s", 0).effects, [.jump("s")])
    XCTAssertEqual(press(&machine, "a", 0.15), .init(way: .swallow, effects: [.found(["Safari", "Slack"], pick: 0)]))
    XCTAssertEqual(press(&machine, "f", 5).effects, [.found(["Safari"], pick: 0)])
    // A slip keeps what was found.
    XCTAssertEqual(press(&machine, "z", 5.1), .init(way: .swallow))
    XCTAssertEqual(release(&machine).effects, [.open("Safari", query: "saf", top: true), .ended])
  }

  func testWordFromAnUnassignedLetter() {
    var machine = held()
    _ = press(&machine, "x", 0)
    XCTAssertEqual(press(&machine, "c", 0.1).effects, [.found(["Xcode"], pick: 0)])
    let done = release(&machine)
    XCTAssertNil(done.replay)
    XCTAssertEqual(done.effects.first, .open("Xcode", query: "xc", top: true))
  }

  func testSlowLettersAreJumps() {
    var machine = held()
    _ = press(&machine, "c", 0)
    XCTAssertEqual(press(&machine, "a", 1).effects, [])
    var quick = held()
    _ = press(&quick, "s", 0)
    // Both have apps and no word starts with “sc”, so it is a second jump however quick.
    XCTAssertEqual(press(&quick, "c", 0.1).effects, [.jump("c")])
    XCTAssertEqual(release(&quick).effects, [.ended])
  }

  func testPickingAnotherMatch() {
    var machine = held()
    _ = press(&machine, "c", 0)
    XCTAssertEqual(press(&machine, "a", 0.1).effects, [.found(apps().matches("ca"), pick: 0)])
    let second = apps().matches("ca")[1]
    XCTAssertEqual(press(&machine, code: kVK_RightArrow).effects, [.found(apps().matches("ca"), pick: 1)])
    XCTAssertEqual(release(&machine).effects, [.open(second, query: "ca", top: false), .ended])
  }

  func testEscapeCancels() {
    var machine = held()
    _ = press(&machine, "c", 0)
    _ = press(&machine, "a", 0.1)
    XCTAssertEqual(press(&machine, code: kVK_Escape), .init(way: .swallow, effects: [.found([], pick: 0)]))
    XCTAssertEqual(release(&machine).effects, [.ended])
    // On its own it is for the app in front.
    hold(&machine)
    XCTAssertEqual(press(&machine, code: kVK_Escape), .init())
  }

  func testDeleteAndReturn() {
    var machine = held()
    _ = press(&machine, "c", 0)
    _ = press(&machine, "a", 0.1)
    XCTAssertEqual(press(&machine, code: kVK_Delete).effects, [.found([], pick: 0)])
    XCTAssertEqual(release(&machine).effects, [.ended])
    hold(&machine)
    _ = press(&machine, "x", 0)
    _ = press(&machine, "c", 0.1)
    XCTAssertEqual(press(&machine, code: kVK_Return).effects, [.open("Xcode", query: "xc", top: true)])
    // Opened once, not again on release.
    XCTAssertEqual(release(&machine).effects, [.ended])
  }

  // MARK: The rest of the keys

  func testSpaceDigitsAndBrackets() {
    var machine = held()
    XCTAssertEqual(press(&machine, code: kVK_ANSI_2), .init(way: .swallow, effects: [.desktop(1)]))
    XCTAssertEqual(press(&machine, code: kVK_ANSI_3, extra: .maskCommand).effects, [.take(2)])
    XCTAssertEqual(press(&machine, code: kVK_ANSI_9), .init())
    XCTAssertEqual(press(&machine, code: kVK_ANSI_LeftBracket).effects, [.step(-1)])
    XCTAssertEqual(press(&machine, code: kVK_ANSI_RightBracket).effects, [.step(1)])
    XCTAssertEqual(press(&machine, code: kVK_Space), .init(way: .swallow, effects: [.find]))
    // What is typed next is for Quick Find.
    XCTAssertEqual(press(&machine, "s"), .init())
    var off = held()
    off.desktops = 0
    XCTAssertEqual(press(&off, code: kVK_ANSI_1), .init())
    XCTAssertEqual(press(&off, code: kVK_ANSI_LeftBracket), .init())
    _ = press(&off, "x")
    XCTAssertEqual(press(&off, code: kVK_Space), .init(way: .swallow, replay: false, effects: [.find]))
  }

  func testSwitcher() {
    // Right Option and Tab is what the switcher listens for already.
    var machine = held()
    XCTAssertEqual(press(&machine, code: kVK_Tab).way, .pass)
    XCTAssertEqual(press(&machine, "s"), .init())
    XCTAssertEqual(release(&machine).effects, [.ended])
    // Any other key has to be put as ⌥, down to letting go.
    var other = held(.rightCommand)
    XCTAssertEqual(press(&other, code: kVK_Tab).way, .relay)
    XCTAssertEqual(other.up(kVK_Tab).way, .swallow)
    XCTAssertEqual(other.modifiers(code: 56, flags: Self.rightCommand.union(.maskShift)).way, .relay)
    XCTAssertEqual(press(&other, code: kVK_Tab, extra: .maskShift).way, .relay)
    XCTAssertEqual(release(&other), .init(effects: [.letGo, .ended]))
    XCTAssertEqual(other.up(kVK_Tab).way, .swallow)
    XCTAssertFalse(other.needsKeys)
    other.switcher = false
    hold(&other)
    XCTAssertEqual(press(&other, code: kVK_Tab), .init())
  }

  func testSwitcherLeavesPreviouslyHeldKeyWithItsApp() {
    var machine = self.machine(.rightCommand)
    XCTAssertEqual(press(&machine, "s"), .init())
    hold(&machine)
    XCTAssertEqual(press(&machine, code: kVK_Tab).way, .relay)
    XCTAssertEqual(press(&machine, "s", repeats: true), .init())
    XCTAssertEqual(machine.up(kVK_ANSI_S), .init())
    XCTAssertEqual(press(&machine, "s").way, .relay)
    XCTAssertEqual(press(&machine, "s", repeats: true).way, .relay)

    var relay = held(.rightCommand)
    XCTAssertEqual(press(&relay, "s").effects, [.jump("s")])
    XCTAssertEqual(press(&relay, code: kVK_Tab).way, .relay)
    XCTAssertEqual(press(&relay, "s", repeats: true), .init(way: .swallow))

    var option = held()
    XCTAssertEqual(press(&option, "s").effects, [.jump("s")])
    XCTAssertEqual(press(&option, code: kVK_Tab), .init(effects: [.found([], pick: 0)]))
    XCTAssertEqual(press(&option, "s", repeats: true), .init(way: .swallow))
    XCTAssertEqual(option.up(kVK_ANSI_S), .init(way: .swallow))
  }

  /// Whatever is pressed and in whatever order, nothing is left behind once everything is up.
  func testNothingSticksWhateverIsPressed() {
    var seed: UInt64 = 7
    func random(_ below: Int) -> Int {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      return Int((seed >> 33) % UInt64(below))
    }
    let all = Self.codes.map { ($0.value, Optional($0.key)) }.sorted { $0.0 < $1.0 }
      + [kVK_Tab, kVK_Space, kVK_Escape, kVK_Return, kVK_Delete, kVK_ANSI_1, kVK_ANSI_9, kVK_ANSI_LeftBracket, kVK_RightArrow].map { ($0, nil) }
    for key in [AppKey.rightOption, .rightCommand, .capsLock] {
      for _ in 0..<3000 {
        var machine = machine(key)
        /// What the app in front believes is down.
        var app: Set<Int> = [], down: Set<Int> = [], withheld: Int?
        var time = 0.0
        func answer(_ reply: Machine.Reply) {
          if let up = reply.replay {
            guard let letter = withheld else { return XCTFail("nothing was held back") }
            if !up { app.insert(letter) }
            withheld = nil
          }
        }
        for _ in 0..<12 {
          time += Double(random(10)) / 10
          let (code, letter) = all[random(all.count)]
          if random(5) == 0 {
            answer(machine.held ? release(&machine) : hold(&machine))
          } else if down.contains(code), random(2) == 0 {
            down.remove(code)
            if machine.up(code).way == .pass { app.remove(code) }
          } else {
            let extra: CGEventFlags = [[], [], [], .maskShift, key.other][random(5)]
            let reply = machine.down(
              .init(code: code, letter: letter, flags: key.flags.union(extra), repeats: down.contains(code)), at: time)
            answer(reply)
            if reply.way == .pass { app.insert(code) }
            if reply.way == .swallow, letter != nil, reply.effects.isEmpty, !down.contains(code) { withheld = code }
            down.insert(code)
          }
        }
        if machine.held { answer(release(&machine)) }
        for code in down where machine.up(code).way == .pass { app.remove(code) }
        XCTAssertEqual(app, [], key.rawValue)
        XCTAssertFalse(machine.held)
        XCTAssertEqual(machine.needsKeys, key == .capsLock)
      }
    }
  }

  // MARK: Giving out letters

  func testLettersComeFromTheName() {
    XCTAssertEqual(AppLetters.letters("Google Chrome"), ["g", "c", "o", "l", "e", "h", "r", "m"])
    XCTAssertEqual(AppLetters.letters("Éditeur")[0], "e")
    XCTAssertEqual(AppLetters.letters("1Password")[0], "p")
    XCTAssertEqual(AppLetters.letters("GitHub").prefix(2), ["g", "h"])
    XCTAssertEqual(AppLetters.letters("微信"), [])
  }

  func testLettersStayPut() {
    let slack = ("slack", "Slack"), safari = ("safari", "Safari"), system = ("system", "System Settings")
    let first = AppLetters.assign([slack, safari], chosen: [:], before: [:])
    XCTAssertEqual(first, ["slack": "s", "safari": "a"])
    // Slack quits and Safari keeps what it had. Slack gets its own back.
    let second = AppLetters.assign([safari, system], chosen: [:], before: first)
    XCTAssertEqual(second, ["safari": "a", "system": "s"])
    let third = AppLetters.assign([safari, system, slack], chosen: [:], before: first.merging(second) { $1 })
    XCTAssertEqual(third["safari"], "a")
    XCTAssertEqual(Set(third.values).count, 3)
    XCTAssertEqual(third["system"], "s")
  }

  func testChosenLettersWin() {
    let apps = [("slack", "Slack"), ("safari", "Safari")]
    // Even for an app that isn't open.
    XCTAssertEqual(AppLetters.assign(apps, chosen: ["spotify": "s"], before: ["slack": "s"]), ["spotify": "s", "slack": "l", "safari": "a"])
    XCTAssertEqual(AppLetters.assign(apps, chosen: ["slack": ""], before: ["slack": "s"]), ["safari": "s"])
  }

  func testGroup() {
    let apps = [("safari", "Safari"), ("slack", "Slack"), ("notes", "Notes"), ("stocks", "Stocks")]
    let letters = AppLetters.assign(apps, chosen: ["notes": "s", "stocks": "k"], before: [:])
    XCTAssertEqual(AppLetters.group("s", apps, letters: letters, chosen: ["notes": "s", "stocks": "k"]), ["notes", "safari", "slack"])
  }

  func testSameLetterAgain() {
    XCTAssertEqual(AppAgain.window.step(front: "a", windows: 2, group: ["a"]), .window)
    XCTAssertEqual(AppAgain.window.step(front: "a", windows: 1, group: ["a", "b"]), .hide)
    XCTAssertEqual(AppAgain.hide.step(front: "a", windows: 5, group: ["a", "b"]), .hide)
    XCTAssertEqual(AppAgain.app.step(front: "b", windows: 5, group: ["a", "b"]), .app("a"))
    XCTAssertEqual(AppAgain.app.step(front: "a", windows: 3, group: ["a"]), .window)
  }

  // MARK: Matching

  func testMatching() {
    var search = apps()
    XCTAssertEqual(search.matches("vsc").first, "Visual Studio Code")
    XCTAssertEqual(search.matches("studio").first, "Visual Studio Code")
    XCTAssertEqual(search.matches("visuals").first, "Visual Studio Code")
    XCTAssertEqual(search.matches("ps").first, "Adobe Photoshop 2025")
    XCTAssertEqual(search.matches("ps", strict: true), [])
    XCTAssertEqual(search.matches("ff").first, "Firefox")
    XCTAssertEqual(search.matches("tmnl").first, "Terminal")
    XCTAssertEqual(search.matches("zzz"), [])
    // One that is open goes first among equals.
    let other = search.matches("cal")[1]
    search.running = [other]
    XCTAssertEqual(search.matches("cal").first, other)
  }

  func testLearning() {
    var search = apps()
    let best = search.matches("cal")[0], meant = search.matches("cal")[1]
    search.chose(best, for: "cal", top: true, at: 0)
    XCTAssertEqual(search.learned, [:])
    search.chose(meant, for: "cal", top: false, at: 100)
    XCTAssertEqual(search.matches("cal").first, meant)
    XCTAssertEqual(AppSearch(learned: search.learned).learned, ["cal": meant])
    // The wrong app came up, and a longer word followed at once.
    search.forget()
    search.chose("Safari", for: "s", top: true, at: 0)
    search.chose("Calendar", for: "ca", top: true, at: 10)
    search.chose("Calculator", for: "calc", top: true, at: 12)
    XCTAssertEqual(search.learned, ["ca": "Calculator"])
    search.chose("Calendar", for: "calce", top: true, at: 60)
    XCTAssertEqual(search.learned, ["ca": "Calculator"])
  }

  func testMatchingIsQuick() {
    var search = AppSearch()
    search.apps = (0..<400).map { AppSearch.App(id: "\($0)", name: "Some Application Number \($0) Studio", url: URL(fileURLWithPath: "/")) }
    let started = ContinuousClock.now
    for _ in 0..<20 { _ = search.matches("sns") }
    let each = (ContinuousClock.now - started) / 20
    print("matching 400 apps took \(each) in a debug build")
    XCTAssertLessThan(each, .milliseconds(100))
  }

  // MARK: Sharing keys

  func testClashes() {
    XCTAssertEqual(AppKey.rightOption.clash(dial: 61, dictation: [63], hyper: .capsLock), .dial)
    XCTAssertNil(AppKey.rightOption.clash(dial: 54, dictation: [63], hyper: .capsLock))
    XCTAssertNil(AppKey.rightOption.clash(dial: nil, dictation: [], hyper: .leftOption))
    XCTAssertEqual(AppKey.function.clash(dial: 61, dictation: [63], hyper: nil), .dictation)
    XCTAssertEqual(AppKey.rightCommand.clash(dial: 61, dictation: [], hyper: .rightCommand), .hyper)
    XCTAssertEqual(AppKey.controlOption.clash(dial: nil, dictation: [], hyper: .leftControl), .hyper)
    XCTAssertEqual(AppKey.capsLock.clash(dial: nil, dictation: [], hyper: nil), .needsHyper)
    XCTAssertEqual(AppKey.capsLock.clash(dial: nil, dictation: [], hyper: .rightOption), .needsHyper)
    XCTAssertNil(AppKey.capsLock.clash(dial: nil, dictation: [], hyper: .capsLock))
  }

  private func defaults() throws -> UserDefaults {
    let name = "AppKeysTests"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
    return defaults
  }

  @MainActor func testDialMakesWay() throws {
    let defaults = try defaults()
    let windows = WindowController(defaults: defaults)
    windows.makeWay(for: [61])
    XCTAssertEqual(windows.trigger, .rightCommand)
    windows.makeWay(for: [61, 54, 62])
    XCTAssertEqual(windows.trigger, .function)
    // Nobody chose it, so it goes home when App Keys is turned off.
    XCTAssertNil(defaults.string(forKey: "windowTrigger"))
    windows.makeWay(for: [])
    XCTAssertEqual(windows.trigger, .rightOption)
    // One that was picked stays, even in the way.
    windows.trigger = .rightOption
    windows.makeWay(for: [61])
    XCTAssertEqual(windows.trigger, .rightOption)
    XCTAssertEqual(WindowController(defaults: defaults).trigger, .rightOption)
  }

  func testHyperKeyIsNotTappedAfterAnApp() {
    var hyper = HyperMachine()
    _ = hyper.handle(.keyDown, key: HyperMachine.keyCode, time: 0)
    hyper.markUsed()
    XCTAssertEqual(hyper.handle(.keyUp, key: HyperMachine.keyCode, time: 0.1), .swallow)
    _ = hyper.handle(.keyDown, key: HyperMachine.keyCode, time: 1)
    XCTAssertEqual(hyper.handle(.keyUp, key: HyperMachine.keyCode, time: 1.1), .tap)
  }

  @MainActor func testChoosingLettersIsSaved() throws {
    let defaults = try defaults()
    let keys = AppKeys(defaults: defaults)
    XCTAssertEqual(keys.key, .rightOption)
    keys.show([.init(id: "slack", name: "Slack", pid: 1), .init(id: "safari", name: "Safari", pid: 2)])
    keys.choose("x", for: "slack")
    XCTAssertEqual(keys.letters, ["slack": "x", "safari": "a"])
    // A letter goes to one app only.
    keys.choose("x", for: "safari")
    XCTAssertEqual(keys.letters["safari"], "x")
    XCTAssertNotEqual(keys.letters["slack"], "x")
    keys.key = .rightCommand
    let again = AppKeys(defaults: defaults)
    XCTAssertEqual(again.chosen, ["safari": "x"])
    XCTAssertEqual(again.key, .rightCommand)
    keys.choose(nil, for: "safari")
    XCTAssertEqual(keys.letters["safari"], "a")
  }

  // MARK: Drawing

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawAppKeys`
  @MainActor func testDrawAppKeys() throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw these.")
    }
    _ = NSApplication.shared
    func draw(_ view: some View, _ size: CGSize, _ name: String) throws {
      for dark in [false, true] {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor))
          .environment(\.colorScheme, dark ? .dark : .light))
        let window = NSWindow(
          contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
          .write(to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(dark ? "dark" : "light").png"))
      }
    }
    let defaults = try defaults()
    let keys = AppKeys(defaults: defaults)
    keys.show([
      .init(id: "com.apple.Safari", name: "Safari", pid: 1), .init(id: "com.apple.Notes", name: "Notes", pid: 2),
      .init(id: "com.apple.systempreferences", name: "System Settings", pid: 3), .init(id: "com.apple.Terminal", name: "Terminal", pid: 4),
    ])
    keys.choose("m", for: "com.apple.Music")
    keys.choose("", for: "com.apple.Notes")
    try draw(AppKeysPage(keys: keys), CGSize(width: 760, height: 1060), "page")
    for clash in [AppKey.Clash.dial, .dictation, .hyper, .needsHyper] {
      keys.key = clash == .dictation ? .function : clash == .needsHyper ? .capsLock : .rightOption
      keys.pretend(clash)
      try draw(AppKeysPage(keys: keys), CGSize(width: 760, height: 420), "clash-\(clash)")
    }
    try draw(
      HStack { UtilityLockup(tool: .appkeys, state: .available, open: {}, perform: {}); ToolArtwork(tool: .appkeys, spread: true, scanning: false) }.padding(20),
      CGSize(width: 640, height: 180), "discover")
  }
}

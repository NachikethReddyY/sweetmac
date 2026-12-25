import Carbon.HIToolbox
import CoreGraphics

/// Decides what each key means while the key is held. It has no side effects, so tests can drive it.
struct AppKeysMachine {
  struct Press {
    let code: Int
    /// a to z, whatever the modifiers make of it.
    var letter: Character?
    var flags: CGEventFlags = []
    var repeats = false
    var opensAppRing = false
  }

  enum Way { case pass, swallow
    /// Swallow it, and send the window switcher a copy it understands.
    case relay
  }

  enum Effect: Equatable {
    case began, ended
    case jump(String), assign(String)
    /// Apps that match what was typed, best first. Empty when the search is over.
    case found([String], pick: Int)
    case open(String, query: String, top: Bool)
    case find
    case desktop(Int), take(Int), step(Int)
    /// The switcher needs to hear that the key was let go.
    case letGo
  }

  struct Reply: Equatable {
    var way = Way.pass
    /// The letter held back goes to the app in front after all, first. True if it is up again too.
    var replay: Bool?
    var effects: [Effect] = []
  }

  /// Letters this close together are a word. Slower ones are each a jump.
  static let together = 0.6
  static let digits = [
    kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9,
  ]

  var key = AppKey.rightOption
  /// Letters that have an app.
  var letters: Set<Character> = []
  /// 0 while desktops are off.
  var desktops = 0
  var switcher = false
  var searches = true
  /// Apps for what was typed. Strict leaves out loose matches.
  var matches: (_ query: String, _ strict: Bool) -> [String] = { _, _ in [] }

  private(set) var held = false
  /// Something was done with it, so it no longer needs a hint.
  private(set) var used = false
  private(set) var query = ""
  private var typed = -Double.infinity
  private var found: [String] = []
  private var pick = 0
  /// A letter with no app of its own, which may be the start of a word or meant for the app in front.
  private var withheld: (code: Int, up: Bool)?
  private var swallowed: Set<Int> = []
  private var relayedKeys: Set<Int> = []
  private var switching = false
  /// Nothing more to do until it is let go.
  private var over = false
  /// The hint is on screen, so Escape is for it.
  var hinted = false

  /// Whether key presses matter right now. Otherwise nobody has to look at them.
  var needsKeys: Bool { held || !swallowed.isEmpty || key == .capsLock }
  var searching: Bool { query.count > 1 }
  var isSwitching: Bool { switching }
  private var relays: Bool { key.flags != .maskAlternate }

  // MARK: The key itself

  mutating func modifiers(code: Int64, flags: CGEventFlags) -> Reply {
    guard key != .capsLock else { return Reply() }
    if !held { return key.begins(code: code, flags: flags) ? begin() : Reply() }
    guard key.isDown(in: flags) else { return end() }
    // ⇧ for going backwards.
    if switching { return Reply(way: relays ? .relay : .pass) }
    used = true
    return Reply()
  }

  private mutating func begin() -> Reply {
    forget()
    held = true
    return Reply(effects: [.began])
  }

  private mutating func end() -> Reply {
    var reply = Reply()
    if switching, relays { reply.effects.append(.letGo) }
    reply.replay = flush()
    if searching, found.indices.contains(pick) {
      reply.effects.append(.open(found[pick], query: query, top: pick == 0))
    }
    forget()
    reply.effects.append(.ended)
    return reply
  }

  /// Drops everything, as when the release was lost. Keys still down stay swallowed until they are up.
  mutating func forget() {
    held = false
    used = false
    query = ""
    found = []
    pick = 0
    withheld = nil
    switching = false
    relayedKeys.removeAll()
    over = false
    hinted = false
  }

  /// An app was chosen some other way.
  mutating func finish() {
    let was = held
    forget()
    held = was
    used = true
    over = true
  }

  private mutating func flush() -> Bool? {
    guard let letter = withheld else { return nil }
    withheld = nil
    // Its release goes to the app as well.
    swallowed.remove(letter.code)
    return letter.up
  }

  // MARK: Keys pressed with it

  mutating func up(_ code: Int) -> Reply {
    if key == .capsLock, code == Int(HyperMachine.keyCode) { return held ? end() : Reply() }
    if withheld?.code == code { withheld?.up = true }
    relayedKeys.remove(code)
    return Reply(way: swallowed.remove(code) != nil ? .swallow : .pass)
  }

  mutating func down(_ press: Press, at time: Double) -> Reply {
    let code = press.code
    if key == .capsLock, code == Int(HyperMachine.keyCode) { return held ? Reply() : begin() }
    guard held else {
      if press.repeats, swallowed.contains(code) { return Reply(way: .swallow) }
      // Its release was missed.
      swallowed.remove(code)
      return Reply()
    }
    if press.opensAppRing, !swallowed.contains(code), !switching {
      let replay = flush()
      let dismissHint = hinted || searching
      finish()
      return Reply(replay: replay, effects: dismissHint ? [.found([], pick: 0)] : [])
    }
    if switching {
      // A key held before entering the switcher still belongs to the app that saw it go down.
      if press.repeats {
        if relayedKeys.contains(code) { return Reply(way: .relay) }
        return Reply(way: swallowed.contains(code) ? .swallow : .pass)
      }
      guard relays else { return Reply() }
      swallowed.insert(code)
      relayedKeys.insert(code)
      return Reply(way: .relay)
    }
    let arrow = [kVK_LeftArrow, kVK_UpArrow].contains(code) ? -1 : [kVK_RightArrow, kVK_DownArrow].contains(code) ? 1 : 0
    if press.repeats {
      // Holding a letter down is typing, not searching.
      if withheld?.code == code { return pass() }
      guard swallowed.contains(code) else { return Reply() }
      if !searching || (arrow == 0 && code != kVK_Delete) { return Reply(way: .swallow) }
    }
    if over { return pass() }

    let held = press.flags.intersection([.maskControl, .maskAlternate, .maskCommand]).subtracting(key.flags)
    let shift = press.flags.contains(.maskShift) && key != .rightShift
    let other = held == key.other
    guard held.isEmpty || other else { return pass() }

    if code == kVK_Tab, !other {
      if searching { return move(shift ? -1 : 1, code) }
      guard switcher else { return pass() }
      switching = true
      used = true
      // A word begun and then left for the switcher is nobody's typing.
      withheld = nil
      query = ""
      if relays {
        swallowed.insert(code)
        relayedKeys.insert(code)
      }
      return Reply(way: relays ? .relay : .pass, effects: [.found([], pick: 0)])
    }
    if searching, !other {
      switch code {
      case kVK_Return:
        let open = found.indices.contains(pick) ? [Effect.open(found[pick], query: query, top: pick == 0)] : []
        finish()
        return take(code, open)
      case kVK_Delete: return search(String(query.dropLast()), code)
      case _ where arrow != 0: return move(arrow, code)
      default: break
      }
    }
    if code == kVK_Escape, used || hinted || withheld != nil {
      finish()
      return take(code, [.found([], pick: 0)])
    }
    // Capitals and the like are for the app in front.
    guard !shift || searching else { return pass() }

    if code == kVK_Space, !other {
      if searching { return take(code) }
      let replay = flush()
      finish()
      return Reply(way: .swallow, replay: replay, effects: take(code, [.find]).effects)
    }
    if let letter = press.letter { return other ? assign(letter, code) : type(letter, code, time) }
    if let digit = Self.digits.firstIndex(of: code) {
      if searching { return search(query + "\(digit + 1)", code, orKeep: true) }
      guard digit < desktops else { return pass() }
      return act(other ? .take(digit) : .desktop(digit), code)
    }
    if code == kVK_ANSI_LeftBracket || code == kVK_ANSI_RightBracket, desktops > 1, !other {
      return act(.step(code == kVK_ANSI_LeftBracket ? -1 : 1), code)
    }
    return pass()
  }

  private mutating func type(_ letter: Character, _ code: Int, _ time: Double) -> Reply {
    var reply = Reply()
    // While matches are showing there is no hurry.
    if query.count == 1, time - typed > Self.together {
      reply.replay = flush()
      query = ""
    }
    if searching { return search(query + String(letter), code, orKeep: true) }
    if query == String(letter), !letters.contains(letter) { return pass() }
    if searches, !query.isEmpty, query != String(letter) {
      let next = query + String(letter)
      let found = matches(next, letters.contains(letter))
      if !found.isEmpty {
        withheld = nil
        return show(found, for: next, code)
      }
      reply.replay = flush()
    }
    typed = time
    query = String(letter)
    if letters.contains(letter) {
      let done = take(code, [.jump(query)])
      return Reply(way: done.way, replay: reply.replay, effects: done.effects)
    }
    if searches, !key.passesAtOnce, !matches(query, true).isEmpty {
      withheld = (code, false)
      swallowed.insert(code)
      reply.way = .swallow
    } else {
      query = ""
    }
    return reply
  }

  private mutating func search(_ text: String, _ code: Int, orKeep: Bool = false) -> Reply {
    guard text.count > 1 else {
      query = ""
      found = []
      return take(code, [.found([], pick: 0)])
    }
    let next = matches(text, false)
    // A slip of the finger leaves the matches as they were.
    return next.isEmpty && orKeep ? take(code) : show(next, for: text, code)
  }

  private mutating func show(_ next: [String], for text: String, _ code: Int) -> Reply {
    query = text
    found = next
    pick = 0
    return take(code, [.found(next, pick: 0)])
  }

  private mutating func move(_ by: Int, _ code: Int) -> Reply {
    guard !found.isEmpty else { return take(code) }
    pick = (pick + by + found.count) % found.count
    return take(code, [.found(found, pick: pick)])
  }

  private mutating func assign(_ letter: Character, _ code: Int) -> Reply {
    act(.assign(String(letter)), code)
  }

  /// Something other than typing, so a word begun is over.
  private mutating func act(_ effect: Effect, _ code: Int) -> Reply {
    let replay = flush()
    var reply = take(code, searching ? [.found([], pick: 0), effect] : [effect])
    query = ""
    found = []
    reply.replay = replay
    return reply
  }

  private mutating func take(_ code: Int, _ effects: [Effect] = []) -> Reply {
    used = true
    swallowed.insert(code)
    return Reply(way: .swallow, effects: effects)
  }

  /// Not ours. Any letter held back goes first, so they arrive in order.
  private mutating func pass() -> Reply {
    used = true
    if !searching { query = "" }
    return Reply(way: .pass, replay: flush())
  }
}

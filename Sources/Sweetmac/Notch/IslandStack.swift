import Foundation

/// Something under way that the island can show.
enum LiveKind: Hashable {
  case agent(AgentSession.Kind), focus, reminder, music, awake
}

/// The one island and what waits behind it. Only one thing is ever shown: what is under way takes
/// turns, and news comes and goes on top of it.
///
/// The rule for news: if it has to be read or watched, the island becomes it and then turns back.
/// If its icon says it all, it leaves the island as a droplet and rejoins.
struct IslandStack: Equatable {
  struct Entry: Equatable {
    var kind: LiveKind
    var since: Date
    var needsYou = false
  }

  struct Notice: Equatable {
    var flash: NotchFlash
    var posted: Date
  }

  /// News older than this is no longer news.
  static let stale: TimeInterval = 60
  /// How long a droplet takes to come home.
  static let homeward = 0.42

  private(set) var entries: [Entry] = []
  /// Chosen by scrolling, until it ends or something needs you.
  private(set) var picked: LiveKind?
  private(set) var current: Notice?
  private(set) var queue: [Notice] = []
  /// The droplet is on its way back into the island.
  private(set) var rejoining = false
  /// Something is open, so news waits.
  var blocked = false
  /// What is open stays here even after it has ended, so it doesn't vanish from under the pointer.
  var kept: LiveKind?

  /// What needs you first, then whatever started last.
  var order: [LiveKind] {
    // Keeping awake is a state more than an event, so it waits behind whatever else there is.
    entries.sorted {
      ($0.needsYou ? 1 : 0, $0.kind == .awake ? 0 : 1, $0.since) > ($1.needsYou ? 1 : 0, $1.kind == .awake ? 0 : 1, $1.since)
    }.map(\.kind)
  }
  /// What the island shows when there is no news.
  var shown: LiveKind? { kept ?? picked ?? order.first }

  /// Takes what is under way now. Returns what has joined out of sight, behind one picked by hand.
  @discardableResult
  mutating func sync(_ active: [(kind: LiveKind, needsYou: Bool)], now: Date) -> [LiveKind] {
    let was = entries
    entries = active.map { item in
      let old = was.first { $0.kind == item.kind }
      return Entry(kind: item.kind, since: old?.since ?? now, needsYou: item.needsYou)
    }
    let wanting = entries.contains { entry in
      entry.needsYou && !was.contains { $0.kind == entry.kind && $0.needsYou }
    }
    if wanting || !entries.contains(where: { $0.kind == picked }) { picked = nil }
    guard picked != nil else { return [] }
    return entries.map(\.kind).filter { kind in !was.contains { $0.kind == kind } }
  }

  /// Turns to the next or the one before. False if there is nothing to turn to.
  @discardableResult
  mutating func step(_ by: Int) -> Bool {
    let order = order
    guard order.count > 1, let shown else { return false }
    let at = order.firstIndex(of: shown) ?? 0
    let next = order[((at + by) % order.count + order.count) % order.count]
    picked = next
    if kept != nil { kept = next }
    return true
  }

  /// Takes some news. True if what is on show changed, so its time starts again.
  @discardableResult
  mutating func post(_ flash: NotchFlash, now: Date) -> Bool {
    let notice = Notice(flash: flash, posted: now)
    queue.removeAll { $0.flash.source == flash.source }
    if current?.flash.source == flash.source {
      current = notice
      rejoining = false
      return true
    }
    if case .level = flash {
      guard !blocked else { return false }
      // A key press is answered at once; what it covers comes back afterwards.
      if let current { queue.insert(Notice(flash: current.flash, posted: now), at: 0) }
      current = notice
      rejoining = false
      return true
    }
    let place = queue.firstIndex { $0.flash.rank < flash.rank } ?? queue.count
    queue.insert(notice, at: place)
    return advance(now: now)
  }

  /// Brings on the next news if the island is free for it.
  @discardableResult
  mutating func advance(now: Date) -> Bool {
    guard current == nil, !blocked else { return false }
    queue.removeAll { now.timeIntervalSince($0.posted) > Self.stale }
    guard !queue.isEmpty else { return false }
    current = queue.removeFirst()
    rejoining = false
    return true
  }

  /// How long until `expire`.
  var wait: Double? { current.map { rejoining ? Self.homeward : $0.flash.hold } }

  /// Its time is up. A droplet first goes home. True once it has merged with the island.
  @discardableResult
  mutating func expire(now: Date) -> Bool {
    guard let current else { return false }
    if current.flash.droplet && !rejoining {
      rejoining = true
      return false
    }
    let merged = rejoining
    clear()
    advance(now: now)
    return merged
  }

  private mutating func clear() {
    current = nil
    rejoining = false
  }

  /// Takes back news that is shown some other way.
  mutating func withdraw(source: String, now: Date) {
    queue.removeAll { $0.flash.source == source }
    guard current?.flash.source == source else { return }
    clear()
    advance(now: now)
  }

  /// Something opened. Pause its notice until the island is free again.
  mutating func cover() {
    blocked = true
    defer { clear() }
    guard let current, !rejoining else { return }
    if case .level = current.flash { return }
    queue.insert(current, at: 0)
  }
}

extension NotchFlash {
  /// News from the same place replaces what it said before.
  var source: String {
    switch self {
    case .level: "level"
    case .power: "power"
    case .batteryNotice: "battery-notice"
    case .device(let device): "device-\(device.id)"
    case .agent(let session), .asks(let session): "agent-\(session.id)"
    case .joined(let kind): "joined-\(kind)"
    }
  }

  /// Which waiting news goes first: what needs you, then what has finished, then the rest.
  var rank: Int {
    switch self {
    case .asks: 3
    case .power(let state): state.low ? 3 : 1
    case .batteryNotice(.warm), .batteryNotice(.drained): 3
    case .batteryNotice: 2
    case .device(let device): device.low ? 3 : 1
    case .agent: 2
    case .level, .joined: 1
    }
  }

  var hold: Double {
    switch self {
    case .level: 1.4
    case .power(let state): state.low ? 4 : 2.6
    case .batteryNotice: 10
    case .device(let device): device.low ? 4.5 : 3
    case .agent: 4
    case .asks: 5
    case .joined: 2
    }
  }

  var agent: AgentSession.Kind? {
    switch self {
    case .agent(let session), .asks(let session): session.kind
    case .level, .power, .batteryNotice, .device, .joined: nil
    }
  }

  var belowNotch: Bool {
    switch self {
    case .level, .agent: true
    case .asks, .power, .batteryNotice, .device, .joined: false
    }
  }

  /// Its icon says it all, so it leaves as a droplet instead of taking the island over.
  var droplet: Bool {
    switch self {
    case .joined: true
    case .power(let state): !state.low
    case .level, .agent, .asks, .batteryNotice, .device: false
    }
  }
}

extension PowerState {
  var low: Bool { !pluggedIn && percent <= 20 }
}

extension AgentSession {
  /// The words of the question it is waiting on, where the log has them.
  var askedText: String? {
    guard question != nil else { return nil }
    return steps.last { !$0.done && !$0.asks.isEmpty }?.asks
  }

  /// It asked something, or wants its plan approved, and can't go on without an answer. A tool
  /// waiting for permission can't be told from one that is running.
  var question: String? {
    guard state == .working else { return nil }
    let waiting = Set(steps.filter { !$0.done }.map(\.text))
    if !waiting.isDisjoint(with: ["AskUserQuestion", "Request user input"]) { return "Has a question for you" }
    return waiting.contains("ExitPlanMode") ? "Has a plan for you to approve" : nil
  }
}

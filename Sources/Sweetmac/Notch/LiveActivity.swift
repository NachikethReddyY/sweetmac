import AppKit

/// Everything the island needs to show one thing that is under way.
enum LiveItem: Equatable {
  /// All of one agent's sessions, the one to show first.
  case agent(AgentSession.Kind, [AgentSession])
  case focus(LiveTimer)
  case reminder(LiveTimer)
  case music(LiveTrack)
  case awake(LiveTimer)

  var kind: LiveKind {
    switch self {
    case .agent(let kind, _): .agent(kind)
    case .focus: .focus
    case .reminder: .reminder
    case .music: .music
    case .awake: .awake
    }
  }

  /// Under way now, rather than only paused or finished.
  var active: Bool {
    switch self {
    case .agent(_, let sessions): sessions.contains { $0.state == .working }
    case .focus(let timer), .reminder(let timer): timer.running
    case .music(let track): track.playing
    case .awake: true
    }
  }

  var needsYou: Bool {
    if case .agent(_, let sessions) = self { sessions.contains { $0.question != nil } } else { false }
  }

  /// What is left on a timer.
  var time: String? {
    switch self {
    case .focus(let timer), .reminder(let timer), .awake(let timer): timer.time
    case .agent, .music: nil
    }
  }

  /// Room for it on each side of the camera.
  var wing: CGFloat {
    switch self {
    case .agent: 60
    case .music: 50
    case .focus, .reminder, .awake: (time?.count ?? 0) > 5 ? 76 : 68
    }
  }

  var cardHeight: CGFloat {
    switch self {
    case .agent(_, let sessions): sessions.count > 1 ? 164 : 140
    case .music: 120
    case .focus, .reminder, .awake: 112
    }
  }

  /// An agent's sessions with the one to show first, in an order that holds still while they write.
  static func agents(_ sessions: [AgentSession]) -> [LiveItem] {
    [AgentSession.Kind.claude, .codex].compactMap { kind in
      let own = sessions.filter { $0.kind == kind }.sorted { $0.id < $1.id }
      let working = own.filter { $0.state == .working }
      // With none at work, the last one to stop.
      let shown = working.isEmpty ? own.max { $0.updated < $1.updated }.map { [$0] } ?? [] : working
      guard !shown.isEmpty else { return nil }
      return .agent(kind, shown.filter { $0.question != nil } + shown.filter { $0.question == nil })
    }
  }
}

struct LiveTimer: Equatable {
  var title: String
  var detail: String
  var time: String
  /// The share still to go.
  var left: Double
  var running = true
}

struct LiveTrack: Equatable {
  var title: String
  var artist: String
  var playing: Bool
  /// What Dock Shelf found playing, such as a video in a browser. Nil for the notch's own players.
  var source: MediaSource?
}

/// The buttons on an open activity.
enum LiveAction { case previous, playPause, next, focusToggle, focusSkip, focusStop, reminderCancel, awakeStop }

/// What the pointer is on and what that should open. It decides; whoever holds it keeps the clock.
struct IslandHover: Equatable {
  enum Side { case left, right }
  enum Target: Equatable {
    case notch, item(Side)
    /// News, which pointing at only holds.
    case news
  }
  enum Open: Equatable { case panel, card(Side) }

  private(set) var open: Open?
  private(set) var over: Target?

  enum Step: Equatable {
    /// Still on the same thing: leave any wait running.
    case same
    /// What is open is what should be: forget any wait.
    case settled
    case after(Double)
  }

  private var aim: Open? {
    switch over {
    case .notch: .panel
    // A card keeps to the side it opened on.
    case .item(let side): if case .card = open { open } else { .card(side) }
    case .news, nil: nil
    }
  }

  /// Short waits, so brushing past opens nothing and slipping off for a moment closes nothing.
  mutating func move(to target: Target?, again: Bool = false) -> Step {
    guard again || target != over else { return .same }
    over = target
    switch (open, aim) {
    case (let now, let next) where now == next: return .settled
    case (nil, .panel): return .after(0.18)
    case (nil, .card): return .after(0.14)
    // On the way across to something else, most likely.
    case (.card, .panel): return .after(0.35)
    case (_, nil): return .after(0.3)
    default: return .after(0.1)
    }
  }

  /// The wait is over.
  mutating func settle() { open = aim }
  /// Opened or closed some other way, such as by a click.
  mutating func set(_ new: Open?) { open = new }
}

/// Where everything on the island goes. Across is measured from the middle of the screen, down
/// from its top.
struct IslandLayout: Equatable {
  /// What the island itself is being.
  enum Face: Equatable {
    case bare
    /// Something under way, with this much room each side of the camera.
    case compact(wing: CGFloat)
    case banner
    case panel(CGSize, window: CGSize)
    /// Out of the way of an open card.
    case tucked
  }
  enum Bead: Equatable { case ball, wide }

  static let cardWidth: CGFloat = 340
  static let cardRadius: CGFloat = 28
  /// How far a card's top corners flare into the screen's edge.
  static let cardFlare: CGFloat = 12
  static let beadWidth: CGFloat = 172
  /// How much the island's flared top corners take from each side.
  static let flare: CGFloat = 10

  var metrics: NotchMetrics
  var screen: CGFloat = 1440
  var face: Face
  var side = IslandHover.Side.left
  var cardHeight: CGFloat = 140
  var bead: Bead?
  enum Pendant { case level, completion }
  var pendant: Pendant?

  /// A number for each kind of face, whatever its size.
  var stage: Int {
    switch face {
    case .bare: 0
    case .compact: 1
    case .banner: 3
    case .panel: 4
    case .tucked: 5
    }
  }

  /// Whether the activity itself is on show, closed or open.
  var showsItem: Bool { stage == 1 || stage == 5 }

  /// The space kept clear for the camera, or a small gap where there is none.
  var camera: CGFloat { metrics.physical ? metrics.width : 24 }

  var body: CGSize {
    switch face {
    case .bare: CGSize(width: metrics.width, height: metrics.height)
    case .compact(let wing): CGSize(width: camera + wing * 2, height: metrics.height)
    case .banner: CGSize(width: max(380, metrics.width + 120), height: metrics.height + 56)
    case .panel(let size, _): size
    // With no camera to sit behind, it slips off the top of the screen.
    case .tucked: metrics.physical ? CGSize(width: metrics.width, height: metrics.height) : CGSize(width: 60, height: 0)
    }
  }

  /// The visible side of the island, seen from the middle.
  var edge: CGFloat {
    let edge = body.width / 2 - Self.flare
    return metrics.physical ? max(edge, metrics.width / 2) : edge
  }

  private var sign: CGFloat { side == .left ? -1 : 1 }

  /// An open activity is the notch grown toward the side it is on: from the top of the screen,
  /// over the camera, and down. Without a camera it hangs in the middle.
  var card: CGRect {
    let far = metrics.physical ? metrics.width / 2 + 4 : 0
    let width = min(Self.cardWidth, metrics.physical ? screen / 2 + far - 16 : screen - 16)
    let x = metrics.physical ? (side == .left ? far - width : -far) : -width / 2
    return CGRect(x: x, y: 0, width: width, height: drop + cardHeight)
  }

  /// How far down a card's content starts: just under the camera.
  var drop: CGFloat { metrics.physical ? metrics.height - 8 : 0 }

  /// The part of the card with things on it.
  var content: CGRect { CGRect(x: card.minX, y: drop, width: card.width, height: cardHeight) }

  /// What a card grows out of: the camera and the item's place beside it.
  func origin(wing: CGFloat) -> CGRect {
    let half = camera / 2 + wing - Self.flare
    guard metrics.physical else { return CGRect(x: -half, y: 0, width: half * 2, height: metrics.height) }
    return CGRect(x: side == .left ? -half : -camera / 2, y: 0, width: half + camera / 2, height: metrics.height)
  }

  /// Where that activity sits when it isn't open, which is what the card grows out of.
  func home(wing: CGFloat) -> CGRect {
    let height = max(metrics.height - 6, 8)
    let half = camera / 2 + wing - Self.flare
    guard metrics.physical else { return CGRect(x: -half, y: 3, width: half * 2, height: height) }
    return CGRect(x: side == .left ? -half : camera / 2, y: 3, width: half - camera / 2, height: height)
  }

  var ball: CGFloat { min(28, metrics.height - 4) }

  /// A droplet, once it has left. It goes to the right, clear of the menus of the app in front.
  var beadOut: CGRect {
    let width = bead == .wide ? Self.beadWidth : ball
    return CGRect(x: edge + 24, y: (metrics.height - ball) / 2, width: width, height: ball)
  }
  /// Out of sight behind the island's edge.
  var beadHome: CGRect {
    let side = ball * 0.6
    return CGRect(x: edge - side - 4, y: (metrics.height - side) / 2, width: side, height: side)
  }

  func pendantOut(_ kind: Pendant) -> CGRect {
    let width: CGFloat = kind == .completion ? 294 : 216
    let height: CGFloat = kind == .completion ? 48 : 36
    return CGRect(x: -width / 2, y: body.height + 18, width: width, height: height)
  }

  var pendantHome: CGRect {
    CGRect(x: -17, y: body.height - 18, width: 34, height: 18)
  }

  func hit(_ point: CGPoint) -> IslandHover.Target? {
    guard point.y >= -2 else { return nil }
    func within(_ rect: CGRect, _ slack: CGFloat) -> Bool {
      // The top of the screen stops the pointer, so everything reaches up to it.
      point.x >= rect.minX - slack && point.x <= rect.maxX + slack && point.y <= rect.maxY + slack
    }
    let middle = CGRect(x: -body.width / 2, y: 0, width: body.width, height: body.height)
    let completion = pendantOut(.completion)
    if pendant == .completion, point.y >= completion.minY - 5, within(completion, 5) { return .news }
    if bead != nil && within(beadOut, 5) { return .news }
    switch face {
    case .panel(_, let window):
      return within(CGRect(x: -window.width / 2, y: 0, width: window.width, height: window.height), 0) ? .notch : nil
    case .tucked:
      if metrics.physical && within(middle, 0) { return .notch }
      return within(card, 6) ? .item(side) : nil
    case .banner: return within(middle, 2) ? .news : nil
    case .bare: return within(middle, 0) ? .notch : nil
    case .compact:
      guard within(middle, 2) else { return nil }
      if metrics.physical && abs(point.x) <= camera / 2 { return .notch }
      return .item(point.x < 0 ? .left : .right)
    }
  }

  /// The window that holds all of this, centred, with room for a spring to overshoot.
  var window: CGSize {
    if case .panel(_, let window) = face { return CGSize(width: window.width + 24, height: window.height + 22) }
    var half = body.width / 2
    var height = body.height
    if face == .tucked {
      half = max(half, max(-card.minX, card.maxX))
      height = max(height, card.maxY)
    }
    if bead != nil { half = max(half, beadOut.maxX) }
    if let pendant {
      let rect = pendantOut(pendant)
      half = max(half, rect.width / 2)
      height = max(height, rect.maxY)
    }
    let still = face == .bare && bead == nil && pendant == nil
    return CGSize(width: half * 2 + (still ? 0 : 24), height: height + (still ? 0 : 14))
  }
}

/// The notch window's content, which says where the pointer is. SwiftUI's own hovering goes by
/// shapes that are still moving; this goes by where they will come to rest.
final class IslandTracker: NSView {
  /// Measured as in `IslandLayout`, and nil once the pointer has left.
  var moved: (CGPoint?) -> Void = { _ in }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(
      rect: .zero,
      options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag], owner: self))
  }

  override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
  override func mouseMoved(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    moved(CGPoint(x: point.x - bounds.midX, y: bounds.maxY - point.y))
  }
  override func mouseExited(with event: NSEvent) { moved(nil) }
}

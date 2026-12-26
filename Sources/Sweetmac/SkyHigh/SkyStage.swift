import AppKit
import SwiftUI

/// What the character is doing.
enum SkyMood: String, CaseIterable {
  case listening, thinking, speaking, pointing

  /// Nil when there is nothing to show, so nothing is on screen and nothing runs.
  static func of(_ activity: SkyActivity, flying: Bool, marks: Bool) -> SkyMood? {
    if activity.listening { return .listening }
    if flying { return .pointing }
    if activity.speaking { return .speaking }
    if activity.asking { return .thinking }
    return marks ? .pointing : nil
  }
}

struct SkyActivity: Equatable {
  var listening = false
  /// A question is waiting for, or receiving, its answer.
  var asking = false
  var speaking = false
}

/// The window the answer is about. `frame` is in the system's screen coordinates, measured from the top left.
struct SkyPlace: Equatable {
  var window: CGWindowID
  var pid: pid_t
  var frame: CGRect
}

/// Where things go. All of it is worked out here, away from any window.
enum SkyMap {
  /// From the picture's 0–1000 to a point in a view of this size, measured from the top left.
  static func point(_ at: CGPoint, in size: CGSize) -> CGPoint {
    CGPoint(x: min(max(at.x / 1000, 0), 1) * size.width, y: min(max(at.y / 1000, 0), 1) * size.height)
  }

  static func box(_ box: CGRect, in size: CGSize) -> CGRect {
    let a = point(box.origin, in: size), b = point(CGPoint(x: box.maxX, y: box.maxY), in: size)
    return CGRect(x: a.x, y: a.y, width: max(b.x - a.x, 8), height: max(b.y - a.y, 8))
  }

  static func radius(_ radius: CGFloat, in size: CGSize) -> CGFloat {
    min(max(radius / 1000 * size.width, 14), max(min(size.width, size.height) / 2, 14))
  }

  /// From the system's top-left screen coordinates to AppKit's bottom-left ones.
  static func appKit(_ frame: CGRect, primaryHeight: CGFloat) -> CGRect {
    CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
  }

  /// Where the arrow touches a mark, in the window: its edge when it surrounds something, so that stays in view.
  static func tip(_ mark: SkyMark, in size: CGSize) -> CGPoint {
    switch mark.shape {
    case .circle(let centre, let r):
      let at = point(centre, in: size), edge = radius(r, in: size) * 0.71
      return CGPoint(x: min(at.x + edge, size.width), y: min(at.y + edge, size.height))
    case .box(let area):
      let area = box(area, in: size)
      return CGPoint(x: min(area.maxX, size.width), y: min(area.maxY, size.height))
    default: return point(mark.spot, in: size)
    }
  }

  /// From a point in the window to one on the screen, in AppKit's coordinates.
  static func screen(_ inside: CGPoint, window: CGRect, primaryHeight: CGFloat) -> CGPoint {
    return CGPoint(x: window.minX + inside.x, y: primaryHeight - window.minY - inside.y)
  }

  /// A point along the arc the character flies, `t` from 0 to 1.
  static func flight(from: CGPoint, to: CGPoint, t: CGFloat) -> CGPoint {
    let t = min(max(t, 0), 1), eased = t * t * (3 - 2 * t)
    let lift = min(hypot(to.x - from.x, to.y - from.y) * 0.25, 120)
    let bend = CGPoint(x: (from.x + to.x) / 2, y: max(from.y, to.y) + lift)
    func mix(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat) -> CGFloat {
      (1 - eased) * (1 - eased) * a + 2 * (1 - eased) * eased * b + eased * eased * c
    }
    return CGPoint(x: mix(from.x, bend.x, to.x), y: mix(from.y, bend.y, to.y))
  }
}

/// What the controller draws through. Tests stand in for it.
@MainActor protocol SkyStaging: AnyObject {
  func aim(_ place: SkyPlace?)
  func update(_ activity: SkyActivity)
  func show(_ marks: [SkyMark], drawing: Bool, character: Bool)
  func clear()
}

@MainActor final class SkyStageModel: ObservableObject {
  struct Shown: Identifiable {
    let id: Int
    let mark: SkyMark
    let at: Date
  }
  @Published var marks: [Shown] = []
  @Published var mood = SkyMood.thinking
  /// The character is pointing at something, so it has its arrow.
  @Published var aiming = false
}

/// Two see-through windows that take no clicks: one over the window asked about, for the drawings, and a small
/// one for the character. Neither exists, and no timer runs, while there is nothing to show.
@MainActor final class SkyStage: SkyStaging {
  /// How long drawings stay after the answer is over.
  static let linger: TimeInterval = 30
  static let orbSide: CGFloat = 104
  /// Where the arrow's tip is in the small window, from its top left.
  static let tip = CGPoint(x: 18, y: 18)

  private let model = SkyStageModel()
  private var place: SkyPlace?
  private var activity = SkyActivity()
  private var canvas: NSPanel?
  private var orb: NSPanel?
  private var timer: Timer?
  private var character = true
  private var queue: [SkyMark] = []
  private var count = 0
  private var ticks = 0
  private var position: CGPoint?
  private var spot: CGPoint?
  private var flight: (from: CGPoint, start: TimeInterval)?
  private var nextMark: TimeInterval = 0
  private var expiry: TimeInterval?

  private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
  private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

  func aim(_ place: SkyPlace?) {
    if place != self.place { clear() }
    self.place = place
  }

  func update(_ activity: SkyActivity) {
    // A new question starts with a clean window.
    if (activity.listening && !self.activity.listening) || (activity.asking && !self.activity.asking) { clear() }
    self.activity = activity
    refresh()
  }

  func show(_ marks: [SkyMark], drawing: Bool, character: Bool) {
    self.character = character
    guard drawing, place != nil, !marks.isEmpty else { return refresh() }
    queue += marks
    refresh()
  }

  func clear() {
    queue = []
    model.marks = []
    spot = nil
    flight = nil
    expiry = nil
    canvas?.orderOut(nil)
    canvas = nil
    refresh()
  }

  private var mood: SkyMood? {
    SkyMood.of(activity, flying: flight != nil, marks: !model.marks.isEmpty || !queue.isEmpty)
  }

  private func refresh() {
    guard let mood else {
      timer?.invalidate()
      timer = nil
      orb?.orderOut(nil)
      orb = nil
      position = nil
      return
    }
    model.mood = mood
    model.aiming = spot != nil && !activity.listening
    if character, orb == nil {
      let panel = Self.overlay(NSHostingView(rootView: SkyOrbHost(model: model)))
      panel.setFrame(CGRect(x: 0, y: 0, width: Self.orbSide, height: Self.orbSide), display: false)
      orb = panel
      position = position ?? beside(NSEvent.mouseLocation)
      move()
      panel.orderFrontRegardless()
    } else if !character, orb != nil {
      orb?.orderOut(nil)
      orb = nil
    }
    if timer == nil {
      let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    }
  }

  private static func overlay(_ view: NSView) -> NSPanel {
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    // Clicks and scrolling go to whatever is underneath.
    panel.ignoresMouseEvents = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.contentView = view
    return panel
  }

  private func beside(_ mouse: CGPoint) -> CGPoint { CGPoint(x: mouse.x + 14, y: mouse.y - 14) }

  private func move() {
    guard let position else { return }
    orb?.setFrameOrigin(CGPoint(x: position.x - Self.tip.x, y: position.y - Self.orbSide + Self.tip.y))
  }

  private func tick() {
    ticks += 1
    let time = now
    if ticks % 12 == 0 { follow() }
    if !queue.isEmpty, flight == nil, time >= nextMark { reveal(queue.removeFirst(), at: time) }
    // Drawings go by themselves once the answer is long over.
    if activity == SkyActivity(), queue.isEmpty, !model.marks.isEmpty {
      if expiry == nil { expiry = time + Self.linger }
      if let expiry, time > expiry { return clear() }
    } else {
      expiry = nil
    }
    if let flying = flight, let spot {
      let t = (time - flying.start) / 0.55
      position = SkyMap.flight(from: flying.from, to: spot, t: t)
      if t >= 1 {
        flight = nil
        refresh()
      }
    } else if let spot, !activity.listening {
      position = spot
    } else {
      let target = beside(NSEvent.mouseLocation)
      if still { position = target } else if let at = position {
        position = CGPoint(x: at.x + (target.x - at.x) * 0.22, y: at.y + (target.y - at.y) * 0.22)
      }
    }
    move()
  }

  private func reveal(_ mark: SkyMark, at time: TimeInterval) {
    guard let place else { return }
    count += 1
    model.marks.append(.init(id: count, mark: mark, at: Date()))
    nextMark = time + 0.9
    if canvas == nil {
      let panel = Self.overlay(NSHostingView(rootView: SkyMarksHost(model: model)))
      canvas = panel
      cover()
      panel.orderFrontRegardless()
    }
    orb?.orderFrontRegardless()
    spot = SkyMap.screen(SkyMap.tip(mark, in: place.frame.size), window: place.frame, primaryHeight: primaryHeight)
    if !still, let position { flight = (position, time) } else { position = spot }
    refresh()
  }

  private func cover() {
    guard let place else { return }
    canvas?.setFrame(SkyMap.appKit(place.frame, primaryHeight: primaryHeight), display: true)
  }

  /// Stays with the window. Drawings are about what was in it, so they go when it is resized or closed, and hide
  /// while another app is in front.
  private func follow() {
    guard let canvas, var place else { return }
    let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], place.window) as? [[CFString: Any]])?.first
    guard let bounds = info?[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
      abs(frame.width - place.frame.width) < 4, abs(frame.height - place.frame.height) < 4
    else { return clear() }
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let seen = info?[kCGWindowIsOnscreen] as? Bool == true && (front == place.pid || front == getpid())
    canvas.alphaValue = seen ? 1 : 0
    if frame.origin != place.frame.origin {
      if let spot {
        self.spot = CGPoint(x: spot.x + frame.minX - place.frame.minX, y: spot.y - (frame.minY - place.frame.minY))
      }
      place.frame = frame
      self.place = place
      cover()
    }
  }
}

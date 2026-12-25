import AppKit
import Combine
import SwiftUI

/// Movement made to look like sound. Nothing is listened to: hearing the Mac's real sound would
/// need permission to record it, and would cost something all the time.
enum SoundShape {
  /// Steps in one loop. The last leads back into the first.
  static let steps = 24

  /// The same for the same place every time, 0 to 1.
  static func noise(_ a: Int, _ b: Int) -> Double {
    let value = sin(Double(a) * 127.1 + Double(b) * 311.7) * 43758.5453
    return value - value.rounded(.down)
  }

  /// How loud it seems at a step: a beat every fourth, falling away between.
  static func beat(_ step: Int) -> Double { [1, 0.55, 0.78, 0.45][((step % 4) + 4) % 4] }

  /// A bar's height at a step, from 0 to 1. The middle ones reach higher.
  static func bar(_ index: Int, of count: Int, step: Int) -> Double {
    let middle = 1 - abs(Double(index) - Double(count - 1) / 2) / Double(count) * 0.8
    let step = step % steps
    return min(1, max(0.16, middle * beat(step) * (0.4 + 0.85 * noise(index, step))))
  }

  /// The crest of the glow across the width, 0 to 1, as hills that drift and jump with the beat.
  static func hill(_ x: Double, step: Int) -> Double {
    let step = step % steps
    let turn = Double(step) / Double(steps) * 2 * .pi
    // Whole numbers of turns, so the loop has no seam.
    let left = 0.5 + 0.5 * sin(turn + 0.6), right = 0.5 + 0.5 * sin(turn * 2 + 2.4)
    func bump(_ at: Double, _ width: Double) -> Double { exp(-pow((x - at) / width, 2)) }
    let height =
      bump(0.24 + 0.08 * sin(turn), 0.17) * (0.35 + 0.3 * left)
      + bump(0.55 + 0.1 * sin(turn + 1.9), 0.2) * (0.62 + 0.26 * noise(7, step) * beat(step))
      + bump(0.84 + 0.05 * sin(turn * 2), 0.15) * (0.3 + 0.3 * right)
    return min(1, 0.2 + height * 0.85)
  }
}

/// A view that moves only while it can be seen: not when its window is hidden or covered, the
/// screen is locked, or the Mac asks for less motion.
class MotionView: NSView {
  var playing = false { didSet { if playing != oldValue { refresh() } } }
  private var watching: Set<AnyCancellable> = []
  private(set) var moving = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layerContentsRedrawPolicy = .never
  }
  required init?(coder: NSCoder) { nil }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    watching = []
    guard let window else { return refresh() }
    NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }.store(in: &watching)
    ScreenLock.shared.$locked.removeDuplicates().receive(on: DispatchQueue.main)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }.store(in: &watching)
    NSWorkspace.shared.notificationCenter
      .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification).receive(on: DispatchQueue.main)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }.store(in: &watching)
    refresh()
  }

  private var seen: Bool {
    guard let window else { return false }
    return window.occlusionState.contains(.visible) && !ScreenLock.shared.locked
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  func refresh() {
    let next = playing && seen
    moving = next
    pose()
    next ? start() : stop()
  }

  /// Sets how it looks when still.
  func pose() {}
  func start() {}
  func stop() {}

  /// Core Animation runs these in the window server, so the app itself does nothing.
  static func loop(_ key: String, _ values: [Any], seconds: Double, rate: Float) -> CAKeyframeAnimation {
    let animation = CAKeyframeAnimation(keyPath: key)
    animation.values = values + [values[0]]
    animation.duration = seconds
    animation.repeatCount = .infinity
    animation.isRemovedOnCompletion = false
    animation.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: rate, preferred: rate)
    return animation
  }

  func quietly(_ change: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    change()
    CATransaction.commit()
  }
}

final class BarsView: MotionView {
  static let count = 6
  private let bars = (0..<count).map { _ in CALayer() }
  var color = NSColor.white { didSet { if color != oldValue { paint() } } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    bars.forEach { layer?.addSublayer($0) }
    paint()
  }
  required init?(coder: NSCoder) { nil }

  private func paint() { quietly { bars.forEach { $0.backgroundColor = color.cgColor } } }

  override func layout() {
    super.layout()
    pose()
  }

  override func pose() {
    quietly {
      let slot = bounds.width / CGFloat(Self.count)
      let width = slot * 0.56
      for (index, bar) in bars.enumerated() {
        bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        bar.cornerRadius = width / 2
        bar.position = CGPoint(x: slot * (CGFloat(index) + 0.5), y: bounds.midY)
        // Paused, a row of dots.
        let height = playing ? SoundShape.bar(index, of: Self.count, step: 2) : width / max(1, bounds.height)
        bar.transform = CATransform3DMakeScale(1, height, 1)
      }
    }
  }

  override func start() {
    guard bars[0].animation(forKey: "sound") == nil else { return }
    for (index, bar) in bars.enumerated() {
      let heights = (0..<SoundShape.steps).map { SoundShape.bar(index, of: Self.count, step: $0) }
      bar.add(Self.loop("transform.scale.y", heights, seconds: 4.2, rate: 15), forKey: "sound")
    }
  }

  override func stop() { bars.forEach { $0.removeAnimation(forKey: "sound") } }
}

/// The artwork's colour rising and falling along the bottom edge.
final class GlowView: MotionView {
  private let gradient = CAGradientLayer()
  private let mask = CALayer()
  /// A faint one behind and a full one in front, which softens the crest.
  private let hills = [CAShapeLayer(), CAShapeLayer(), CAShapeLayer()]
  private static let reach: [CGFloat] = [1, 0.9, 0.78]
  var tint = PlayerTint() { didSet { if tint != oldValue { paint() } } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    for (hill, opacity) in zip(hills, [Float(0.3), 0.45, 0.85]) {
      hill.fillColor = NSColor.black.cgColor
      hill.opacity = opacity
      mask.addSublayer(hill)
    }
    gradient.mask = mask
    // Up is up.
    gradient.startPoint = CGPoint(x: 0.5, y: 0)
    gradient.endPoint = CGPoint(x: 0.5, y: 1)
    layer?.addSublayer(gradient)
    paint()
  }
  required init?(coder: NSCoder) { nil }

  private func paint() {
    quietly {
      gradient.colors = [
        tint.lighter(0.35).withAlphaComponent(0.95).cgColor, tint.nsColor.withAlphaComponent(0.78).cgColor,
        tint.lighter(0.1).withAlphaComponent(0.42).cgColor,
      ]
      gradient.locations = [0, 0.45, 1]
    }
  }

  override func layout() {
    super.layout()
    guard gradient.frame != bounds else { return }
    stop()
    refresh()
  }

  static func path(_ size: CGSize, step: Int, reach: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let count = 24
    func point(_ index: Int) -> CGPoint {
      let x = CGFloat(index) / CGFloat(count)
      return CGPoint(x: x * size.width, y: size.height * reach * SoundShape.hill(x, step: step))
    }
    path.move(to: .zero)
    path.addLine(to: point(0))
    for index in 0..<count {
      let here = point(index), next = point(index + 1)
      path.addQuadCurve(to: CGPoint(x: (here.x + next.x) / 2, y: (here.y + next.y) / 2), control: here)
    }
    path.addLine(to: point(count))
    path.addLine(to: CGPoint(x: size.width, y: 0))
    path.closeSubpath()
    return path
  }

  override func pose() {
    quietly {
      gradient.frame = bounds
      mask.frame = gradient.bounds
      for (hill, reach) in zip(hills, Self.reach) {
        hill.frame = mask.bounds
        // It sinks when the sound stops.
        hill.path = Self.path(bounds.size, step: 2, reach: playing ? reach : reach * 0.4)
      }
    }
  }

  override func start() {
    guard bounds.width > 0, hills[0].animation(forKey: "sound") == nil else { return }
    for (hill, reach) in zip(hills, Self.reach) {
      let paths = (0..<SoundShape.steps).map { Self.path(bounds.size, step: $0, reach: reach) }
      let animation = Self.loop("path", paths, seconds: 9, rate: 30)
      animation.calculationMode = .linear
      hill.add(animation, forKey: "sound")
    }
  }

  override func stop() { hills.forEach { $0.removeAnimation(forKey: "sound") } }
}

struct PlayerBars: NSViewRepresentable {
  var playing: Bool
  var color = NSColor.white

  func makeNSView(context: Context) -> BarsView {
    let view = BarsView()
    view.setAccessibilityElement(false)
    return view
  }
  func updateNSView(_ view: BarsView, context: Context) {
    view.color = color
    view.playing = playing
  }
}

struct PlayerGlow: NSViewRepresentable {
  var playing: Bool
  var tint: PlayerTint

  func makeNSView(context: Context) -> GlowView {
    let view = GlowView()
    view.setAccessibilityElement(false)
    return view
  }
  func updateNSView(_ view: GlowView, context: Context) {
    view.tint = tint
    view.playing = playing
  }
}

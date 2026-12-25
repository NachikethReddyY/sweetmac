import SwiftUI

/// A small pixel character for an agent. Claude Code's is the creature from its terminal welcome,
/// Codex's is its original companion, and OpenCode has its mark. See Licenses/agent-logos.txt.
struct AgentSprite {
  enum Pose: CaseIterable { case stand, left, right, cheer, blink }

  let columns: Int
  let rows: Int
  /// How big one pixel of the art is, in points.
  let unit: CGFloat
  /// How many of its pixels it moves in one step.
  let stride: Int
  let colors: [Character: UInt32]
  /// Rows of pixels, top first, looking to the right. A dot is clear.
  let poses: [Pose: [String]]
  private let forward: [Pose: CGImage]
  private let backward: [Pose: CGImage]

  init(unit: CGFloat, stride: Int, colors: [Character: UInt32], stand: [String], changes: [Pose: [Int: String]]) {
    columns = stand[0].count
    rows = stand.count
    self.unit = unit
    self.stride = stride
    self.colors = colors
    let poses = Dictionary(uniqueKeysWithValues: Pose.allCases.map { pose in
      (pose, stand.indices.map { changes[pose]?[$0] ?? stand[$0] })
    })
    self.poses = poses
    forward = poses.compactMapValues { Self.draw($0, colors: colors, flipped: false) }
    backward = poses.compactMapValues { Self.draw($0, colors: colors, flipped: true) }
  }

  static func of(_ mark: AgentLogo.Mark) -> AgentSprite {
    switch mark {
    case .claude: claude
    case .codex: codex
    case .openCode: openCode
    }
  }

  private static let claude = AgentSprite(
    unit: 1.5, stride: 1, colors: ["o": 0xD97757, "x": 0x000000],
    stand: [
      "..oooooooooooo..",
      "..oooooooooooo..",
      "..oooxooooooxo..",
      "..oooxooooooxo..",
      "oooooooooooooooo",
      "oooooooooooooooo",
      "..oooooooooooo..",
      "..oooooooooooo..",
      "...o.o....o.o...",
      "...o.o....o.o...",
    ],
    changes: [
      .left: [9: ".....o......o..."],
      .right: [9: "...o......o....."],
      .cheer: [2: "ooooxooooooxoooo", 3: "ooooxooooooxoooo", 4: "..oooooooooooo..", 5: "..oooooooooooo.."],
      .blink: [2: "..oooooooooooo.."],
    ])

  private static let codex = AgentSprite(
    unit: 1, stride: 2,
    colors: ["l": 0x7AA2FF, "b": 0x5580F8, "d": 0x3A5CD8, "s": 0x1F2563, "c": 0x84F2FF, "w": 0xFFFFFF],
    stand: [
      ".....llll.lll.....",
      "...llllllllllll...",
      "..llllllllllllll..",
      ".llllllllllllllll.",
      "lllllssssssssssll.",
      "llllssssssssssssll",
      "llllsscsssssssssll",
      "bbbbssscssssssssbb",
      "bbbbsscsssscccssbb",
      ".bbbssssssssssssbb",
      ".bbbbssssssssssbbb",
      "..bbbbbbbbbbbbbbb.",
      "...ddddddddddddd..",
      "....bbbbbbbbbbb...",
      "..bdbbwbbbbbbbdb..",
      "..bdbbbwbwwbbbdb..",
      "..bdbbwbbbbbbbdb..",
      ".....bbbbbbbbb....",
      ".....ddd..bbb.....",
      ".....ddd..bbb.....",
    ],
    changes: [
      .left: [18: "....ddd...bbb.....", 19: "..........bbb....."],
      .right: [18: ".....ddd...bbb....", 19: ".....ddd.........."],
      .cheer: [
        11: "b.bbbbbbbbbbbbbb.b", 12: "bb.dddddddddddd.bb", 13: "bbbbbbbbbbbbbbbbbb", 14: "..bbbbwbbbbbbbbb..",
        15: "....bbbwbwwbbbb...", 16: "....bbwbbbbbbbb...",
      ],
      .blink: [6: "llllssssssssssssll", 7: "bbbbscsscsscsscsbb", 8: "bbbbssccssssccssbb"],
    ])

  private static let openCode = AgentSprite(
    unit: 2, stride: 1, colors: ["o": 0xF1ECEC],
    stand: ["oooooooo", "oooooooo"] + Array(repeating: "oo....oo", count: 6) + ["oooooooo", "oooooooo"],
    changes: [:])

  /// One image pixel for each pixel of the art, to be enlarged without smoothing.
  func image(_ pose: Pose, flipped: Bool = false) -> CGImage? {
    flipped ? backward[pose] : forward[pose]
  }

  private static func draw(_ grid: [String], colors: [Character: UInt32], flipped: Bool) -> CGImage? {
    let columns = grid[0].count
    var bytes: [UInt8] = []
    for row in grid {
      for pixel in flipped ? String(row.reversed()) : row {
        let color = colors[pixel]
        bytes += [16, 8, 0].map { UInt8((color ?? 0) >> $0 & 0xFF) } + [color == nil ? 0 : 255]
      }
    }
    guard let data = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { return nil }
    return CGImage(
      width: columns, height: grid.count, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4, space: space,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil,
      shouldInterpolate: false, intent: .defaultIntent)
  }
}

/// One frame of the dance, measured in the character's own pixels.
struct DanceStep: Equatable {
  var x: Int
  /// How far off the ground.
  var y = 0
  var pose = AgentSprite.Pose.stand
  var flipped = false

  static let perSecond = 7.0

  /// Across to the right, a cheer, back to the left and a blink, ready to start again.
  static func pacing(room: Int, stride: Int) -> [DanceStep] {
    let room = max(0, room)
    var there = Array(Swift.stride(from: 0, to: room, by: max(1, stride)))
    there.append(room)
    func walk(_ places: [Int], flipped: Bool) -> [DanceStep] {
      places.enumerated().map { index, x in
        // A little hop halfway.
        DanceStep(
          x: x, y: index == places.count / 2 ? 2 : 0, pose: index.isMultiple(of: 2) ? .left : .right, flipped: flipped)
      }
    }
    return walk(there, flipped: false) + cheer(at: room)
      + walk(there.reversed(), flipped: true)
      + [.stand, .blink, .stand, .stand].map { DanceStep(x: 0, pose: $0, flipped: true) }
  }

  static func cheer(at x: Int) -> [DanceStep] {
    [false, true, false, true, false].map { DanceStep(x: x, y: $0 ? 2 : 0, pose: $0 ? .cheer : .stand) }
  }
}

/// The character standing still, pacing about its space, or hopping because it is done.
struct AgentCharacter: View {
  enum Act { case still, pacing, cheering }

  /// The space it paces in beside the notch.
  static let stage = CGSize(width: 42, height: 24)

  let mark: AgentLogo.Mark
  var act = Act.still
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let sprite = AgentSprite.of(mark)
    Stage(mark: mark, act: reduceMotion ? .still : act)
      .frame(
        width: act == .pacing ? Self.stage.width : CGFloat(sprite.columns) * sprite.unit,
        height: act == .still ? CGFloat(sprite.rows) * sprite.unit : Self.stage.height)
  }

  private struct Stage: NSViewRepresentable {
    let mark: AgentLogo.Mark
    let act: Act

    func makeNSView(context: Context) -> AgentStageView { AgentStageView() }
    func updateNSView(_ view: AgentStageView, context: Context) { view.show(mark, act) }
  }
}

/// Hands the whole dance to Core Animation once, so nothing in Sweetmac runs while it plays.
final class AgentStageView: NSView {
  private struct Scene: Equatable {
    var mark: AgentLogo.Mark
    var act: AgentCharacter.Act
    var size: CGSize
    var scale: CGFloat
    var awake: Bool
  }
  private let sprite = CALayer()
  private var mark = AgentLogo.Mark.claude
  private var act = AgentCharacter.Act.still
  private var asleep = false
  private var scene: Scene?
  /// A cheer isn't repeated just because the window was covered for a moment.
  private var cheered = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    sprite.magnificationFilter = .nearest
    sprite.anchorPoint = .zero
    layer?.addSublayer(sprite)
    let workspace = NSWorkspace.shared.notificationCenter
    workspace.addObserver(self, selector: #selector(slept), name: NSWorkspace.screensDidSleepNotification, object: nil)
    workspace.addObserver(self, selector: #selector(woke), name: NSWorkspace.screensDidWakeNotification, object: nil)
  }

  required init?(coder: NSCoder) { nil }

  /// Whether it is moving.
  var dancing: Bool { sprite.animation(forKey: "dance") != nil }

  func show(_ mark: AgentLogo.Mark, _ act: AgentCharacter.Act) {
    self.mark = mark
    self.act = act
    refresh()
  }

  // Clicks belong to the notch.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    refresh()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    refresh()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    if let window {
      NotificationCenter.default.addObserver(
        self, selector: #selector(refresh), name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }
    refresh()
  }

  @objc private func slept() {
    asleep = true
    refresh()
  }

  @objc private func woke() {
    asleep = false
    refresh()
  }

  @objc private func refresh() {
    let awake = !asleep && window?.occlusionState.contains(.visible) == true
    let new = Scene(mark: mark, act: act, size: bounds.size, scale: window?.backingScaleFactor ?? 2, awake: awake)
    guard new != scene else { return }
    if new.act != scene?.act || new.mark != scene?.mark { cheered = false }
    scene = new
    let art = AgentSprite.of(mark)
    // Whole pixels of the screen, whatever its scale.
    let unit = max(1, (art.unit * new.scale).rounded(.down)) / new.scale
    let snap = { (value: CGFloat) in (value * new.scale).rounded(.down) / new.scale }
    let ground = snap((bounds.height - CGFloat(art.rows) * unit) / 2)
    let spare = bounds.width - CGFloat(art.columns) * unit
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    sprite.removeAnimation(forKey: "dance")
    sprite.bounds.size = CGSize(width: CGFloat(art.columns) * unit, height: CGFloat(art.rows) * unit)
    sprite.contents = art.image(.stand)
    sprite.position = CGPoint(x: snap(spare / 2), y: ground)
    guard awake, act == .pacing || act == .cheering && !cheered else { return }
    cheered = act == .cheering

    let pacing = act == .pacing
    let steps = pacing ? DanceStep.pacing(room: Int(spare / unit), stride: art.stride) : DanceStep.cheer(at: 0)
    let start = pacing ? 0 : sprite.position.x
    let pictures = CAKeyframeAnimation(keyPath: "contents")
    pictures.values = steps.compactMap { art.image($0.pose, flipped: $0.flipped) }
    let places = CAKeyframeAnimation(keyPath: "position")
    places.values = steps.map { NSPoint(x: start + CGFloat($0.x) * unit, y: ground + CGFloat($0.y) * unit) }
    let duration = Double(steps.count) / DanceStep.perSecond
    for part in [pictures, places] {
      part.calculationMode = .discrete
      part.keyTimes = (0...steps.count).map { NSNumber(value: Double($0) / Double(steps.count)) }
      part.duration = duration
    }
    let dance = CAAnimationGroup()
    dance.animations = [pictures, places]
    dance.duration = duration
    dance.repeatCount = pacing ? .infinity : 3
    // There is nothing new to draw between steps, even on a 120 Hz screen.
    dance.preferredFrameRateRange = CAFrameRateRange(minimum: 7, maximum: 15, preferred: 7)
    sprite.add(dance, forKey: "dance")
  }
}

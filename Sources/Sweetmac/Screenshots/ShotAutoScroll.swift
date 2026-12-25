import CoreGraphics
import Foundation

/// How quickly auto scroll moves down the page.
enum ShotScrollPace: String, CaseIterable, Identifiable {
  case automatic = "Automatic"
  case slow = "Slow"
  case normal = "Normal"
  case fast = "Fast"
  var id: String { rawValue }

  /// Share of the moving area to scroll at a time. The rest overlaps, so frames can be joined.
  var share: Double {
    switch self {
    case .automatic: return 0.5
    case .slow: return 0.35
    case .normal: return 0.55
    case .fast: return 0.75
    }
  }
  /// How long the picture must hold still before it is used.
  var quiet: TimeInterval {
    switch self {
    case .automatic: return 0.15
    case .slow: return 0.5
    case .normal: return 0.2
    case .fast: return 0.08
    }
  }
  /// Points sent at a time.
  var glide: Int {
    switch self {
    case .automatic, .normal: return 30
    case .slow: return 12
    case .fast: return 60
    }
  }
}

/// Why auto scroll must let go of the page.
enum ShotScrollInterruption: Equatable {
  case stopped, scrolled, clicked, typed, pointerLeft, appChanged, covered, turnedOff
}

/// The screen as auto scroll sees it. Tests draw a page in memory instead.
@MainActor protocol ShotScrollStage: AnyObject {
  /// Seconds on any steady clock.
  var now: TimeInterval { get }
  /// Pixels per point.
  var scale: CGFloat { get }
  func frame() async throws -> CGImage
  /// Moves the page by this many points; positive goes down. Does nothing if something interrupts.
  func scroll(by points: Int)
  func interruption() -> ShotScrollInterruption?
  func wait(_ seconds: TimeInterval) async
}

/// Keeps image comparison off the main thread.
actor ShotScrollEngine {
  private var stitcher = ShotScrollStitcher()
  private var outputLimit = Int.max
  struct Result {
    let update: ShotScrollStitcher.Update
    let rows: Int
    let body: Int
    let repaired: Int
  }

  func add(_ image: CGImage, expected: Int? = nil) -> Result {
    let update = autoreleasepool { stitcher.add(image, expected: expected) }
    return Result(
      update: update, rows: stitcher.rows, body: stitcher.bodyRows, repaired: stitcher.repaired)
  }
  func look(_ image: CGImage) -> ShotScrollLook { ShotScrollLook(image) }
  func reset() {
    stitcher = ShotScrollStitcher()
    outputLimit = .max
  }
  func limitOutput(to rows: Int) { outputLimit = rows }
  func image() -> CGImage? { stitcher.image(limit: outputLimit) }
}

/// A small gray copy of a frame, enough to tell whether the picture is still changing.
struct ShotScrollLook: Sendable {
  private let cells: [UInt8]
  let hasFlatBlock: Bool

  init(_ image: CGImage) {
    let columns = min(48, max(1, image.width))
    let rows = max(1, min(256, image.height / 8))
    var cells = [UInt8](repeating: 0, count: columns * rows)
    cells.withUnsafeMutableBytes { bytes in
      guard
        let context = CGContext(
          data: bytes.baseAddress, width: columns, height: rows, bitsPerComponent: 8,
          bytesPerRow: columns, space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return }
      context.interpolationQuality = .medium
      context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
    }
    self.cells = cells
    // A large blank band can be an image placeholder. Wait a little longer before it scrolls out.
    var flat = 0
    var longest = 0
    for start in stride(from: 0, to: cells.count, by: columns) {
      let row = cells[start..<start + columns]
      if Int(row.max() ?? 0) - Int(row.min() ?? 0) < 8 {
        flat += 1
        longest = max(longest, flat)
      } else {
        flat = 0
      }
    }
    hasFlatBlock = longest >= max(3, rows / 8)
  }

  /// Share of the picture that changed.
  func change(from other: Self) -> Double {
    guard cells.count == other.cells.count, !cells.isEmpty else { return 1 }
    var changed = 0
    for i in cells.indices where abs(Int(cells[i]) - Int(other.cells[i])) > 3 { changed += 1 }
    return Double(changed) / Double(cells.count)
  }
  /// A blinking caret or a small spinner doesn't count.
  func differs(from other: Self) -> Bool { change(from: other) > 0.01 }
}

/// Scrolls an area step by step and adds each settled frame to the stitcher.
@MainActor final class ShotAutoScroll {
  enum Outcome: Equatable {
    /// The page stopped moving.
    case end
    case limit
    /// Nothing ever moved.
    case cannotScroll
    /// The frames no longer overlap.
    case lost
    case paused(ShotScrollInterruption)
    case failed
  }

  private let stage: ShotScrollStage
  private let engine: ShotScrollEngine
  private var share = 0.5
  private var quiet = 0.15
  /// Pixels the page moves for each point sent. Some apps scale scrolling.
  private var ratio: Double
  private var direction = 1
  private var busyPicture = false
  private(set) var steps = 0

  /// How long to wait at the bottom for more of the page to load.
  static let patience: TimeInterval = 2

  init(stage: ShotScrollStage, engine: ShotScrollEngine) {
    self.stage = stage
    self.engine = engine
    ratio = Double(stage.scale)
  }

  /// Runs until something stops it. It can be run again to go on from where it paused.
  /// `pace` is read before every step, so it can change on the way.
  func run(
    fromTop: Bool = false, limitRows: Int = .max, pace: () -> ShotScrollPace,
    seekingTop: (Bool) -> Void = { _ in }, progress: (ShotScrollEngine.Result) -> Void
  ) async -> Outcome {
    share = pace().share
    quiet = pace().quiet
    do {
      if fromTop {
        seekingTop(true)
        try await seekTop(pace().glide)
        seekingTop(false)
        await engine.reset()
      }
      let outcome = try await descend(limitRows, pace, progress)
      if outcome == .limit { await engine.limitOutput(to: limitRows) }
      return outcome
    } catch let Halt.interrupted(why) {
      return .paused(why)
    } catch {
      return .failed
    }
  }

  private enum Halt: Error { case interrupted(ShotScrollInterruption) }

  private func check() throws {
    if Task.isCancelled { throw Halt.interrupted(.stopped) }
    if let why = stage.interruption() { throw Halt.interrupted(why) }
  }

  private func descend(
    _ limitRows: Int, _ pace: () -> ShotScrollPace, _ progress: (ShotScrollEngine.Result) -> Void
  ) async throws -> Outcome {
    let first = try await settle(after: nil)
    let height = first.image.height
    var look = first.look
    var result = await engine.add(first.image)
    progress(result)
    if result.update == .lost { return .lost }
    if result.update == .full { return .limit }
    var pending = 0.0  // Points sent since the last frame that fitted.
    var stuckSince: TimeInterval?
    var misses = 0
    var setting = pace()

    while true {
      try check()
      if result.rows >= limitRows { return .limit }
      if pace() != setting {
        setting = pace()
        share = setting.share
        quiet = setting.quiet
      }
      // The moving part can look small on a sparse frame, so never trust less than a third.
      let body = Double(max(result.body, height / 3))
      let pixels = min(body * share, Double(limitRows - result.rows))
      let points = max(1, Int(pixels / ratio))
      let step = misses == 0 ? points : -max(1, Int(pending / 2))
      try await scroll(step, setting.glide)
      steps += 1
      pending += Double(step)
      let settled = try await settle(after: look)
      look = settled.look
      result = await engine.add(settled.image, expected: Int((pending * ratio).rounded()))
      progress(result)

      switch result.update {
      case .moved(let rows) where rows > 0:
        if misses == 0, pending > 0 {
          // The last stretch of a page is short, so come down slowly and go up at once.
          let seen = min(max(Double(rows) / pending, ratio / 4), ratio * 4)
          ratio = seen > ratio ? seen : (seen + ratio * 3) / 4
        }
        adapt(setting, late: result.repaired > 0)
        pending = 0
        misses = 0
        stuckSince = nil
      case .moved, .unchanged, .started:
        if case .moved = result.update, result.rows <= height, direction == 1, misses == 0 {
          // Something on this Mac turns scrolling around.
          direction = -1
          pending = 0
          continue
        }
        pending = 0
        if misses > 0 {
          misses = 0
          continue
        }
        // Either the end, or a page that loads more when it gets there.
        let since = stuckSince ?? stage.now
        stuckSince = since
        if stage.now - since >= Self.patience {
          return result.rows > height ? .end : .cannotScroll
        }
        try await rest(0.35)
      case .lost:
        // Go back until the frames overlap again, then on in smaller steps.
        misses += 1
        share = max(share * 0.6, 0.15)
        if misses > 4 || pending < 2 { return .lost }
      case .full:
        return .limit
      }
    }
  }

  /// Automatic speeds up while the page keeps up, and waits longer once something loads late.
  private func adapt(_ pace: ShotScrollPace, late: Bool) {
    guard pace == .automatic else { return }
    if late {
      quiet = min(quiet * 2, 0.8)
      share = max(share - 0.1, 0.35)
    } else {
      quiet = max(quiet * 0.9, 0.08)
      share = min(share + 0.05, 0.75)
    }
  }

  /// Small moves let anything the person does stop the scroll halfway.
  private func scroll(_ points: Int, _ glide: Int) async throws {
    var left = abs(points)
    let sign = (points < 0 ? -1 : 1) * direction
    while left > 0 {
      try check()
      let part = min(left, glide)
      stage.scroll(by: part * sign)
      left -= part
      await stage.wait(0.008)
    }
    try check()
  }

  private func rest(_ seconds: TimeInterval) async throws {
    let until = stage.now + seconds
    while stage.now < until {
      try check()
      await stage.wait(0.03)
    }
  }

  /// Waits for the page to react, then for its picture to hold still.
  private func settle(after before: ShotScrollLook?) async throws
    -> (image: CGImage, look: ShotScrollLook)
  {
    let start = stage.now
    var last: ShotScrollLook?
    var changedAt = start
    var reacted = before == nil
    var failures = 0
    while true {
      try check()
      let image: CGImage
      do { image = try await stage.frame() } catch {
        failures += 1
        if failures == 5 { throw error }
        await stage.wait(0.15)
        continue
      }
      let look = await engine.look(image)
      if let before, !reacted { reacted = look.differs(from: before) }
      if last.map(look.differs) ?? true { changedAt = stage.now }
      let waited = stage.now - start
      let minimumWait = look.hasFlatBlock ? 0.5 : 0.0
      if stage.now - changedAt >= quiet, last != nil,
        waited >= minimumWait, reacted || waited >= 0.3
      {
        busyPicture = false
        return (image, look)
      }
      // A video never holds still. Wait less once that is clear.
      if waited >= (busyPicture ? 0.4 : 1.5) + quiet {
        busyPicture = true
        return (image, look)
      }
      last = look
      await stage.wait(0.03)
    }
  }

  /// Goes up in large moves; nothing is kept, so frames need not overlap.
  private func seekTop(_ glide: Int) async throws {
    var look = try await settle(after: nil).look
    var still = 0
    for _ in 0..<150 {
      let height = Double(try await stage.frame().height)
      try await scroll(-max(1, Int(height * 2 / ratio)), max(glide, 120))
      let next = try await settle(after: look).look
      // A small moving picture at the top of the page still counts as standing still.
      still = next.change(from: look) < 0.2 ? still + 1 : 0
      look = next
      if still == 2 { return }
    }
  }
}

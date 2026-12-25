import CoreGraphics
import Foundation

/// Joins successive captures of one fixed screen region into a tall image.
///
/// Each frame is aligned with the last recognised one by comparing vertical detail. Fixed headers,
/// footers, sidebars and scroll bars are ignored. Only downward progress adds pixels, so scrolling
/// back up never duplicates content. Not thread-safe; use it from one place at a time.
final class ShotScrollStitcher {
  enum Update: Equatable {
    case started, unchanged
    /// The view moved this many pixels; negative is towards the top.
    case moved(Int)
    /// No reliable overlap. The previous position is kept, so scrolling back recovers.
    case lost
    /// Appending would exceed the size limit.
    case full
  }

  private struct Frame {
    let pixels: [UInt8]
    /// Mean brightness (0...1020) of each column band, row by row.
    let bands: [Int32]
    /// Change of each band from the row above.
    let edges: [Int32]
  }

  private let maxRows: Int
  private let maxPixels: Int
  private var width = 0
  private var height = 0
  private var bandCount = 0
  private var space: CGColorSpace?
  private var anchor: Frame?
  private var position = 0
  private var furthest = 0
  private var rest: Int?
  /// `Data` can be handed to the finished image without copying it, which matters at 240 MB.
  private var canvas = Data()
  private var canvasBands: [Int32] = []

  private static let noise: Int32 = 12
  private static let cap: Int32 = 128

  init(maxRows: Int = 30_000, maxPixels: Int = 60_000_000) {
    self.maxRows = maxRows
    self.maxPixels = maxPixels
  }

  /// Height in pixels captured so far.
  var rows: Int { width == 0 ? 0 : canvas.count / (width * 4) }
  /// Rows between any fixed bars, as seen the last time the view moved.
  private(set) var bodyRows = 0
  /// Rows of the last frame that replaced different ones already captured, such as a late picture.
  private(set) var repaired = 0

  /// Auto scroll passes the movement it asked for in `expected`. That settles which of several equal
  /// rows is the right one, and lets content that finished loading replace its placeholder.
  func add(_ image: CGImage, expected: Int? = nil) -> Update {
    repaired = 0
    guard let previous = anchor else {
      width = image.width
      height = image.height
      bandCount = max(1, min(64, width / 4))
      space = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        ?? CGColorSpace(name: CGColorSpace.sRGB)
      guard let frame = read(image) else { return .lost }
      anchor = frame
      canvas = Data(frame.pixels)
      bodyRows = height
      canvasBands = frame.bands
      return .started
    }
    guard image.width == width, image.height == height, let frame = read(image) else {
      return .lost
    }
    guard frame.pixels != previous.pixels else { return settle() }
    let active = movingBands(frame, previous)
    guard !active.isEmpty else { return settle() }

    // Allow a few changed bands, such as a scroll bar beside a fixed header.
    var body = movingRows(frame, previous, active, tolerance: active.count / 8)
    if body.count < 16 { body = movingRows(frame, previous, active, tolerance: 0) }
    guard body.count >= 16 else { return settle() }
    var found = align(frame, previous, body, active, expected: expected)
    if found == nil, let expected {
      // A picture that loaded since the last frame can outweigh the text around it.
      found = matchingRows(frame, previous, body, active, near: expected)
        ?? (mostlyStill(frame, previous) ? 0 : nil)
    }
    guard let shift = found else { return .lost }
    guard shift != 0 else {
      if expected != nil, position == furthest {
        append(frame, at: position, body: body, active, refresh: true)
        anchor = frame
      }
      return settle()
    }
    bodyRows = body.count

    let next = position + shift
    if next > furthest {
      let total = next + height
      guard total <= maxRows, total * width <= maxPixels else { return .full }
      append(frame, at: next, body: body, active, refresh: expected != nil)
      furthest = next
      rest = nil
    }
    position = next
    anchor = frame
    return .moved(shift)
  }

  func image(limit: Int = .max) -> CGImage? {
    guard width > 0, let space else { return nil }
    let count = min(trimmedRows(), limit)
    guard count > 0 else { return nil }
    let data = canvas.prefix(count * width * 4)
    guard let provider = CGDataProvider(data: data as CFData) else { return nil }
    return CGImage(
      width: width, height: count, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
      space: space, bitmapInfo: Self.format, provider: provider, decode: nil,
      shouldInterpolate: true, intent: .defaultIntent)
  }

  private func settle() -> Update {
    rest = max(rest ?? position, position)
    return .unchanged
  }

  /// Elastic scrolling briefly shows blank space past the end. Drop it once the view springs back.
  private func trimmedRows() -> Int {
    guard let rest, rest < furthest, furthest - rest <= height / 2 else { return rows }
    let end = rest + height
    for row in (end + 1)..<max(end + 1, rows) {
      for band in 0..<bandCount {
        let i = row * bandCount + band
        if abs(canvasBands[i] - canvasBands[i - bandCount]) > Self.noise { return rows }
      }
    }
    return end
  }

  // MARK: Reading

  private static let format = CGBitmapInfo(
    rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)

  private func read(_ image: CGImage) -> Frame? {
    guard let space, width > 0, height > 0 else { return nil }
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
      guard
        let context = CGContext(
          data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: space, bitmapInfo: Self.format.rawValue)
      else { return false }
      context.interpolationQuality = .none
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    var bands = [Int32](repeating: 0, count: height * bandCount)
    var edges = bands
    let width = width, height = height, count = bandCount
    pixels.withUnsafeBufferPointer { source in
      bands.withUnsafeMutableBufferPointer { bands in
        edges.withUnsafeMutableBufferPointer { edges in
          for y in 0..<height {
            for band in 0..<count {
              let from = band * width / count
              let to = (band + 1) * width / count
              var sum = 0
              var p = (y * width + from) * 4
              for _ in from..<to {
                sum &+= Int(source[p]) &+ 2 &* Int(source[p + 1]) &+ Int(source[p + 2])
                p &+= 4
              }
              let i = y * count + band
              bands[i] = Int32(sum / (to - from))
              if y > 0 { edges[i] = abs(bands[i] - bands[i - count]) }
            }
          }
        }
      }
    }
    return Frame(pixels: pixels, bands: bands, edges: edges)
  }

  // MARK: Alignment

  /// Bands whose content changed in place. Sidebars and empty margins drop out here.
  private func movingBands(_ a: Frame, _ b: Frame) -> [Int] {
    (0..<bandCount).filter { band in
      var mass = 0
      var cost = 0
      for i in stride(from: band, to: a.bands.count, by: bandCount) {
        let edge = max(a.edges[i], b.edges[i])
        if edge > Self.noise { mass += Int(min(edge, Self.cap)) }
        let change = abs(a.bands[i] - b.bands[i])
        if change > Self.noise { cost += Int(min(change, Self.cap)) }
      }
      return mass > 0 && cost * 50 > mass
    }
  }

  /// Rows that stay put at either end are fixed bars (or blank); neither helps alignment.
  private func movingRows(_ a: Frame, _ b: Frame, _ active: [Int], tolerance: Int) -> Range<Int> {
    func still(_ row: Int) -> Bool {
      var changed = 0
      for band in active {
        let i = row * bandCount + band
        if abs(a.bands[i] - b.bands[i]) > Self.noise { changed += 1 }
      }
      return changed <= tolerance
    }
    var top = 0
    while top < height, still(top) { top += 1 }
    var end = height
    while end > top, still(end - 1) { end -= 1 }
    return top..<end
  }

  private func align(
    _ frame: Frame, _ old: Frame, _ body: Range<Int>, _ active: [Int], expected: Int?
  ) -> Int? {
    let likely = expected ?? 0
    let detail = body.map { row in
      active.reduce(0) { sum, band in
        let edge = frame.edges[row * bandCount + band]
        return edge > Self.noise ? sum + Int(min(edge, Self.cap)) : sum
      }
    }
    let useful = body.filter { detail[$0 - body.lowerBound] > 0 }
    let totalMass = detail.reduce(0, +)
    guard useful.count >= 8 else { return nil }
    let step = max(1, useful.count / 96)
    let sample = stride(from: 0, to: useful.count, by: step).map { useful[$0] }
    let reach = body.count - max(16, body.count / 6)
    guard reach > 0 else { return nil }

    func score(_ shift: Int, _ rows: [Int], minRows: Int, minMass: Int) -> Double {
      var mass = 0
      var cost = 0
      var used = 0
      let count = bandCount
      frame.bands.withUnsafeBufferPointer { a in
        old.bands.withUnsafeBufferPointer { b in
          frame.edges.withUnsafeBufferPointer { ea in
            old.edges.withUnsafeBufferPointer { eb in
              for row in rows {
                let other = row + shift
                guard other >= body.lowerBound, other < body.upperBound else { continue }
                let before = mass
                for band in active {
                  let i = row &* count &+ band
                  let j = other &* count &+ band
                  let edge = max(ea[i], eb[j])
                  guard edge > Self.noise else { continue }
                  mass &+= Int(min(edge, Self.cap))
                  cost &+= Int(min(abs(a[i] - b[j]), Self.cap))
                }
                if mass != before { used += 1 }
              }
            }
          }
        }
      }
      guard used >= minRows, mass > minMass else { return -1 }
      return 1 - Double(cost) / Double(mass)
    }

    // Try every offset on a few detailed rows, then check the promising ones in full.
    let coarse = (-reach...reach).map { score($0, sample, minRows: 4, minMass: 0) }
    guard let peak = coarse.max(), peak > 0.5 else { return nil }
    let candidates = coarse.indices.filter { i in
      coarse[i] >= max(0.5, peak - 0.25)
        && (i == 0 || coarse[i] >= coarse[i - 1])
        && (i == coarse.count - 1 || coarse[i] >= coarse[i + 1])
    }.sorted {
      let a = Int(coarse[$0] * 50)
      let b = Int(coarse[$1] * 50)
      return a == b ? abs($0 - reach - likely) < abs($1 - reach - likely) : a > b
    }.prefix(24)
    let rows = Array(body)
    let scored = candidates.map { index in
      (shift: index - reach,
        score: score(index - reach, rows, minRows: 8, minMass: totalMass / 20))
    }
    guard let best = scored.map(\.score).max(), best >= 0.7 else { return nil }
    // Repeating patterns fit several offsets equally well. Take the movement asked for, or without one
    // the shortest. A perfect match is no tie: rows of a table may differ by a single digit.
    let margin = best > 0.9995 ? 0.0005 : 0.02
    return scored.filter { $0.score >= best - margin }
      .min { abs($0.shift - likely) < abs($1.shift - likely) }?.shift
  }

  /// Finds the movement from the rows that match exactly, ignoring any that changed meanwhile.
  private func matchingRows(
    _ frame: Frame, _ old: Frame, _ body: Range<Int>, _ active: [Int], near expected: Int
  ) -> Int? {
    var best: (shift: Int, share: Double)?
    for shift in (expected - 12)...(expected + 12) where shift != 0 {
      var detailed = 0
      var same = 0
      for row in body {
        let other = row + shift
        guard body.contains(other) else { continue }
        var mass = 0
        var cost = 0
        for band in active {
          let i = row * bandCount + band
          let j = other * bandCount + band
          let edge = max(frame.edges[i], old.edges[j])
          guard edge > Self.noise else { continue }
          mass += Int(min(edge, Self.cap))
          cost += Int(min(abs(frame.bands[i] - old.bands[j]), Self.cap))
        }
        guard mass > 0 else { continue }
        detailed += 1
        if cost * 20 < mass { same += 1 }
      }
      let share = Double(same) / Double(max(detailed, 1))
      if same >= 16, share >= 0.25, share > best?.share ?? 0 { best = (shift, share) }
    }
    return best?.shift
  }

  /// Whether most of the detail stayed where it was, so that only something on the page changed.
  private func mostlyStill(_ a: Frame, _ b: Frame) -> Bool {
    var detailed = 0
    var still = 0
    for row in 0..<height {
      var detail = false
      var same = true
      for i in (row * bandCount)..<((row + 1) * bandCount) {
        if b.edges[i] > Self.noise { detail = true }
        if abs(a.bands[i] - b.bands[i]) > Self.noise { same = false }
      }
      guard detail else { continue }
      detailed += 1
      if same { still += 1 }
    }
    return detailed > 0 && still * 5 >= detailed * 2
  }

  // MARK: Joining

  private func append(
    _ frame: Frame, at next: Int, body: Range<Int>, _ active: [Int], refresh: Bool = false
  ) {
    func mismatched(_ row: Int) -> Bool {
      let count = active.reduce(0) { count, band in
        let change = abs(
          canvasBands[row * bandCount + band] - frame.bands[(row - next) * bandCount + band])
        return change > Self.noise * 2 ? count + 1 : count
      }
      return count > active.count / 8
    }
    let highest = next + body.lowerBound
    let lowest = max(highest, furthest + body.upperBound)
    // Join where both images agree. This climbs past translucent footers that are not identical.
    var seam = lowest
    var agreed = 0
    var row = lowest - 1
    while row >= highest {
      if !mismatched(row) {
        agreed += 1
        if agreed == 6 { break }
      } else {
        agreed = 0
        seam = row
      }
      row -= 1
    }
    if agreed < 6 { seam = lowest }
    if refresh {
      // Take everything from the first late change down. The upper part is left alone, because a
      // translucent header differs there without the page having changed.
      let from = max(highest, next + height * 2 / 5)
      if from < seam, let changed = (from..<seam).first(where: mismatched) {
        repaired = seam - changed
        seam = changed
      }
    }
    let stride = width * 4
    canvas.removeLast(canvas.count - seam * stride)
    frame.pixels.withUnsafeBytes { canvas.append(contentsOf: $0[((seam - next) * stride)...]) }
    canvasBands.removeLast(canvasBands.count - seam * bandCount)
    canvasBands.append(contentsOf: frame.bands[((seam - next) * bandCount)...])
  }
}

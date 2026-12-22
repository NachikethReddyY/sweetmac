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
  private var canvas: [UInt8] = []
  private var canvasBands: [Int32] = []

  private static let noise: Int32 = 12
  private static let cap: Int32 = 128

  init(maxRows: Int = 30_000, maxPixels: Int = 60_000_000) {
    self.maxRows = maxRows
    self.maxPixels = maxPixels
  }

  /// Height in pixels captured so far.
  var rows: Int { width == 0 ? 0 : canvas.count / (width * 4) }

  func add(_ image: CGImage) -> Update {
    guard let previous = anchor else {
      width = image.width
      height = image.height
      bandCount = max(1, min(64, width / 4))
      space = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        ?? CGColorSpace(name: CGColorSpace.sRGB)
      guard let frame = read(image) else { return .lost }
      anchor = frame
      canvas = frame.pixels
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
    guard let shift = align(frame, previous, body, active) else { return .lost }
    guard shift != 0 else { return settle() }

    let next = position + shift
    if next > furthest {
      let total = next + height
      guard total <= maxRows, total * width <= maxPixels else { return .full }
      append(frame, at: next, body: body, active)
      furthest = next
      rest = nil
    }
    position = next
    anchor = frame
    return .moved(shift)
  }

  func image() -> CGImage? {
    guard width > 0, let space else { return nil }
    let count = trimmedRows()
    let data = Data(canvas[0..<(count * width * 4)])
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

  private func align(_ frame: Frame, _ old: Frame, _ body: Range<Int>, _ active: [Int]) -> Int? {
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
      return a == b ? abs($0 - reach) < abs($1 - reach) : a > b
    }.prefix(24)
    let rows = Array(body)
    let scored = candidates.map { index in
      (shift: index - reach,
        score: score(index - reach, rows, minRows: 8, minMass: totalMass / 20))
    }
    guard let best = scored.map(\.score).max(), best >= 0.7 else { return nil }
    // Repeating patterns fit several offsets equally well; the shortest movement is the likeliest.
    return scored.filter { $0.score >= best - 0.02 }.min { abs($0.shift) < abs($1.shift) }?.shift
  }

  // MARK: Joining

  private func append(_ frame: Frame, at next: Int, body: Range<Int>, _ active: [Int]) {
    let highest = next + body.lowerBound
    let lowest = max(highest, furthest + body.upperBound)
    // Join where both images agree. This climbs past translucent footers that are not identical.
    var seam = lowest
    var agreed = 0
    var row = lowest - 1
    while row >= highest {
      let mismatches = active.reduce(0) { count, band in
        let change = abs(
          canvasBands[row * bandCount + band] - frame.bands[(row - next) * bandCount + band])
        return change > Self.noise * 2 ? count + 1 : count
      }
      if mismatches <= active.count / 8 {
        agreed += 1
        if agreed == 6 { break }
      } else {
        agreed = 0
        seam = row
      }
      row -= 1
    }
    if agreed < 6 { seam = lowest }
    let stride = width * 4
    canvas.removeLast(canvas.count - seam * stride)
    canvas.append(contentsOf: frame.pixels[((seam - next) * stride)...])
    canvasBands.removeLast(canvasBands.count - seam * bandCount)
    canvasBands.append(contentsOf: frame.bands[((seam - next) * bandCount)...])
  }
}

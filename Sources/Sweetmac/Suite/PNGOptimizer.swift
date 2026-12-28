import Accelerate
import CoreGraphics
import Foundation
import zlib

/// Shrinks a PNG by storing it with a palette of up to 256 colors, which keeps transparency and
/// the color profile. ImageIO can't write this, so the file is assembled here.
enum PNGOptimizer {
  /// Average error per channel above which the image stays in full color.
  static let tolerance = 3.0

  /// Returns nil when a palette would visibly change the image, as with photos.
  static func palette(_ image: CGImage, dpi: Double?, lossless: Bool = false) throws -> Data? {
    let width = image.width, height = image.height
    let own = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
    guard let space = own ?? CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          | CGBitmapInfo.byteOrder32Big.rawValue),
      let data = context.data
    else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    var buffer = vImage_Buffer(
      data: data, height: vImagePixelCount(height), width: vImagePixelCount(width),
      rowBytes: context.bytesPerRow)
    var straight = buffer
    guard vImageUnpremultiplyData_RGBA8888(&buffer, &straight, 0) == kvImageNoError else { return nil }
    let pixels = data.assumingMemoryBound(to: UInt8.self)
    let stride = context.bytesPerRow

    var (colors, indexes) = try exact(pixels, width: width, height: height, stride: stride)
    if colors.isEmpty {
      guard !lossless else { return nil }
      colors = try medianCut(pixels, width: width, height: height, stride: stride)
      guard let mapped = try map(pixels, width: width, height: height, stride: stride, to: colors)
      else { return nil }
      indexes = mapped
    }
    return encode(indexes, colors: colors, width: width, height: height, space: space, dpi: dpi)
  }

  private struct Color {
    var r: UInt8, g: UInt8, b: UInt8, a: UInt8
  }

  /// A lossless palette, or nothing when the image has more than 256 colors. Rows carry their
  /// filter byte already.
  private static func exact(
    _ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, stride: Int
  ) throws -> ([Color], [UInt8]) {
    var found: [UInt32: UInt8] = [:]
    var colors: [Color] = []
    var out = [UInt8](repeating: 0, count: (width + 1) * height)
    var last: (key: UInt32, index: UInt8)?
    for y in 0..<height {
      if y % 256 == 0 { try Task.checkCancellation() }
      for x in 0..<width {
        let p = pixels + y * stride + x * 4
        let key = UInt32(p[0]) << 24 | UInt32(p[1]) << 16 | UInt32(p[2]) << 8 | UInt32(p[3])
        if last?.key != key {
          if let index = found[key] {
            last = (key, index)
          } else {
            guard colors.count < 256 else { return ([], []) }
            found[key] = UInt8(colors.count)
            last = (key, UInt8(colors.count))
            colors.append(Color(r: p[0], g: p[1], b: p[2], a: p[3]))
          }
        }
        out[y * (width + 1) + x + 1] = last!.index
      }
    }
    return (colors, out)
  }

  /// Five bits per channel: fine enough for a palette and small enough for a flat table.
  private static func bin(_ r: Int, _ g: Int, _ b: Int, _ a: Int) -> Int {
    (r >> 3) << 15 | (g >> 3) << 10 | (b >> 3) << 5 | a >> 3
  }

  private struct Entry {
    var count: Int
    var sum: SIMD4<Int>
    var mean: SIMD4<Int> { sum / count }
  }

  private static func medianCut(
    _ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, stride: Int
  ) throws -> [Color] {
    var counts = [Int](repeating: 0, count: 1 << 20)
    var sums = [SIMD4<Int>](repeating: .zero, count: 1 << 20)
    for y in 0..<height {
      if y % 256 == 0 { try Task.checkCancellation() }
      for x in 0..<width {
        let p = pixels + y * stride + x * 4
        let c = SIMD4(Int(p[0]), Int(p[1]), Int(p[2]), Int(p[3]))
        let key = bin(c.x, c.y, c.z, c.w)
        counts[key] += 1
        sums[key] &+= c
      }
    }
    var entries = counts.indices.compactMap {
      counts[$0] == 0 ? nil : Entry(count: counts[$0], sum: sums[$0])
    }

    // Split the box with the most error to remove until there are 256.
    struct Box { var range: Range<Int>; var score: Double; var channel: Int }
    func box(_ range: Range<Int>) -> Box {
      var total = 0.0, sum = SIMD4<Double>.zero, square = SIMD4<Double>.zero
      for entry in entries[range] {
        let n = Double(entry.count), m = SIMD4<Double>(entry.mean)
        total += n
        sum += m * n
        square += m * m * n
      }
      let spread = square - sum * sum / total
      let channel = (0..<4).max { spread[$0] < spread[$1] }!
      return Box(range: range, score: range.count > 1 ? spread.sum() : -1, channel: channel)
    }
    var boxes = [box(entries.indices)]
    while boxes.count < 256 {
      guard let index = boxes.indices.max(by: { boxes[$0].score < boxes[$1].score }),
        boxes[index].score > 0 else { break }
      let current = boxes[index]
      entries[current.range].sort { $0.mean[current.channel] < $1.mean[current.channel] }
      let half = entries[current.range].reduce(0) { $0 + $1.count } / 2
      var seen = 0, split = current.range.lowerBound
      while split < current.range.upperBound - 1 && seen < half {
        seen += entries[split].count
        split += 1
      }
      split = max(split, current.range.lowerBound + 1)
      boxes[index] = box(current.range.lowerBound..<split)
      boxes.append(box(split..<current.range.upperBound))
    }
    return boxes.map { box in
      var total = 0, sum = SIMD4<Int>.zero
      for entry in entries[box.range] {
        total += entry.count
        sum &+= entry.sum
      }
      let c = (sum &+ SIMD4(repeating: total / 2)) / total
      return Color(r: UInt8(c.x), g: UInt8(c.y), b: UInt8(c.z), a: UInt8(c.w))
    }
  }

  /// Nearest palette color per pixel, with half-strength dithering to soften gradients.
  private static func map(
    _ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, stride: Int, to colors: [Color]
  ) throws -> [UInt8]? {
    let palette = colors.map { SIMD4(Int32($0.r), Int32($0.g), Int32($0.b), Int32($0.a)) }
    var cache = [Int16](repeating: -1, count: 1 << 20)
    var out = [UInt8](repeating: 0, count: (width + 1) * height)
    var current = [SIMD4<Int32>](repeating: .zero, count: width + 2)
    var next = current
    var error = 0.0
    let zero = SIMD4<Int32>.zero, full = SIMD4<Int32>(repeating: 255)
    for y in 0..<height {
      if y % 256 == 0 { try Task.checkCancellation() }
      for x in 0..<width {
        let p = pixels + y * stride + x * 4
        let real = SIMD4(Int32(p[0]), Int32(p[1]), Int32(p[2]), Int32(p[3]))
        var wanted = (real &+ current[x + 1] / 32).clamped(lowerBound: zero, upperBound: full)
        wanted.w = real.w  // Dithered transparency shows as speckled edges.
        let key = bin(Int(wanted.x), Int(wanted.y), Int(wanted.z), Int(wanted.w))
        var index = Int(cache[key])
        if index < 0 {
          var best = Int32.max
          for (i, color) in palette.enumerated() {
            let d = color &- wanted
            let distance = (d &* d).wrappedSum()
            if distance < best { best = distance; index = i }
          }
          cache[key] = Int16(index)
        }
        out[y * (width + 1) + x + 1] = UInt8(index)
        let miss = palette[index] &- real
        error += Double(abs(miss.x) + abs(miss.y) + abs(miss.z) + abs(miss.w))
        // Floyd–Steinberg weights in sixteenths, at half strength.
        let carry = wanted &- palette[index]
        current[x + 2] &+= carry &* 7
        next[x] &+= carry &* 3
        next[x + 1] &+= carry &* 5
        next[x + 2] &+= carry
      }
      current = next
      next = [SIMD4<Int32>](repeating: .zero, count: width + 2)
    }
    return error / Double(width * height * 4) > tolerance ? nil : out
  }

  private static func deflate(_ input: [UInt8]) -> [UInt8]? {
    var length = compressBound(uLong(input.count))
    var output = [UInt8](repeating: 0, count: Int(length))
    guard compress2(&output, &length, input, uLong(input.count), 9) == Z_OK else { return nil }
    return Array(output.prefix(Int(length)))
  }

  private static func encode(
    _ rows: [UInt8], colors: [Color], width: Int, height: Int, space: CGColorSpace, dpi: Double?
  ) -> Data? {
    guard let pixels = deflate(rows) else { return nil }
    var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    func number(_ value: Int) -> [UInt8] {
      withUnsafeBytes(of: UInt32(value).bigEndian, Array.init)
    }
    func chunk(_ name: String, _ body: [UInt8]) {
      let typed = Array(name.utf8) + body
      png.append(contentsOf: number(body.count))
      png.append(contentsOf: typed)
      png.append(contentsOf: number(Int(crc32(0, typed, uInt(typed.count)))))
    }
    chunk("IHDR", number(width) + number(height) + [8, 3, 0, 0, 0])
    if let profile = space.copyICCData(), let packed = deflate([UInt8](profile as Data)) {
      chunk("iCCP", Array("icc".utf8) + [0, 0] + packed)
    }
    chunk("PLTE", colors.flatMap { [$0.r, $0.g, $0.b] })
    if colors.contains(where: { $0.a < 255 }) { chunk("tRNS", colors.map(\.a)) }
    // Keeps Retina screenshots at their point size.
    if let dpi, dpi > 0 {
      let perMeter = number(Int((dpi / 0.0254).rounded()))
      chunk("pHYs", perMeter + perMeter + [1])
    }
    chunk("IDAT", pixels)
    chunk("IEND", [])
    return png
  }
}

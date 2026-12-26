import CoreGraphics
import Foundation

/// Reads single pixels and rows of a capture without keeping a decoded copy of it.
enum ShotPixels {
  /// sRGB bytes of an area, row by row from the top, four per pixel.
  private static func bytes(of area: CGRect, in image: CGImage) -> [UInt8]? {
    guard let cropped = image.cropping(to: area), let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { return nil }
    let width = cropped.width
    let height = cropped.height
    var data = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: space,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.interpolationQuality = .none
      context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    return drawn ? data : nil
  }

  private static func contains(_ point: CGPoint, _ image: CGImage) -> Bool {
    point.x >= 0 && point.y >= 0 && point.x < CGFloat(image.width) && point.y < CGFloat(image.height)
  }

  /// "#RRGGBB" of the pixel under a top-left point.
  static func hex(at point: CGPoint, in image: CGImage) -> String? {
    guard contains(point, image),
      let p = bytes(
        of: CGRect(x: floor(point.x), y: floor(point.y), width: 1, height: 1), in: image)
    else { return nil }
    return String(format: "#%02X%02X%02X", p[0], p[1], p[2])
  }

  /// The run of pixels matching the one at `point`, along its row or column. Returns the edges, so
  /// their difference is the length in pixels.
  static func span(at point: CGPoint, horizontal: Bool, in image: CGImage) -> ClosedRange<CGFloat>? {
    guard contains(point, image) else { return nil }
    let area =
      horizontal
      ? CGRect(x: 0, y: floor(point.y), width: CGFloat(image.width), height: 1)
      : CGRect(x: floor(point.x), y: 0, width: 1, height: CGFloat(image.height))
    guard let line = bytes(of: area, in: image) else { return nil }
    let count = line.count / 4
    let start = min(Int(horizontal ? point.x : point.y), count - 1)
    func matches(_ index: Int) -> Bool {
      (0..<3).allSatisfy { abs(Int(line[index * 4 + $0]) - Int(line[start * 4 + $0])) <= 12 }
    }
    var low = start
    var high = start
    while low > 0, matches(low - 1) { low -= 1 }
    while high < count - 1, matches(high + 1) { high += 1 }
    return CGFloat(low)...CGFloat(high + 1)
  }

  /// The median color of the pixels ringing `area`, which is what erasing fills it with.
  static func surroundings(of area: CGRect, in image: CGImage) -> CGColor? {
    let outer = area.insetBy(dx: -2, dy: -2)
      .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let data = bytes(of: outer, in: image) else { return nil }
    let width = Int(outer.width)
    let inner = area.offsetBy(dx: -outer.minX, dy: -outer.minY)
    var channels: [[UInt8]] = [[], [], []]
    for y in 0..<Int(outer.height) {
      for x in 0..<width where !inner.contains(CGPoint(x: x, y: y)) {
        for channel in 0..<3 { channels[channel].append(data[(y * width + x) * 4 + channel]) }
      }
    }
    // Covering the whole capture leaves no ring to sample.
    if channels[0].isEmpty { channels = (0..<3).map { [data[$0]] } }
    let median = channels.map { CGFloat($0.sorted()[$0.count / 2]) / 255 }
    return CGColor(srgbRed: median[0], green: median[1], blue: median[2], alpha: 1)
  }
}

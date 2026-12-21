import AppKit
import SwiftUI

struct IconPalette {
  let fill: Color
  let foreground: Color
  private static let cache = NSCache<NSImage, NSColor>()

  init(icon: NSImage?, fallback: Color) {
    let sampled = icon.flatMap { Self.cache.object(forKey: $0) ?? Self.dominant($0) }
    if let icon, let sampled { Self.cache.setObject(sampled, forKey: icon) }
    self.init(base: sampled ?? NSColor(fallback))
  }

  init(base: NSColor) {
    let color =
      base.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0.3, green: 0.3, blue: 0.3, alpha: 1)
    let luminance = Self.luminance(color)
    // Preserve bright yellows, pastels and neutrals. Deepen saturated midtones for white lettering.
    if luminance > 0.53 || (luminance > 0.18 && color.saturationComponent < 0.38) {
      fill = Color(nsColor: color)
      foreground = .black
    } else {
      var adjusted = color
      var scale = 1.0
      while Self.luminance(adjusted) > 0.18 {
        scale -= 0.02
        adjusted = NSColor(
          srgbRed: color.redComponent * scale, green: color.greenComponent * scale,
          blue: color.blueComponent * scale, alpha: 1)
      }
      fill = Color(nsColor: adjusted)
      foreground = .white
    }
  }

  static func luminance(_ color: NSColor) -> CGFloat {
    let components = [color.redComponent, color.greenComponent, color.blueComponent].map {
      $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)
    }
    return components[0] * 0.2126 + components[1] * 0.7152 + components[2] * 0.0722
  }

  private static func dominant(_ icon: NSImage) -> NSColor? {
    guard let cg = icon.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let context = CGContext(
        data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let pixels = context.data?.assumingMemoryBound(to: UInt8.self)
    else { return nil }
    context.draw(cg, in: CGRect(x: 0, y: 0, width: 40, height: 40))
    var histogram = [Int: [NSColor]]()
    for i in stride(from: 0, to: 6400, by: 4) where pixels[i + 3] > 230 {
      let color = NSColor(
        srgbRed: CGFloat(pixels[i]) / 255, green: CGFloat(pixels[i + 1]) / 255,
        blue: CGFloat(pixels[i + 2]) / 255, alpha: 1)
      if color.saturationComponent > 0.35 && color.brightnessComponent > 0.3 {
        histogram[Int(color.hueComponent * 18) % 18, default: []].append(color)
      }
    }
    // A multicolor icon has several similarly prominent hues. Prefer its strongest red petal.
    let peak = histogram.values.map(\.count).max() ?? 0
    let red = (histogram[0] ?? []) + (histogram[17] ?? [])
    let rainbow = histogram.values.filter { $0.count >= 20 }.count >= 6
    guard
      let bucket = rainbow && red.count * 2 >= peak
        ? red : histogram.values.max(by: { $0.count < $1.count }),
      bucket.count > 18
    else { return .darkGray.usingColorSpace(.sRGB) }
    return bucket.sorted { $0.brightnessComponent < $1.brightnessComponent }[bucket.count / 2]
  }
}

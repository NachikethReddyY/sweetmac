import AppKit
import CoreImage
import SwiftUI

/// The colours taken from a picture.
struct PlayerTint: Equatable {
  /// 0 to 1 each, bright enough to show on dark glass.
  var red = 0.72, green = 0.74, blue = 0.8

  var color: Color { Color(red: red, green: green, blue: blue) }
  var nsColor: NSColor { NSColor(red: red, green: green, blue: blue, alpha: 1) }
  /// Nearly white, for the crest of the glow.
  func lighter(_ by: Double) -> NSColor {
    NSColor(red: red + (1 - red) * by, green: green + (1 - green) * by, blue: blue + (1 - blue) * by, alpha: 1)
  }

  /// The picture's most vivid part, not its average, which is nearly always brown or grey.
  static func of(_ pixels: [(r: Double, g: Double, b: Double)]) -> PlayerTint {
    guard !pixels.isEmpty else { return PlayerTint() }
    var total = (r: 0.0, g: 0.0, b: 0.0), weight = 0.0
    for pixel in pixels {
      let top = max(pixel.r, pixel.g, pixel.b), low = min(pixel.r, pixel.g, pixel.b)
      let vivid = top > 0 ? (top - low) / top : 0
      let share = 0.02 + vivid * vivid * top
      total = (total.r + pixel.r * share, total.g + pixel.g * share, total.b + pixel.b * share)
      weight += share
    }
    let color = (r: total.r / weight, g: total.g / weight, b: total.b / weight)
    // Lifted to the same brightness whatever the picture, keeping its hue.
    let top = max(color.r, color.g, color.b, 0.001)
    let lift = 0.92 / top
    let soften = 0.18
    func level(_ value: Double) -> Double { min(1, value * lift * (1 - soften) + 0.92 * soften) }
    return PlayerTint(red: level(color.r), green: level(color.g), blue: level(color.b))
  }
}

/// A song's picture, and what is worked out from it once.
struct PlayerArt: Equatable {
  var image: NSImage
  var tint: PlayerTint
  /// Blurred beforehand, so the full screen view never blurs anything live.
  var backdrop: NSImage

  static func == (a: PlayerArt, b: PlayerArt) -> Bool { a.image === b.image }

  static func load(_ url: URL) async -> PlayerArt? {
    var data: Data?
    if url.isFileURL {
      data = await Task.detached { try? Data(contentsOf: url) }.value
    } else {
      data = try? await URLSession.shared.data(from: url).0
    }
    guard let data else { return nil }
    return await Task.detached { read(data) }.value
  }

  static func read(_ data: Data) -> PlayerArt? {
    let options = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1000,
      kCGImageSourceCreateThumbnailWithTransform: true,
    ] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    else { return nil }
    return PlayerArt(
      image: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)),
      tint: .of(pixels(image)), backdrop: blurred(image))
  }

  private static func shrunk(_ image: CGImage, _ side: Int) -> CGContext? {
    guard let context = CGContext(
      data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    return context
  }

  private static func pixels(_ image: CGImage) -> [(r: Double, g: Double, b: Double)] {
    guard let context = shrunk(image, 24), let data = context.data else { return [] }
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    return (0..<24 * 24).map {
      (Double(bytes[$0 * 4]) / 255, Double(bytes[$0 * 4 + 1]) / 255, Double(bytes[$0 * 4 + 2]) / 255)
    }
  }

  private static func blurred(_ image: CGImage) -> NSImage {
    let side = 96
    guard let small = shrunk(image, side)?.makeImage() else { return NSImage() }
    let input = CIImage(cgImage: small)
    let output = input.clampedToExtent().applyingGaussianBlur(sigma: 14).cropped(to: input.extent)
    guard let result = CIContext().createCGImage(output, from: input.extent) else { return NSImage() }
    return NSImage(cgImage: result, size: NSSize(width: side, height: side))
  }
}

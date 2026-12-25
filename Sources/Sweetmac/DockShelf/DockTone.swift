import AppKit
import SwiftUI

/// Both shelves look alike, as the Dock does: light text on shaded glass. How deep the shade
/// goes is set once for all of it, by the brightest wallpaper under any piece.
enum DockTone {
  static func shade(brightness: Double) -> Double { min(0.5, max(0.2, (brightness - 0.35) * 0.9)) }
}

@MainActor enum Wallpaper {
  private static let scale: CGFloat = 0.125
  private static var cache: [String: CGContext] = [:]

  /// The brightest wallpaper under any of these, 0 to 1. One that can't be read counts as a half.
  /// Finding the picture asks other programs and is slow, so it is done once for all of them.
  static func brightest(under areas: [CGRect], on screen: NSScreen) -> Double {
    guard !areas.isEmpty else { return 0 }
    let picture = picture(on: screen)
    return areas.map { area in picture.flatMap { brightness(of: $0, under: area, on: screen) } ?? 0.5 }.max() ?? 0
  }

  private static func picture(on screen: NSScreen) -> CGContext? {
    guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
    // The file is replaced in place when some apps set a new picture.
    let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    let key = "\(url.path)|\(date?.timeIntervalSince1970 ?? 0)|\(screen.frame.size)"
    if cache[key] == nil {
      if cache.count > 4 { cache = [:] }
      cache[key] = render(url, size: screen.frame.size)
    }
    return cache[key]
  }

  private static func brightness(of context: CGContext, under rect: CGRect, on screen: NSScreen) -> Double? {
    guard let data = context.data else { return nil }
    let area = rect.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
      .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
      .intersection(CGRect(x: 0, y: 0, width: context.width, height: context.height))
    guard area.width >= 1, area.height >= 1 else { return nil }
    let pixels = data.assumingMemoryBound(to: UInt8.self)
    var total = 0.0
    for y in Int(area.minY)..<Int(area.maxY) {
      // Bitmap rows run from the top; screen coordinates from the bottom.
      let row = (context.height - 1 - y) * context.bytesPerRow
      for x in Int(area.minX)..<Int(area.maxX) {
        let pixel = row + x * 4
        total += 0.299 * Double(pixels[pixel]) + 0.587 * Double(pixels[pixel + 1]) + 0.114 * Double(pixels[pixel + 2])
      }
    }
    return total / Double(area.width * area.height) / 255
  }

  /// Draws the picture the way "Fill Screen" shows it.
  private static func render(_ url: URL, size: CGSize) -> CGContext? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 640,
      ] as CFDictionary)
    else { return nil }
    let width = Int(size.width * scale), height = Int(size.height * scale)
    guard let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    let fill = max(CGFloat(width) / CGFloat(image.width), CGFloat(height) / CGFloat(image.height))
    let drawn = CGSize(width: CGFloat(image.width) * fill, height: CGFloat(image.height) * fill)
    context.draw(image, in: CGRect(
      x: (CGFloat(width) - drawn.width) / 2, y: (CGFloat(height) - drawn.height) / 2,
      width: drawn.width, height: drawn.height))
    return context
  }
}

import AppKit
import SwiftUI

/// Whether a shelf needs light text. The glass is clear and nothing but the wallpaper is usually
/// behind a shelf, so the picture itself is read. That needs no Screen Recording access.
final class DockTone: ObservableObject {
  @Published var dark = true

  /// Black text only on a really light picture; white reads better on saturated colours.
  static func needsLightText(brightness: Double) -> Bool { brightness < 0.65 }
}

@MainActor enum Wallpaper {
  private static let scale: CGFloat = 0.125
  private static var cache: [String: CGContext] = [:]

  /// Perceived brightness, 0 to 1, of the wallpaper under `rect`. Nil if it can't be read.
  static func brightness(under rect: CGRect, on screen: NSScreen) -> Double? {
    guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
    // The file is replaced in place when some apps set a new picture.
    let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    let key = "\(url.path)|\(date?.timeIntervalSince1970 ?? 0)|\(screen.frame.size)"
    if cache[key] == nil {
      if cache.count > 4 { cache = [:] }
      cache[key] = render(url, size: screen.frame.size)
    }
    guard let context = cache[key], let data = context.data else { return nil }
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

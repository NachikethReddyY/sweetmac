import ScreenCaptureKit

/// Finds the video in a window by what moves: a few small pictures are taken a moment apart, and
/// the biggest patch that changed between them is it. This works in any app and asks nothing of
/// the page, but the video has to be playing.
enum FloatVideo {
  /// The side of a square of pixels that is judged together.
  private static let cell = 4
  /// How much the grey of a square has to change, out of 255, to count as moving.
  private static let change = 4

  /// The moving part of grey pictures of one size, as fractions from the top left. Nil when
  /// nothing big enough to be a video moved.
  static func find(_ frames: [[UInt8]], width: Int, height: Int) -> CGRect? {
    let columns = width / cell, rows = height / cell
    guard frames.count > 1, columns > 0, rows > 0, frames.allSatisfy({ $0.count == width * height }) else { return nil }

    var moving = [Bool](repeating: false, count: columns * rows)
    for (before, after) in zip(frames, frames.dropFirst()) {
      for row in 0..<rows {
        for column in 0..<columns where !moving[row * columns + column] {
          var total = 0
          for y in row * cell..<(row + 1) * cell {
            for x in column * cell..<(column + 1) * cell {
              total += abs(Int(before[y * width + x]) - Int(after[y * width + x]))
            }
          }
          moving[row * columns + column] = total >= change * cell * cell
        }
      }
    }

    // Squares within two of each other belong together, so still patches in a picture don't split it.
    var seen = [Bool](repeating: false, count: moving.count)
    var best: (count: Int, left: Int, top: Int, right: Int, bottom: Int)?
    for start in moving.indices where moving[start] && !seen[start] {
      seen[start] = true
      var stack = [start]
      var patch = (count: 0, left: columns, top: rows, right: 0, bottom: 0)
      while let next = stack.popLast() {
        let column = next % columns, row = next / columns
        patch = (patch.count + 1, min(patch.left, column), min(patch.top, row), max(patch.right, column), max(patch.bottom, row))
        for y in max(0, row - 2)...min(rows - 1, row + 2) {
          for x in max(0, column - 2)...min(columns - 1, column + 2) {
            let other = y * columns + x
            if moving[other] && !seen[other] {
              seen[other] = true
              stack.append(other)
            }
          }
        }
      }
      if patch.count > best?.count ?? 0 { best = patch }
    }

    guard let best else { return nil }
    let found = CGRect(
      x: best.left * cell, y: best.top * cell, width: (best.right - best.left + 1) * cell,
      height: (best.bottom - best.top + 1) * cell)
    // A video is a fair share of its window, and neither a ribbon nor a pillar. A spinner or a
    // blinking cursor is none of these.
    let shape = found.width / found.height
    guard found.width >= CGFloat(width) * 0.18, found.width * found.height >= CGFloat(width * height) * 0.05,
      (0.45...3).contains(shape)
    else { return nil }
    return CGRect(
      x: found.minX / CGFloat(width), y: found.minY / CGFloat(height), width: found.width / CGFloat(width),
      height: found.height / CGFloat(height))
  }

  /// Watches a window for a little under two seconds.
  static func look(_ window: SCWindow) async throws -> CGRect? {
    let width = 480
    let height = max(1, Int(CGFloat(width) * window.frame.height / max(1, window.frame.width)))
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let configuration = SCStreamConfiguration()
    configuration.width = width
    configuration.height = height
    configuration.showsCursor = false
    configuration.ignoreShadowsSingleWindow = true
    var frames: [[UInt8]] = []
    for index in 0..<8 {
      if index > 0 { try await Task.sleep(for: .milliseconds(220)) }
      let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
      if let grey = grey(image, width: width, height: height) { frames.append(grey) }
    }
    return find(frames, width: width, height: height)
  }

  /// The picture as rows of grey, the top one first.
  static func grey(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
    var pixels = [UInt8](repeating: 0, count: width * height)
    let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
      guard
        let context = CGContext(
          data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    return drawn ? pixels : nil
  }
}

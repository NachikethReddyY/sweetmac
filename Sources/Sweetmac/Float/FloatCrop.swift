import Foundation

/// The part of a window being shown, as fractions of it measured from its top left. Both sides are
/// scaled alike, so the picture keeps its shape.
enum FloatCrop {
  static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
  static let deepest: CGFloat = 0.1

  static func clamped(_ rect: CGRect) -> CGRect {
    let width = min(1, max(deepest, rect.width)), height = min(1, max(deepest, rect.height))
    return CGRect(
      x: min(1 - width, max(0, rect.minX)), y: min(1 - height, max(0, rect.minY)), width: width, height: height)
  }

  /// Zooms by `factor`, holding still the spot at `point`, given as fractions of the visible part.
  static func zoom(_ crop: CGRect, by factor: CGFloat, at point: CGPoint) -> CGRect {
    // Stop where either side reaches a limit, so the two never scale unequally.
    let scale = min(min(1 / crop.width, 1 / crop.height), max(deepest / min(crop.width, crop.height), 1 / factor))
    let width = crop.width * scale, height = crop.height * scale
    return clamped(
      CGRect(
        x: crop.minX + (crop.width - width) * point.x, y: crop.minY + (crop.height - height) * point.y,
        width: width, height: height))
  }

  static func pan(_ crop: CGRect, by delta: CGSize) -> CGRect {
    clamped(crop.offsetBy(dx: delta.width * crop.width, dy: delta.height * crop.height))
  }
}

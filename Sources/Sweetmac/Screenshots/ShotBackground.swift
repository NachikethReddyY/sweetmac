import AppKit
import Combine

// MARK: - Backgrounds

/// A built-in mesh gradient: six colors softly blended around fixed points, then gently warped.
struct ShotBackground: Identifiable {
  let name: String
  let colors: [UInt32]
  let layout: Int
  let warp: Float
  var id: String { name.lowercased() }

  static let gradients: [ShotBackground] = [
    .init("Bloom", 0, 0.16, 0xFF5C8A, 0xFFB36B, 0xF7487E, 0x7A3CF0, 0xFF8E72, 0xB04CE8),
    .init("Dusk", 1, 0.10, 0x1D2B7A, 0x3B49C8, 0x7E6BEA, 0xE79AD8, 0xF7B8C8, 0xB58BEF),
    .init("Deep Sea", 2, 0.20, 0x06142F, 0x0B3C73, 0x1467B8, 0x04101F, 0x2A9BD6, 0x0A2A55),
    .init("Lagoon", 0, 0.14, 0xBDF2D5, 0x5CD6B8, 0x2BA8A0, 0xE9F7C9, 0x1C7F92, 0x78E0C0),
    .init("Sherbet", 1, 0.12, 0xFFB65C, 0xFF7A59, 0xFF5F7E, 0xFFD27A, 0xFF4F8B, 0xFF9A6B),
    .init("Ultraviolet", 2, 0.24, 0xF45BFF, 0x7A2BFF, 0x2B1BD6, 0x37C6FF, 0x160A5C, 0xC43CFF),
    .init("Porcelain", 0, 0.12, 0xF7F4F0, 0xE6E1EA, 0xF4DDD6, 0xDDE5EE, 0xF3ECE2, 0xE9E4F0),
    .init("Sandstone", 1, 0.16, 0xF3D9C4, 0xE9BFA6, 0xD8CFC2, 0xF7EBDD, 0xC9A08C, 0xEBD0C0),
    .init("Skylight", 2, 0.14, 0xE8F3FF, 0xB9DAFF, 0x8DB9FF, 0xDDEBFF, 0x7C93F2, 0xA7C4FF),
    .init("Midnight", 0, 0.22, 0x07060F, 0x1B1346, 0x3A1F8C, 0x05040B, 0x5A2FC2, 0x100A28),
    .init("Horizon", 1, 0.06, 0x24477F, 0x3F6EA8, 0x8FA9C4, 0xF3C78F, 0xF7A66B, 0xE9D3B0),
    .init("Cotton Candy", 2, 0.16, 0xA9D3FF, 0xF7B6DC, 0xD6B3FF, 0x8FC0FF, 0xFFCFE4, 0xBCA6FF),
    .init("Silk", 0, 0.30, 0x92C7FF, 0x8443C4, 0xD98BDF, 0x5B33A8, 0x62CBF2, 0xF0A3DC),
    .init("Merlot", 1, 0.20, 0x2A0A18, 0x7D1534, 0xC22F4B, 0x16060F, 0xE0584F, 0x4A0E26),
    .init("Nebula", 2, 0.26, 0x0A0B2E, 0x3E1C8F, 0xE0428A, 0x0D1B66, 0x1F5BE0, 0x120A3A),
    .init("Prism", 0, 0.10, 0xFF6B8B, 0xFFC27A, 0xF9D9A0, 0x6E5BF5, 0x4BA3FF, 0x3FD6DC),
    .init("Ember", 1, 0.22, 0xFFC23C, 0xFF5A1F, 0xF02A2A, 0xFF8A1F, 0x9E1030, 0xFFA53C),
    .init("Tropic", 2, 0.18, 0x0E7FC2, 0x29B6D8, 0xFFB648, 0x0B4F9E, 0xFF7A3D, 0xFFD88A),
    .init("Forest", 0, 0.20, 0x0C2B22, 0x1F6B4A, 0x4FA36B, 0x071A17, 0xBFD98A, 0x145040),
    .init("Graphite", 1, 0.18, 0x3A3F49, 0x23262D, 0x565D6B, 0x15171B, 0x2D3139, 0x474D59),
  ]

  /// Plain fills. "clear" exports real transparency.
  static let plain: [String] = [
    "clear", "#FFFFFF", "#F2F2F7", "#1C1C1E", "#000000", "#FF5A5F", "#FF9F43", "#FFD84D",
    "#34C77B", "#2E8BFF", "#7A5CFF", "#FFC9D6", "#CFE3FF", "#CDEFDC", "#E3D8FF",
  ]

  private init(_ name: String, _ layout: Int, _ warp: Float, _ colors: UInt32...) {
    self.name = name
    self.layout = layout
    self.warp = warp
    self.colors = colors
  }

  static func gradient(_ id: String) -> ShotBackground? { gradients.first { $0.id == id } }

  static func color(_ id: String) -> CGColor? {
    guard id.hasPrefix("#"), id.count == 7, let hex = UInt32(id.dropFirst(), radix: 16) else {
      return nil
    }
    let part = { (shift: UInt32) in CGFloat((hex >> shift) & 255) / 255 }
    return CGColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: 1)
  }

  private static let cache: NSCache<NSString, CGImage> = {
    let cache = NSCache<NSString, CGImage>()
    cache.totalCostLimit = 8 * 1024 * 1024
    return cache
  }()
  private static let layouts: [[SIMD2<Float>]] = [
    [.init(0.05, 0.05), .init(0.9, 0.0), .init(0.45, 0.4), .init(0.0, 0.95), .init(1, 0.85), .init(0.55, 1)],
    [.init(0.1, 0), .init(0.85, 0.1), .init(0.4, 0.45), .init(0.1, 1), .init(0.9, 0.95), .init(1, 0.5)],
    [.init(0, 0.3), .init(0.55, 0), .init(0.6, 0.55), .init(0.15, 1), .init(1, 0.8), .init(1, 0.1)],
  ]

  /// The gradient on a unit square with 16 bits per channel, so enlarging it stays free of banding.
  func texture(side: Int = 320) -> CGImage? {
    let key = "\(id)-\(side)" as NSString
    if let hit = Self.cache.object(forKey: key) { return hit }
    let points = Self.layouts[layout]
    // Blended in approximately linear light, which keeps the midpoints between hues vivid.
    let light = colors.map { hex -> SIMD3<Float> in
      let c = SIMD3<Float>(Float(hex >> 16 & 255), Float(hex >> 8 & 255), Float(hex & 255)) / 255
      return c * c
    }
    var pixels = [UInt16](repeating: .max, count: side * side * 4)
    for row in 0..<side {
      for column in 0..<side {
        let x = (Float(column) + 0.5) / Float(side)
        let y = (Float(row) + 0.5) / Float(side)
        let u = x + warp * sin(y * 5.2 + x * 2.1 + Float(layout))
        let v = y + warp * sin(x * 4.4 - y * 1.7 + Float(layout) * 2)
        var sum = SIMD3<Float>.zero
        var total: Float = 0
        for index in 0..<light.count {
          let dx = u - points[index].x
          let dy = v - points[index].y
          let weight = exp(-7.5 * (dx * dx + dy * dy)) + 0.0001
          sum += light[index] * weight
          total += weight
        }
        let color = (sum / total).squareRoot() * 65535
        let offset = (row * side + column) * 4
        pixels[offset] = UInt16(color.x)
        pixels[offset + 1] = UInt16(color.y)
        pixels[offset + 2] = UInt16(color.z)
      }
    }
    let data = pixels.withUnsafeBytes { Data($0) }
    guard let provider = CGDataProvider(data: data as CFData),
      let image = CGImage(
        width: side, height: side, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: side * 8,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(
          rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { return nil }
    Self.cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
    return image
  }
}

// MARK: - Backdrop

/// How the capture sits on its background. Lengths are in stroke units, so a saved preset looks
/// the same on a small window and a full 5K display.
struct ShotBackdrop: Codable, Equatable {
  enum Frame: String, Codable, CaseIterable, Identifiable {
    case none, outline, glass
    var id: String { rawValue }
    var title: String { self == .none ? "Plain" : rawValue.capitalized }
  }

  enum Ratio: String, Codable, CaseIterable, Identifiable {
    case auto = "Auto", square = "1:1", standard = "4:3", photo = "3:2", wide = "16:9"
    case portrait = "4:5", story = "9:16"
    var id: String { rawValue }
    var value: CGFloat? {
      let parts = rawValue.split(separator: ":").compactMap { Double($0) }
      return parts.count == 2 ? parts[0] / parts[1] : nil
    }
  }

  /// A gradient id, a hex color, or "clear". Nil leaves the capture as it is.
  var background: String?
  var padding: CGFloat = 56
  var shadow: CGFloat = 0.5
  var corners: CGFloat = 12
  var frame = Frame.none
  var ratio = Ratio.auto

  static let paddingRange: ClosedRange<CGFloat> = 0...200
  static let cornerRange: ClosedRange<CGFloat> = 0...60
}

struct ShotBackdropLayout: Equatable {
  var size: CGSize
  /// Where the capture goes, measured from the top left.
  var card: CGRect
  var radius: CGFloat
  /// Width of the glass border around the card.
  var rim: CGFloat
  /// Pixels per stroke unit.
  var unit: CGFloat

  init(content: CGSize, backdrop: ShotBackdrop, unit: CGFloat) {
    self.unit = unit
    rim = backdrop.frame == .glass ? (8 * unit).rounded() : 0
    let margin = (backdrop.padding * unit).rounded() + rim
    size = CGSize(width: content.width + margin * 2, height: content.height + margin * 2)
    if let ratio = backdrop.ratio.value {
      if size.width / size.height < ratio {
        size.width = (size.height * ratio).rounded(.up)
      } else {
        size.height = (size.width / ratio).rounded(.up)
      }
    }
    card = CGRect(
      x: ((size.width - content.width) / 2).rounded(.down),
      y: ((size.height - content.height) / 2).rounded(.down),
      width: content.width, height: content.height)
    radius = min(backdrop.corners * unit, content.width / 2, content.height / 2)
  }

  /// The same layout at another resolution. The canvas size must land on whole pixels.
  func fitted(to target: CGSize) -> ShotBackdropLayout {
    var copy = self
    let x = target.width / size.width
    let y = target.height / size.height
    copy.size = target
    copy.card = CGRect(
      x: card.minX * x, y: card.minY * y, width: card.width * x, height: card.height * y)
    copy.radius *= x
    copy.rim *= x
    copy.unit *= x
    return copy
  }
}

extension ShotRenderer {
  static func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    let radius = max(min(radius, rect.width / 2, rect.height / 2), 0)
    return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
  }

  /// Places `content` on its background. The canvas and export share this, at different sizes.
  static func compose(
    _ content: CGImage, backdrop: ShotBackdrop, layout: ShotBackdropLayout
  ) -> CGImage? {
    guard let context = makeContext(like: content, size: layout.size) else { return nil }
    let canvas = CGRect(origin: .zero, size: layout.size)
    // The rest is drawn from the bottom left, like shadow offsets.
    let card = CGRect(
      x: layout.card.minX, y: canvas.height - layout.card.maxY, width: layout.card.width,
      height: layout.card.height)
    let isExact = card.width == CGFloat(content.width) && card.height == CGFloat(content.height)
    context.interpolationQuality = .high

    let background = backdrop.background ?? "clear"
    if let texture = ShotBackground.gradient(background)?.texture() {
      // Overscanned a little so the outermost pixels never blend with nothing.
      context.draw(texture, in: canvas.insetBy(dx: -canvas.width / 80, dy: -canvas.height / 80))
    } else if let color = ShotBackground.color(background) {
      context.setFillColor(color)
      context.fill(canvas)
    }

    let blur = backdrop.shadow * 56 * layout.unit
    let setShadow = {
      guard backdrop.shadow > 0 else { return }
      context.setShadow(
        offset: CGSize(width: 0, height: -blur * 0.35), blur: blur,
        color: CGColor(gray: 0, alpha: 0.2 + 0.4 * backdrop.shadow))
    }
    let hairline = max(layout.unit, 1)

    if backdrop.frame == .glass {
      let rim = rounded(card.insetBy(dx: -layout.rim, dy: -layout.rim), layout.radius + layout.rim)
      context.saveGState()
      // Only the part of the shadow outside the glass, so the glass itself stays clean.
      context.addRect(canvas)
      context.addPath(rim)
      context.clip(using: .evenOdd)
      setShadow()
      context.setFillColor(CGColor(gray: 0, alpha: 1))
      context.addPath(rim)
      context.fillPath()
      context.restoreGState()
      context.setFillColor(CGColor(gray: 1, alpha: 0.3))
      context.addPath(rim)
      context.fillPath()
      context.setStrokeColor(CGColor(gray: 1, alpha: 0.45))
      context.setLineWidth(hairline)
      context.addPath(rim)
      context.strokePath()
    }

    context.saveGState()
    if backdrop.frame != .glass { setShadow() }
    // A layer makes the shadow follow the capture's own transparency, such as window corners.
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    context.addPath(rounded(card, layout.radius))
    context.clip()
    context.interpolationQuality = isExact ? .none : .high
    context.draw(content, in: card)
    context.endTransparencyLayer()
    context.restoreGState()

    if backdrop.frame == .outline {
      let width = hairline * 1.5
      context.setLineWidth(width)
      context.setStrokeColor(CGColor(gray: 0, alpha: 0.22))
      context.addPath(rounded(card.insetBy(dx: -width / 2, dy: -width / 2), layout.radius + width / 2))
      context.strokePath()
      context.setStrokeColor(CGColor(gray: 1, alpha: 0.5))
      context.addPath(rounded(card.insetBy(dx: width / 2, dy: width / 2), layout.radius - width / 2))
      context.strokePath()
    }
    return context.makeImage()
  }

  static func resample(_ image: CGImage, to size: CGSize) -> CGImage? {
    guard let context = makeContext(like: image, size: size) else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(origin: .zero, size: size))
    return context.makeImage()
  }
}

// MARK: - Presets

struct ShotBackdropPreset: Codable, Equatable, Identifiable {
  var id = UUID()
  var name: String
  var backdrop: ShotBackdrop
}

@MainActor
final class ShotBackdropPresets: ObservableObject {
  static let key = "screenshot.backdropPresets"
  static let shared = ShotBackdropPresets()

  @Published private(set) var items: [ShotBackdropPreset]
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    items =
      defaults.data(forKey: Self.key)
      .flatMap { try? JSONDecoder().decode([ShotBackdropPreset].self, from: $0) } ?? []
  }

  /// Saving under a name already in use replaces that preset.
  func save(_ backdrop: ShotBackdrop, name: String) {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    if let index = items.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
      items[index].name = name
      items[index].backdrop = backdrop
    } else {
      items.append(ShotBackdropPreset(name: name, backdrop: backdrop))
    }
    store()
  }

  func delete(_ id: ShotBackdropPreset.ID) {
    items.removeAll { $0.id == id }
    store()
  }

  private func store() {
    if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: Self.key) }
  }
}

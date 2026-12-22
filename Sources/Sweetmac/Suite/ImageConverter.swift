import Accelerate
import ImageIO
import UniformTypeIdentifiers
import libwebp

enum ImageFormat: String, CaseIterable, Identifiable {
  case jpg = "JPG"
  case png = "PNG"
  case webp = "WebP"
  case heic = "HEIC"
  case tiff = "TIFF"

  var id: Self { self }
  var type: UTType {
    switch self {
    case .jpg: return .jpeg
    case .png: return .png
    case .webp: return .webP
    case .heic: return .heic
    case .tiff: return .tiff
    }
  }
}

enum ImageConverter {
  enum Failure: LocalizedError {
    case unreadable, multipleFrames, tooLarge, encoding

    var errorDescription: String? {
      switch self {
      case .unreadable: return "Choose a still image macOS can open."
      case .multipleFrames:
        return "Choose a single image. Animated and multipage files aren’t supported."
      case .tooLarge: return "This image is too large. Try a smaller image or another format."
      case .encoding: return "Couldn’t save the image. Try another format or destination."
      }
    }
  }

  static func recognizes(_ url: URL) -> Bool {
    UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
  }

  // Run ImageIO and libwebp on the cooperative executor, outside the main actor.
  static func export(
    _ input: URL, as format: ImageFormat, to temp: URL, compact: Bool = false
  ) async throws {
    try Task.checkCancellation()
    guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0
    else { throw Failure.unreadable }
    guard CGImageSourceGetCount(source) == 1 else { throw Failure.multipleFrames }
    guard width <= 100_000_000 / height,
      format != .webp || max(width, height) <= 16_383
    else { throw Failure.tooLarge }

    // Render at the original resolution with EXIF rotation applied, without copying GPS metadata.
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max(width, height),
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw Failure.unreadable }
    try Task.checkCancellation()
    if format == .webp {
      try writeWebP(image, to: temp)
      return
    }
    let dpi = properties[kCGImagePropertyDPIWidth] as? Double
    if compact, format == .png, let data = try PNGOptimizer.palette(image, dpi: dpi) {
      try data.write(to: temp)
      return
    }
    guard
      let destination = CGImageDestinationCreateWithURL(
        temp as CFURL, format.type.identifier as CFString, 1, nil)
    else { throw Failure.encoding }
    var settings: [CFString: Any] = [:]
    if format == .jpg || format == .heic {
      settings[kCGImageDestinationLossyCompressionQuality] = compact ? 0.8 : 0.92
      settings[kCGImageDestinationBackgroundColor] = CGColor(gray: 1, alpha: 1)
    }
    if let dpi {
      settings[kCGImagePropertyDPIWidth] = dpi
      settings[kCGImagePropertyDPIHeight] = dpi
    }
    CGImageDestinationAddImage(destination, image, settings as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw Failure.encoding }
  }

  private static func writeWebP(_ image: CGImage, to url: URL) throws {
    let width = image.width
    let height = image.height
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          | CGBitmapInfo.byteOrder32Big.rawValue),
      let pixels = context.data
    else { throw Failure.encoding }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    // Core Graphics stores premultiplied RGBA. WebP expects straight alpha.
    var buffer = vImage_Buffer(
      data: pixels, height: vImagePixelCount(height), width: vImagePixelCount(width),
      rowBytes: context.bytesPerRow)
    var result = buffer
    guard vImageUnpremultiplyData_RGBA8888(&buffer, &result, 0) == kvImageNoError
    else { throw Failure.encoding }
    try Task.checkCancellation()
    var encoded: UnsafeMutablePointer<UInt8>?
    let count = withExtendedLifetime(context) {
      WebPEncodeLosslessRGBA(
        pixels.assumingMemoryBound(to: UInt8.self), Int32(width), Int32(height),
        Int32(context.bytesPerRow), &encoded)
    }
    guard let encoded else { throw Failure.encoding }
    defer { WebPFree(encoded) }
    guard count > 0 else { throw Failure.encoding }
    try Task.checkCancellation()
    try Data(bytesNoCopy: encoded, count: count, deallocator: .none).write(to: url)
  }
}

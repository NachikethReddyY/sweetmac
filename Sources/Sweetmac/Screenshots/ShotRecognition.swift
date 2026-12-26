import AppKit
import Vision

enum ShotRecognition {
  /// With `codes`, a QR code in the picture is read in place of its text.
  static func read(_ pixels: CGImage, codes: Bool = true) throws -> String {
    let handler = VNImageRequestHandler(cgImage: pixels)
    if codes {
      let qr = VNDetectBarcodesRequest()
      qr.symbologies = [.qr]
      try handler.perform([qr])
      let found = qr.results?.compactMap(\.payloadStringValue) ?? []
      if !found.isEmpty { return found.joined(separator: "\n") }
    }
    let request = VNRecognizeTextRequest()
    request.automaticallyDetectsLanguage = true
    try handler.perform([request])
    return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
  }

  static func readFile(_ url: URL) async throws -> String {
    if url.pathExtension.lowercased() == "pdf" {
      guard let document = CGPDFDocument(url as CFURL), !document.isEncrypted || document.isUnlocked,
        document.numberOfPages > 0 else { throw CocoaError(.fileReadCorruptFile) }
      var pages: [String] = []
      for index in 1...document.numberOfPages {
        try Task.checkCancellation()
        let text = try autoreleasepool { () throws -> String in
          guard let page = document.page(at: index) else { throw CocoaError(.fileReadCorruptFile) }
          let box = page.getBoxRect(.cropBox)
          let rotated = page.rotationAngle % 180 != 0
          let scale = min(3, 3600 / max(box.width, box.height))
          let width = Int(ceil((rotated ? box.height : box.width) * scale))
          let height = Int(ceil((rotated ? box.width : box.height) * scale))
          guard let context = CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw CocoaError(.fileReadCorruptFile) }
          let rect = CGRect(x: 0, y: 0, width: width, height: height)
          context.setFillColor(CGColor(gray: 1, alpha: 1))
          context.fill(rect)
          context.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
          context.drawPDFPage(page)
          guard let pixels = context.makeImage() else { throw CocoaError(.fileReadCorruptFile) }
          return try read(pixels)
        }
        if !text.isEmpty { pages.append(text) }
      }
      return pages.joined(separator: "\n\n")
    }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw CocoaError(.fileReadCorruptFile) }
    var pages: [String] = []
    let count = CGImageSourceGetType(source) == "public.tiff" as CFString ? CGImageSourceGetCount(source) : 1
    for i in 0..<count {
      try Task.checkCancellation()
      let text = try autoreleasepool { () throws -> String in
        guard let pixels = CGImageSourceCreateThumbnailAtIndex(source, i, [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 8192,
        ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        return try read(pixels)
      }
      if !text.isEmpty { pages.append(text) }
    }
    return pages.joined(separator: "\n\n")
  }
}

// A desktop-level cover leaves Finder's preferences and running windows untouched.
@MainActor final class DesktopCover {
  static let shared = DesktopCover()
  private var covers: [NSWindow] = []
  func show() {
    hide()
    for screen in NSScreen.screens {
      let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
      window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
      window.ignoresMouseEvents = true
      window.backgroundColor = .windowBackgroundColor
      if let url = NSWorkspace.shared.desktopImageURL(for: screen), let image = NSImage(contentsOf: url) {
        let view = NSImageView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer?.contents = image
        view.layer?.contentsGravity = .resizeAspectFill
        view.layer?.masksToBounds = true
        window.contentView = view
      }
      window.setFrame(screen.frame, display: true)
      window.orderFrontRegardless()
      covers.append(window)
    }
  }
  func hide() {
    for window in covers { window.close() }
    covers.removeAll()
  }
}

extension ShotRecognition {
  private static let secrets: [NSRegularExpression] = [
    #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#,
    // Card numbers, IP addresses, and common key and token shapes.
    #"\b(?:\d[ -]?){13,19}\b"#, #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#,
    #"\b(?:sk|pk|rk)[-_][A-Za-z0-9_-]{8,}"#, #"\bgh[pousr]_[A-Za-z0-9]{16,}"#, #"\bAKIA[0-9A-Z]{12,}"#,
    #"\b(?=[A-Za-z0-9_-]*\d)(?=[A-Za-z0-9_-]*[A-Za-z])[A-Za-z0-9_-]{32,}"#,
    #"(?<=password[:=] )\S+"#,
  ].compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }

  /// The parts of a line of text that look private. It is a helper, not a guarantee.
  static func sensitive(in text: String) -> [Range<String.Index>] {
    let all = NSRange(text.startIndex..., in: text)
    var found = secrets.flatMap { $0.matches(in: text, range: all) }
    if let phones = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue) {
      found += phones.matches(in: text, range: all)
    }
    return found.compactMap { Range($0.range, in: text) }
  }

  /// Boxes, in top-left pixels, around private looking text.
  static func sensitiveAreas(_ pixels: CGImage) throws -> [CGRect] {
    let request = VNRecognizeTextRequest()
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: pixels).perform([request])
    let width = CGFloat(pixels.width)
    let height = CGFloat(pixels.height)
    return (request.results ?? []).flatMap { line -> [CGRect] in
      guard let text = line.topCandidates(1).first else { return [] }
      return sensitive(in: text.string).compactMap { range in
        guard let box = try? text.boundingBox(for: range)?.boundingBox else { return nil }
        let rect = CGRect(
          x: box.minX * width, y: (1 - box.maxY) * height, width: box.width * width,
          height: box.height * height)
        return rect.insetBy(dx: -rect.height * 0.15, dy: -rect.height * 0.12)
      }
    }
  }
}

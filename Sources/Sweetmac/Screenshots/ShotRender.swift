import AppKit

// MARK: - Rendering

enum ShotRenderer {
  /// The highest-resolution bitmap in `image`, at its native pixel size.
  static func bitmap(from image: NSImage) -> CGImage? {
    if let rep = image.representations.max(by: { $0.pixelsWide < $1.pixelsWide }),
      rep.pixelsWide > 0, rep.pixelsHigh > 0
    {
      if let bitmap = rep as? NSBitmapImageRep, let result = bitmap.cgImage { return result }
      var rect = CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh)
      if let result = rep.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
        return result
      }
    }
    return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
  }

  /// Flattens the document. Unless it is resized, one source pixel is always one output pixel.
  /// `unit` is the number of pixels per unit of padding, corner radius and shadow.
  static func render(_ source: CGImage, document: ShotDocument, unit: CGFloat = 1) -> CGImage? {
    guard var image = renderContent(source, document: document) else { return nil }
    if document.backdrop.background != nil {
      let layout = ShotBackdropLayout(
        content: CGSize(width: image.width, height: image.height), backdrop: document.backdrop,
        unit: unit)
      guard let framed = compose(image, backdrop: document.backdrop, layout: layout) else {
        return nil
      }
      image = framed
    }
    let size = scaled(CGSize(width: image.width, height: image.height), by: document.scale)
    if size.width == CGFloat(image.width), size.height == CGFloat(image.height) { return image }
    return resample(image, to: size)
  }

  static func scaled(_ size: CGSize, by scale: CGFloat) -> CGSize {
    CGSize(
      width: max((size.width * scale).rounded(), 1), height: max((size.height * scale).rounded(), 1))
  }

  private static func renderContent(_ source: CGImage, document: ShotDocument) -> CGImage? {
    let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
    guard let crop = ShotGeometry.cropRect(document.crop, in: bounds) else { return nil }
    if document.marks.isEmpty { return crop == bounds ? source : source.cropping(to: crop) }

    guard let context = makeContext(like: source, size: crop.size) else { return nil }
    // Match the document's top-left origin.
    context.translateBy(x: 0, y: crop.height)
    context.scaleBy(x: 1, y: -1)
    context.translateBy(x: -crop.minX, y: -crop.minY)
    context.interpolationQuality = .none
    drawImage(source, in: bounds, context: context)
    draw(document.layered, source: source, in: context)
    return context.makeImage()
  }

  static func makeContext(like source: CGImage, size: CGSize) -> CGContext? {
    func make(_ space: CGColorSpace, bits: Int) -> CGContext? {
      CGContext(
        data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: bits,
        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    if let space = source.colorSpace, space.model == .rgb,
      let context = make(space, bits: source.bitsPerComponent > 8 ? 16 : 8) ?? make(space, bits: 8)
    {
      return context
    }
    return make(CGColorSpace(name: CGColorSpace.sRGB)!, bits: 8)
  }

  /// Draws an image upright in a context whose origin is at the top left.
  static func drawImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
    context.saveGState()
    context.translateBy(x: rect.minX, y: rect.maxY)
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(origin: .zero, size: rect.size))
    context.restoreGState()
  }

  /// Draws marks in top-left pixel coordinates. The canvas and export share this.
  static func draw(_ marks: [ShotMark], source: CGImage, in context: CGContext) {
    let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
    for mark in marks where mark.kind == .pixelate { hide(mark, source: source, in: context) }
    // Overlapping spotlights light their combined area. Other marks stay bright on top.
    let lights = marks.filter { $0.kind == .spotlight }.map { rounded($0.frame, $0.width * 2) }
    if let first = lights.first, let dim = marks.last(where: { $0.kind == .spotlight })?.dim {
      let lit = lights.dropFirst().reduce(first) { $0.union($1) }
      context.saveGState()
      context.setFillColor(CGColor(gray: 0, alpha: dim))
      context.addPath(CGPath(rect: bounds, transform: nil).subtracting(lit))
      context.fillPath()
      context.restoreGState()
    }
    for mark in marks {
      if mark.kind == .magnify {
        magnify(mark, marks: marks, source: source, in: context)
      } else {
        draw(mark, in: context)
      }
    }
  }

  /// A round lens over the capture. It repeats every covering mark, so it can't reveal what they hide.
  private static func magnify(
    _ mark: ShotMark, marks: [ShotMark], source: CGImage, in context: CGContext
  ) {
    let lens = mark.frame
    guard mark.length >= 1 else { return }
    let spot = mark.sourceFrame
    let line = max(mark.width * 0.6, 1)
    context.saveGState()
    context.setStrokeColor(mark.color.nsColor.cgColor)
    context.setLineWidth(line)
    context.strokeEllipse(in: spot)
    let dx = mark.lensCenter.x - mark.start.x
    let dy = mark.lensCenter.y - mark.start.y
    let gap = hypot(dx, dy)
    if gap > mark.length * (1 + mark.magnification) {
      context.move(
        to: CGPoint(x: mark.start.x + dx / gap * mark.length, y: mark.start.y + dy / gap * mark.length))
      context.addLine(
        to: CGPoint(
          x: mark.lensCenter.x - dx / gap * lens.width / 2,
          y: mark.lensCenter.y - dy / gap * lens.width / 2))
      context.strokePath()
    }
    context.setShadow(offset: .zero, blur: line * 4, color: CGColor(gray: 0, alpha: 0.5))
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    context.fillEllipse(in: lens)
    context.restoreGState()

    context.saveGState()
    context.addEllipse(in: lens)
    context.clip()
    context.translateBy(x: mark.lensCenter.x, y: mark.lensCenter.y)
    context.scaleBy(x: mark.magnification, y: mark.magnification)
    context.translateBy(x: -mark.start.x, y: -mark.start.y)
    context.interpolationQuality = .none
    drawImage(
      source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height), context: context)
    for other in marks where other.kind == .pixelate { hide(other, source: source, in: context) }
    for other in marks where other.kind == .redact { draw(other, in: context) }
    context.restoreGState()

    context.saveGState()
    context.setStrokeColor(mark.color.nsColor.cgColor)
    context.setLineWidth(line)
    context.strokeEllipse(in: lens)
    context.restoreGState()
  }

  /// Replaces an area with something made from too little of it to read back.
  private static func hide(_ mark: ShotMark, source: CGImage, in context: CGContext) {
    let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
    for box in mark.lines.isEmpty ? [mark.frame] : mark.lines {
      guard let area = ShotGeometry.cropRect(box, in: bounds) else { continue }
      context.saveGState()
      defer { context.restoreGState() }
      context.setShouldAntialias(false)
      context.setBlendMode(.copy)
      if mark.hide == .erase {
        guard let color = ShotPixels.surroundings(of: area, in: source) else { continue }
        context.setFillColor(color)
        context.fill(area)
        continue
      }
      // A blur smooths the same averaged blocks, so it keeps no more detail than pixelation.
      let block = mark.hide == .blur ? mark.block * 1.5 : mark.block
      let grid = CGSize(
        width: max((area.width / block).rounded(), 1),
        height: max((area.height / block).rounded(), 1))
      guard let cropped = source.cropping(to: area), let blocks = resample(cropped, to: grid) else {
        continue
      }
      context.interpolationQuality = mark.hide == .blur ? .high : .none
      context.clip(to: area)
      drawImage(blocks, in: area, context: context)
    }
  }

  private static func draw(_ mark: ShotMark, in context: CGContext) {
    context.saveGState()
    defer { context.restoreGState() }
    let color = mark.color.nsColor.cgColor
    switch mark.kind {
    case .arrow where mark.arrow == .tapered && mark.bend == .zero:
      context.setFillColor(color)
      context.setStrokeColor(color)
      context.setLineJoin(.round)
      context.setLineWidth(mark.width * 0.2)
      context.addPath(ShotGeometry.arrow(from: mark.start, to: mark.end, width: mark.width))
      context.drawPath(using: .fillStroke)
    case .arrow, .line:
      context.setStrokeColor(color)
      context.setLineWidth(mark.width)
      context.setLineCap(.round)
      context.setLineJoin(.round)
      context.move(to: mark.start)
      context.addQuadCurve(to: mark.end, control: mark.control)
      context.strokePath()
      guard mark.kind == .arrow else { break }
      head(mark, at: mark.end, from: mark.control, in: context)
      if mark.arrow == .double { head(mark, at: mark.start, from: mark.control, in: context) }
    case .pen:
      guard let first = mark.points.first else { break }
      context.setStrokeColor(color)
      context.setLineWidth(mark.width)
      context.setLineCap(.round)
      context.setLineJoin(.round)
      context.move(to: first)
      // Curving through the midpoints smooths a jittery hand.
      for (a, b) in zip(mark.points, mark.points.dropFirst()) {
        context.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
      }
      context.addLine(to: mark.points[mark.points.count - 1])
      context.strokePath()
    case .ruler:
      ruler(mark, in: context)
    case .highlight:
      context.setBlendMode(mark.isOnDark ? .screen : .multiply)
      context.setFillColor(color.copy(alpha: 0.4) ?? color)
      // One path, so lines that touch don't double up.
      let boxes = (mark.lines.isEmpty ? [mark.frame] : mark.lines)
        .map { rounded($0, min($0.height * 0.15, mark.width * 1.5)) }
      context.addPath(boxes.dropFirst().reduce(boxes[0]) { $0.union($1) })
      context.fillPath()
    case .step:
      context.setFillColor(color)
      context.fillEllipse(in: mark.frame)
      let digits = String(mark.number)
      let label = NSAttributedString(
        string: digits,
        attributes: [
          .font: NSFont.systemFont(
            ofSize: mark.radius * (digits.count < 3 ? 1.15 : 0.85), weight: .bold),
          .foregroundColor: mark.contrast,
        ])
      let size = label.size()
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
      label.draw(at: CGPoint(x: mark.start.x - size.width / 2, y: mark.start.y - size.height / 2))
      NSGraphicsContext.restoreGraphicsState()
    case .pixelate, .spotlight, .magnify: break  // Drawn by the caller.
    case .rectangle:
      let frame = mark.frame
      let radius = min(mark.width, frame.width / 2, frame.height / 2)
      context.setStrokeColor(color)
      context.setLineWidth(mark.width)
      context.addPath(
        mark.oval
          ? CGPath(ellipseIn: frame, transform: nil)
          : CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
      if mark.filled {
        context.setFillColor(color)
        context.drawPath(using: .fillStroke)
      } else {
        context.strokePath()
      }
    case .redact:
      // Snapped outward with no antialiasing, so no edge pixel keeps any original content.
      context.setShouldAntialias(false)
      context.setBlendMode(.copy)
      context.setFillColor(NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1).cgColor)
      context.fill(mark.frame.integral)
    case .text:
      if mark.filled {
        let plate = mark.frame.insetBy(dx: -mark.width * 1.6, dy: -mark.width * 0.6)
        context.setFillColor(color)
        context.addPath(rounded(plate, mark.width * 1.6))
        context.fillPath()
      }
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
      mark.attributedText.draw(at: mark.start)
      NSGraphicsContext.restoreGraphicsState()
    }
  }

  private static func head(_ mark: ShotMark, at tip: CGPoint, from: CGPoint, in context: CGContext) {
    let angle = atan2(tip.y - from.y, tip.x - from.x)
    let size = min(mark.width * 4, max(mark.length * 0.5, 1))
    func wing(_ turn: CGFloat) -> CGPoint {
      CGPoint(x: tip.x - cos(angle + turn) * size, y: tip.y - sin(angle + turn) * size)
    }
    context.move(to: wing(0.55))
    context.addLine(to: tip)
    context.addLine(to: wing(-0.55))
    context.strokePath()
  }

  /// A dimension line with end ticks and its length on a plate.
  private static func ruler(_ mark: ShotMark, in context: CGContext) {
    guard mark.length > 0 else { return }
    let line = max(mark.width * 0.45, 1)
    let across = CGVector(
      dx: -(mark.end.y - mark.start.y) / mark.length * mark.width * 1.6,
      dy: (mark.end.x - mark.start.x) / mark.length * mark.width * 1.6)
    context.setStrokeColor(mark.color.nsColor.cgColor)
    context.setLineWidth(line)
    context.move(to: mark.start)
    context.addLine(to: mark.end)
    for point in [mark.start, mark.end] {
      context.move(to: CGPoint(x: point.x - across.dx, y: point.y - across.dy))
      context.addLine(to: CGPoint(x: point.x + across.dx, y: point.y + across.dy))
    }
    context.strokePath()
    let label = NSAttributedString(
      string: mark.measurement,
      attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: mark.width * 2.8, weight: .semibold),
        .foregroundColor: mark.contrast,
      ])
    let size = label.size()
    let center = CGPoint(x: (mark.start.x + mark.end.x) / 2, y: (mark.start.y + mark.end.y) / 2)
    var plate = CGRect(
      x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width,
      height: size.height
    ).insetBy(dx: -mark.width, dy: -mark.width * 0.3)
    // A span too short to hold its label carries it alongside.
    if mark.length < plate.width * 1.4 {
      let level = abs(mark.end.x - mark.start.x) > abs(mark.end.y - mark.start.y)
      plate = plate.offsetBy(
        dx: level ? 0 : plate.width / 2 + mark.width * 2,
        dy: level ? plate.height / 2 + mark.width * 2 : 0)
    }
    context.setFillColor(mark.color.nsColor.cgColor)
    context.addPath(rounded(plate, plate.height * 0.3))
    context.fillPath()
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    label.draw(at: CGPoint(x: plate.midX - size.width / 2, y: plate.midY - size.height / 2))
    NSGraphicsContext.restoreGraphicsState()
  }
}

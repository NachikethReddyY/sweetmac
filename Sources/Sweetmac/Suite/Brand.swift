import AppKit

enum Brand {
  /// The menu bar item: a dark capsule holding the S and, with Reminders on, the timer.
  static func menuPill(time: String?, timer: Bool) -> NSImage {
    let mark = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
      menuIcon().draw(in: rect)
      NSColor.white.set()
      rect.fill(using: .sourceAtop)
      return true
    }
    let text = (time ?? "") as NSString
    let font: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
      .foregroundColor: NSColor.white,
    ]
    let glyph = time == nil && timer
      ? NSImage(systemSymbolName: "timer", accessibilityDescription: "Timers")?.withSymbolConfiguration(
        .init(pointSize: 12, weight: .semibold).applying(.init(paletteColors: [.white])))
      : nil
    let extra = time != nil ? ceil(text.size(withAttributes: font).width) : glyph?.size.width ?? 0
    let size = NSSize(width: 34 + (extra > 0 ? extra + 8 : 0), height: 22)
    let image = NSImage(size: size, flipped: false) { rect in
      NSColor.black.withAlphaComponent(0.55).setFill()
      NSBezierPath(roundedRect: rect, xRadius: 11, yRadius: 11).fill()
      mark.draw(in: NSRect(x: 8, y: 2, width: 18, height: 18))
      if time != nil {
        text.draw(at: NSPoint(x: 32, y: (22 - text.size(withAttributes: font).height) / 2), withAttributes: font)
      } else if let glyph {
        glyph.draw(in: NSRect(x: 32, y: (22 - glyph.size.height) / 2, width: glyph.size.width, height: glyph.size.height))
      }
      return true
    }
    image.accessibilityDescription = time.map { "Sweetmac, next timer in \($0)" } ?? "Sweetmac"
    return image
  }

  // The app icon's two mirrored ribbon ends and center fold, without the colored tile.
  static func menuIcon() -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { bounds in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      context.translateBy(x: bounds.midX, y: bounds.midY)
      context.scaleBy(x: 0.026, y: 0.026)
      context.translateBy(x: -512, y: -512)
      let ribbon = CGMutablePath()
      ribbon.move(to: CGPoint(x: 302, y: 499))
      ribbon.addCurve(
        to: CGPoint(x: 412, y: 280), control1: CGPoint(x: 242, y: 402),
        control2: CGPoint(x: 307, y: 318))
      ribbon.addLine(to: CGPoint(x: 606, y: 210))
      ribbon.addCurve(
        to: CGPoint(x: 707, y: 256), control1: CGPoint(x: 650, y: 194),
        control2: CGPoint(x: 695, y: 218))
      ribbon.addCurve(
        to: CGPoint(x: 657, y: 352), control1: CGPoint(x: 719, y: 294),
        control2: CGPoint(x: 699, y: 337))
      ribbon.addLine(to: CGPoint(x: 362, y: 460))
      ribbon.addQuadCurve(to: CGPoint(x: 302, y: 499), control: CGPoint(x: 317, y: 476))
      ribbon.closeSubpath()
      context.setFillColor(NSColor.black.withAlphaComponent(0.68).cgColor)
      context.move(to: CGPoint(x: 302, y: 499))
      context.addQuadCurve(to: CGPoint(x: 291, y: 398), control: CGPoint(x: 275, y: 455))
      context.addLine(to: CGPoint(x: 686, y: 510))
      context.addQuadCurve(to: CGPoint(x: 741, y: 613), control: CGPoint(x: 747, y: 528))
      context.addLine(to: CGPoint(x: 719, y: 650))
      context.addLine(to: CGPoint(x: 350, y: 550))
      context.addQuadCurve(to: CGPoint(x: 302, y: 499), control: CGPoint(x: 318, y: 540))
      context.fillPath()
      context.setFillColor(NSColor.black.cgColor)
      context.addPath(ribbon)
      context.fillPath()
      context.translateBy(x: 1024, y: 1024)
      context.rotate(by: .pi)
      context.addPath(ribbon)
      context.fillPath()
      return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "Sweetmac"
    return image
  }
}

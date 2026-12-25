import AppKit

enum Brand {
  /// The menu bar item: the S alone, or in a dark capsule beside the time while a timer runs.
  /// A diamond with soft corners, so a running focus session is told apart from a reminder.
  static func diamond(in rect: NSRect) -> NSBezierPath {
    let side = min(rect.width, rect.height) * 0.62
    let path = NSBezierPath(
      roundedRect: NSRect(x: -side / 2, y: -side / 2, width: side, height: side), xRadius: side * 0.22,
      yRadius: side * 0.22)
    var turn = AffineTransform(translationByX: rect.midX, byY: rect.midY)
    turn.rotate(byDegrees: 45)
    path.transform(using: turn)
    return path
  }

  /// What the menu bar item shows: one thing at a time.
  static func menu(focus: String?, reminder: String?) -> (text: String?, label: String, focusing: Bool) {
    if let focus { return (focus, "Sweetmac, focusing, \(focus) left", true) }
    if let reminder { return (reminder, "Sweetmac, next timer in \(reminder)", false) }
    return (nil, "Sweetmac", false)
  }

  static func menuPill(time: String?, label: String = "Sweetmac", focusing: Bool = false) -> NSImage {
    guard let time else { return menuIcon() }
    let mark = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
      if focusing {
        NSColor.white.setFill()
        diamond(in: rect).fill()
        return true
      }
      menuIcon().draw(in: rect)
      NSColor.white.set()
      rect.fill(using: .sourceAtop)
      return true
    }
    let text = time as NSString
    let font: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
      .foregroundColor: NSColor.white,
    ]
    let size = NSSize(width: 42 + ceil(text.size(withAttributes: font).width), height: 22)
    let image = NSImage(size: size, flipped: false) { rect in
      NSColor.black.withAlphaComponent(0.55).setFill()
      NSBezierPath(roundedRect: rect, xRadius: 11, yRadius: 11).fill()
      mark.draw(in: NSRect(x: 8, y: 2, width: 18, height: 18))
      text.draw(at: NSPoint(x: 32, y: (22 - text.size(withAttributes: font).height) / 2), withAttributes: font)
      return true
    }
    image.accessibilityDescription = label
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

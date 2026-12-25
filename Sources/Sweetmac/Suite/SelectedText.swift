import ApplicationServices
import AppKit

/// The text selected in the app in front, and what can be read in it.
enum SelectedText {
  /// Read through Accessibility, so the clipboard is left alone. Apps that don't share their
  /// selection give nothing, and neither do password fields.
  static func read() -> String? {
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid()
    else { return nil }
    let application = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(application, 0.15)
    guard let field = value(application, kAXFocusedUIElementAttribute), CFGetTypeID(field) == AXUIElementGetTypeID()
    else { return nil }
    let element = field as! AXUIElement
    AXUIElementSetMessagingTimeout(element, 0.15)
    guard value(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
      let text = value(element, kAXSelectedTextAttribute) as? String
    else { return nil }
    let kept = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return kept.isEmpty || kept.count > 50_000 ? nil : kept
  }

  private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var found: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, attribute as CFString, &found) == .success ? found : nil
  }

  /// A file or folder the text names in full.
  static func file(in text: String) -> URL? {
    guard text.hasPrefix("/") || text.hasPrefix("~/"), !text.contains(where: \.isNewline) else { return nil }
    let path = (text as NSString).expandingTildeInPath
    return path != "/" && FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
  }

  /// The first date still to come.
  static func event(in text: String, now: Date = Date()) -> (start: Date, end: Date)? {
    let part = String(text.prefix(2_000))
    let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
    let matches = detector?.matches(in: part, range: NSRange(part.startIndex..., in: part)) ?? []
    guard let match = matches.first(where: { ($0.date ?? .distantPast) > now }), let start = match.date else { return nil }
    return (start, start.addingTimeInterval(match.duration > 0 ? match.duration : 3600))
  }

  /// An event file, which Calendar opens without Sweetmac needing access to your calendars.
  static func calendarFile(title: String, notes: String, start: Date, end: Date, now: Date = Date()) -> String {
    let stamp = DateFormatter()
    stamp.locale = Locale(identifier: "en_US_POSIX")
    stamp.timeZone = TimeZone(identifier: "UTC")
    stamp.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
    func plain(_ text: String) -> String {
      text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;")
        .replacingOccurrences(of: ",", with: "\\,").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        .joined(separator: "\\n")
    }
    return [
      "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Sweetmac//Quick Find//EN", "BEGIN:VEVENT",
      "UID:\(UUID().uuidString)", "DTSTAMP:\(stamp.string(from: now))", "DTSTART:\(stamp.string(from: start))",
      "DTEND:\(stamp.string(from: end))", "SUMMARY:\(plain(title))", "DESCRIPTION:\(plain(notes))",
      "END:VEVENT", "END:VCALENDAR", "",
    ].joined(separator: "\r\n")
  }
}

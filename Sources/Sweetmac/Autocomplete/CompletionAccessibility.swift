import AppKit
import ApplicationServices
import Carbon

/// Reads the focused field of the app in front, and only as far back as the model needs.
@MainActor final class AccessibilityCompletionSource: CompletionSource {
  /// Electron apps build their Accessibility tree only when asked, once.
  private var asked: pid_t = 0

  func read(allowing: (String?) -> Bool) -> CompletionContext? {
    guard !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
          let app = NSWorkspace.shared.frontmostApplication,
          app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
          allowing(app.bundleIdentifier)
    else { return nil }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.1)
    if asked != app.processIdentifier {
      asked = app.processIdentifier
      _ = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }
    guard let value = attribute(root, kAXFocusedUIElementAttribute),
          CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    let field = value as! AXUIElement
    AXUIElementSetMessagingTimeout(field, 0.1)
    let role = attribute(field, kAXRoleAttribute) as? String ?? ""
    guard ["AXTextField", "AXTextArea", "AXComboBox"].contains(role),
          attribute(field, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
          // Terminals inside editors.
          (attribute(field, kAXDescriptionAttribute) as? String)?.hasPrefix("Terminal") != true
    else { return nil }
    var range = CFRange()
    guard let selected = attribute(field, kAXSelectedTextRangeAttribute), CFGetTypeID(selected) == AXValueGetTypeID(),
          AXValueGetValue(selected as! AXValue, .cfRange, &range), range.location > 0
    else { return nil }
    let start = max(0, range.location - CompletionText.contextLimit - 100)
    guard let before = text(field, CFRange(location: start, length: range.location - start)) else { return nil }
    var context = CompletionContext(bundleID: app.bundleIdentifier, field: Int(bitPattern: CFHash(field)), before: before)
    context.after = text(field, CFRange(location: range.location, length: 1)) ?? ""
    context.hasSelection = range.length > 0
    context.fieldFrame = frame(field)
    context.caret = caret(field, at: range.location, before: before, inside: context.fieldFrame).map(Self.flipped)
    context.fieldFrame = context.fieldFrame.map(Self.flipped)
    return context
  }

  private func caret(_ field: AXUIElement, at location: Int, before: String, inside: CGRect?) -> CGRect? {
    func sane(_ rect: CGRect?) -> CGRect? {
      guard let rect, rect.height > 4, rect.height < 200 else { return nil }
      if let inside, !inside.insetBy(dx: -20, dy: -20).contains(CGPoint(x: rect.minX, y: rect.midY)) { return nil }
      return rect
    }
    func bounds(_ range: CFRange) -> CGRect? {
      var range = range
      guard let wanted = AXValueCreate(.cfRange, &range) else { return nil }
      return sane(rect(field, kAXBoundsForRangeParameterizedAttribute, wanted))
    }
    if let exact = bounds(CFRange(location: location, length: 0)) { return exact }
    // Many apps only place whole characters: take the end of the one before.
    if let last = before.last, !last.isNewline {
      let length = last.utf16.count
      if let previous = bounds(CFRange(location: location - length, length: length)) {
        return CGRect(x: previous.maxX, y: previous.minY, width: 1, height: previous.height)
      }
    }
    // Web views speak of text markers instead.
    guard let marker = attribute(field, "AXSelectedTextMarkerRange") else { return nil }
    return sane(rect(field, "AXBoundsForTextMarkerRange", marker))
  }

  private func rect(_ element: AXUIElement, _ key: String, _ argument: CFTypeRef) -> CGRect? {
    var result: CFTypeRef?
    var rect = CGRect.zero
    guard AXUIElementCopyParameterizedAttributeValue(element, key as CFString, argument, &result) == .success,
          let result, CFGetTypeID(result) == AXValueGetTypeID(), AXValueGetValue(result as! AXValue, .cgRect, &rect)
    else { return nil }
    return rect
  }

  private func text(_ field: AXUIElement, _ range: CFRange) -> String? {
    var range = range
    var result: CFTypeRef?
    if let wanted = AXValueCreate(.cfRange, &range),
       AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString, wanted, &result) == .success {
      return result as? String
    }
    guard let value = attribute(field, kAXValueAttribute) as? NSString, value.length < 200_000,
          range.location + range.length <= value.length else { return nil }
    return value.substring(with: NSRange(location: range.location, length: range.length))
  }

  private func frame(_ element: AXUIElement) -> CGRect? {
    var position = CGPoint.zero, size = CGSize.zero
    guard let at = attribute(element, kAXPositionAttribute), let extent = attribute(element, kAXSizeAttribute),
          CFGetTypeID(at) == AXValueGetTypeID(), CFGetTypeID(extent) == AXValueGetTypeID(),
          AXValueGetValue(at as! AXValue, .cgPoint, &position), AXValueGetValue(extent as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: position, size: size)
  }

  /// Accessibility counts down from the top of the main display; AppKit counts up.
  private static func flipped(_ rect: CGRect) -> CGRect {
    CGRect(x: rect.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - rect.maxY, width: rect.width, height: rect.height)
  }

  private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
  }
}

import AppKit
import Carbon.HIToolbox

/// Only paste back into the editable control that had focus before the shelf opened.
struct PasteTarget {
  private let pid: pid_t
  private let field: AXUIElement

  static func focused() -> PasteTarget? {
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
          app.processIdentifier != getpid() else { return nil }
    let pid = app.processIdentifier
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 0.15)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &value) == .success,
          let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    let field = value as! AXUIElement
    AXUIElementSetMessagingTimeout(field, 0.15)
    func attribute(_ key: String) -> AnyObject? {
      var result: CFTypeRef?
      AXUIElementCopyAttributeValue(field, key as CFString, &result)
      return result
    }
    func writable(_ key: String) -> Bool {
      var settable = DarwinBoolean(false)
      return AXUIElementIsAttributeSettable(field, key as CFString, &settable) == .success && settable.boolValue
    }
    let role = attribute(kAXRoleAttribute) as? String
    guard attribute(kAXEnabledAttribute) as? Bool != false,
          attribute(kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
          attribute("AXEditable") as? Bool == true || writable(kAXSelectedTextAttribute)
            || ([kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role ?? "") && writable(kAXValueAttribute))
    else { return nil }
    return PasteTarget(pid: pid, field: field)
  }

  /// Where the caret is, in AppKit's coordinates, if the field will say.
  func caretRect() -> CGRect? {
    var value: CFTypeRef?
    var range = CFRange()
    guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
          let value, CFGetTypeID(value) == AXValueGetTypeID(),
          AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
    func bounds(_ range: CFRange) -> CGRect? {
      var range = range
      var result: CFTypeRef?
      var rect = CGRect.zero
      guard let wanted = AXValueCreate(.cfRange, &range),
            AXUIElementCopyParameterizedAttributeValue(
              field, kAXBoundsForRangeParameterizedAttribute as CFString, wanted, &result) == .success,
            let result, CFGetTypeID(result) == AXValueGetTypeID(),
            AXValueGetValue(result as! AXValue, .cgRect, &rect), rect.height > 4, rect.height < 200
      else { return nil }
      return rect
    }
    // Many apps only place whole characters: take the end of the one before.
    let exact = bounds(CFRange(location: range.location, length: 0))
    let previous = exact == nil && range.location > 0 ? bounds(CFRange(location: range.location - 1, length: 1)) : nil
    guard let rect = exact ?? previous.map({ CGRect(x: $0.maxX, y: $0.minY, width: 1, height: $0.height) })
    else { return nil }
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
  }

  func pasteIfStillFocused(changeCount: Int) {
    guard let current = Self.focused(), current.pid == pid, CFEqual(current.field, field),
          NSPasteboard.general.changeCount == changeCount,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
          let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
    else { return }
    down.flags = .maskCommand
    up.flags = .maskCommand
    down.postToPid(pid)
    up.postToPid(pid)
  }
}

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

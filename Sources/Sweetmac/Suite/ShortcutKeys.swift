import Carbon.HIToolbox
import Combine
import SwiftUI

/// Every global shortcut lets go while one is being recorded. Otherwise pressing keys another
/// feature holds would run it, and the field would never see them.
@MainActor enum ShortcutKeys {
  static func suspend() {
    ClipboardShortcut.shared.suspend()
    NotesController.shared.suspendShortcut()
    ShotShortcuts.shared.suspend()
    RemindersController.shared.suspendShortcut()
    FocusController.shared.suspendShortcut()
    FloatController.shared.suspendShortcuts()
    OrbitController.shared.suspendShortcut()
    DesktopShortcuts.shared.suspend()
    WindowShortcuts.shared.suspend()
    DictationShortcuts.shared.suspend()
  }

  static func resume() {
    ClipboardShortcut.shared.resume()
    NotesController.shared.resumeShortcut()
    ShotShortcuts.shared.resume()
    RemindersController.shared.resumeShortcut()
    FocusController.shared.resumeShortcut()
    FloatController.shared.resumeShortcuts()
    OrbitController.shared.resumeShortcut()
    DesktopShortcuts.shared.resume()
    WindowShortcuts.shared.resume()
    DictationShortcuts.shared.resume()
  }
}

/// The keys that bring up the clipboard history.
@MainActor final class ClipboardShortcut: ObservableObject {
  static let shared = ClipboardShortcut()
  static let standard = NoteShortcut(key: UInt32(kVK_ANSI_V), flags: UInt32(cmdKey | shiftKey), label: "⇧⌘V")

  @Published private(set) var key: NoteShortcut
  @Published private(set) var problem: String?
  private let defaults: UserDefaults
  private var hotKey: EventHotKeyRef?
  private var enabled = false

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    key =
      defaults.data(forKey: "clipboardShortcut").flatMap { try? JSONDecoder().decode(NoteShortcut.self, from: $0) }
      ?? Self.standard
  }

  /// False when another app holds the keys.
  @discardableResult func setEnabled(_ on: Bool) -> Bool {
    enabled = on
    suspend()
    return on ? resume() : true
  }

  private func claim(_ value: NoteShortcut) -> EventHotKeyRef? {
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(
      value.key, value.flags, EventHotKeyID(signature: 0x5357_4D43, id: 1), GetApplicationEventTarget(), 0, &ref)
    return status == noErr ? ref : nil
  }

  func register(_ value: NoteShortcut) {
    if enabled {
      let ref = value == key && hotKey != nil ? hotKey : claim(value)
      guard let ref else {
        problem = "\(value.label) is already in use. Choose another shortcut."
        return
      }
      if ref != hotKey { suspend() }
      hotKey = ref
    }
    problem = nil
    key = value
    defaults.set(try? JSONEncoder().encode(value), forKey: "clipboardShortcut")
  }

  func suspend() {
    if let hotKey { UnregisterEventHotKey(hotKey) }
    hotKey = nil
  }

  @discardableResult func resume() -> Bool {
    guard enabled, hotKey == nil else { return true }
    hotKey = claim(key)
    problem = hotKey == nil ? "\(key.label) is already in use. Choose another shortcut." : nil
    return hotKey != nil
  }
}

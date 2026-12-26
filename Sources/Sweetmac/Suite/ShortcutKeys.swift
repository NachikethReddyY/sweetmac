import Carbon.HIToolbox
import Combine
import SwiftUI

/// Every global shortcut lets go while one is being recorded. Otherwise pressing keys another
/// feature holds would run it, and the field would never see them.
@MainActor enum ShortcutKeys {
  static func suspend() {
    GlobalShortcut.clipboard.suspend()
    GlobalShortcut.clipCycle.suspend()
    GlobalShortcut.find.suspend()
    GlobalShortcut.skyHigh.suspend()
    GlobalShortcut.appRing.suspend()
    AppShortcuts.shared.suspend()
    NotesController.shared.suspendShortcut()
    ShotShortcuts.shared.suspend()
    RemindersController.shared.suspendShortcut()
    FocusController.shared.suspendShortcut()
    BackdropController.shared.suspendShortcuts()
    FloatController.shared.suspendShortcuts()
    OrbitController.shared.suspendShortcut()
    DesktopShortcuts.shared.suspend()
    WindowShortcuts.shared.suspend()
    DictationShortcuts.shared.suspend()
    AppKeys.shared.suspend()
  }

  static func resume() {
    GlobalShortcut.clipboard.resume()
    GlobalShortcut.clipCycle.resume()
    GlobalShortcut.find.resume()
    GlobalShortcut.skyHigh.resume()
    GlobalShortcut.appRing.resume()
    AppShortcuts.shared.resume()
    NotesController.shared.resumeShortcut()
    ShotShortcuts.shared.resume()
    RemindersController.shared.resumeShortcut()
    FocusController.shared.resumeShortcut()
    BackdropController.shared.resumeShortcuts()
    FloatController.shared.resumeShortcuts()
    OrbitController.shared.resumeShortcut()
    DesktopShortcuts.shared.resume()
    WindowShortcuts.shared.resume()
    DictationShortcuts.shared.resume()
    AppKeys.shared.resume()
  }
}

/// Keys that bring up one thing from anywhere: the clipboard history, Quick Find or Sky High.
@MainActor final class GlobalShortcut: ObservableObject {
  static let clipboard = GlobalShortcut(
    id: 1, name: "clipboardShortcut",
    standard: NoteShortcut(key: UInt32(kVK_ANSI_V), flags: UInt32(cmdKey | shiftKey), label: "⇧⌘V"))
  static let clipCycleID: UInt32 = 66
  static let clipCycle = GlobalShortcut(
    id: clipCycleID, name: "clipCycleShortcut",
    standard: NoteShortcut(key: UInt32(kVK_ANSI_V), flags: UInt32(controlKey | cmdKey), label: "⌃⌘V"))
  static let findID: UInt32 = 63
  static let find = GlobalShortcut(
    id: findID, name: "findShortcut",
    standard: NoteShortcut(key: UInt32(kVK_ANSI_Q), flags: UInt32(controlKey | optionKey), label: "⌃⌥Q"))
  static let skyHighID: UInt32 = 64
  static let skyHigh = GlobalShortcut(
    id: skyHighID, name: "skyHighShortcut",
    standard: NoteShortcut(key: UInt32(kVK_ANSI_A), flags: UInt32(controlKey | optionKey), label: "⌃⌥A"))
  static let appRingID: UInt32 = 65
  static let appRing = GlobalShortcut(
    id: appRingID, name: "appRingShortcut",
    standard: NoteShortcut(key: UInt32(kVK_ANSI_W), flags: UInt32(controlKey | optionKey), label: "⌃⌥W"))

  @Published private(set) var key: NoteShortcut
  @Published private(set) var problem: String?
  private let id: UInt32
  private let name: String
  private let defaults: UserDefaults
  private var hotKey: EventHotKeyRef?
  private var enabled = false

  /// An event tap in front of Carbon can leave this chord for its registered shortcut.
  func claims(key code: Int, flags: CGEventFlags) -> Bool {
    guard hotKey != nil, code == Int(key.key) else { return false }
    let mapping: [(CGEventFlags, Int)] = [
      (.maskCommand, cmdKey), (.maskAlternate, optionKey), (.maskControl, controlKey), (.maskShift, shiftKey),
    ]
    let modifiers = mapping.reduce(UInt32(0)) { result, pair in
      flags.contains(pair.0) ? result | UInt32(pair.1) : result
    }
    return modifiers == key.flags
  }

  init(id: UInt32, name: String, standard: NoteShortcut, defaults: UserDefaults = .standard) {
    self.id = id
    self.name = name
    self.defaults = defaults
    key =
      defaults.data(forKey: name).flatMap { try? JSONDecoder().decode(NoteShortcut.self, from: $0) } ?? standard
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
      value.key, value.flags, EventHotKeyID(signature: 0x5357_4D43, id: id), GetApplicationEventTarget(), 0, &ref)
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
    defaults.set(try? JSONEncoder().encode(value), forKey: name)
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

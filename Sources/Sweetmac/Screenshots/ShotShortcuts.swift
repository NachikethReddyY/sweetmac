import Carbon.HIToolbox
import SwiftUI

enum ShotCommand: String, CaseIterable, Identifiable {
  case area, window, display, scroll, text, record, history, launcher
  var id: Self { self }
  var mode: ShotMode? {
    switch self {
    case .area: .area
    case .window: .window
    case .display: .display
    case .scroll: .scroll
    case .text: .text
    case .record, .history, .launcher: nil
    }
  }
  var title: String {
    switch self {
    case .launcher: "Capture and Recording Tools"
    case .record: "Start or Stop Recording"
    case .history: "Capture History"
    default: mode?.rawValue ?? "Capture"
    }
  }
  /// Identifies the global shortcut in the app's hot key handler.
  var hotKeyID: UInt32 { 10 + UInt32(Self.allCases.firstIndex(of: self)!) }
  init?(hotKeyID: UInt32) {
    guard let match = Self.allCases.first(where: { $0.hotKeyID == hotKeyID }) else { return nil }
    self = match
  }
  /// The area key predates the others, so it keeps its original name.
  var defaultsKey: String { self == .area ? "shotShortcut" : "shotShortcut." + rawValue }

  /// ⌃⌥3 and ⌃⌥4 follow the macOS order: whole screen, then area.
  var standard: NoteShortcut {
    let (key, digit) =
      switch self {
      case .display: (kVK_ANSI_3, "3")
      case .area: (kVK_ANSI_4, "4")
      case .window: (kVK_ANSI_5, "5")
      case .scroll: (kVK_ANSI_6, "6")
      case .text: (kVK_ANSI_7, "7")
      case .record: (kVK_ANSI_8, "8")
      case .history: (kVK_ANSI_9, "9")
      case .launcher: (kVK_ANSI_8, "8")
      }
    let modifiers = controlKey | optionKey | (self == .launcher ? shiftKey : 0)
    return NoteShortcut(key: UInt32(key), flags: UInt32(modifiers),
      label: (self == .launcher ? "⌃⌥⇧" : "⌃⌥") + digit)
  }
}

@MainActor final class ShotShortcuts: ObservableObject {
  static let shared = ShotShortcuts()
  /// A command without an entry has no shortcut.
  @Published private(set) var keys: [ShotCommand: NoteShortcut] = [:]
  @Published private(set) var problems: [ShotCommand: String] = [:]
  private var refs: [ShotCommand: EventHotKeyRef] = [:]
  private var enabled = false
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    for command in ShotCommand.allCases {
      // Empty data records a shortcut the person removed.
      if let data = defaults.data(forKey: command.defaultsKey) {
        keys[command] = try? JSONDecoder().decode(NoteShortcut.self, from: data)
      } else if !keys.values.contains(where: { Self.same($0, command.standard) }) {
        keys[command] = command.standard
      }
    }
  }

  private static func same(_ a: NoteShortcut, _ b: NoteShortcut) -> Bool {
    a.key == b.key && a.flags == b.flags
  }

  func setEnabled(_ on: Bool) {
    suspend()
    enabled = on
    if on { resume() }
  }

  /// Lets a shortcut field see keys that would otherwise start a capture.
  func suspend() {
    for ref in refs.values { UnregisterEventHotKey(ref) }
    refs = [:]
  }

  func resume() {
    guard enabled else { return }
    for command in ShotCommand.allCases where refs[command] == nil {
      guard let key = keys[command] else { continue }
      problems[command] = register(key, for: command) ? nil : "\(key.label) is used by another app."
    }
  }

  private func register(_ key: NoteShortcut, for command: ShotCommand) -> Bool {
    var ref: EventHotKeyRef?
    guard
      RegisterEventHotKey(
        key.key, key.flags, EventHotKeyID(signature: 0x5357_4D43, id: command.hotKeyID),
        GetApplicationEventTarget(), 0, &ref) == noErr
    else { return false }
    refs[command] = ref
    return true
  }

  /// Pass nil to remove the shortcut. A key that can't be used leaves the current one in place.
  func set(_ key: NoteShortcut?, for command: ShotCommand) {
    if let key, let other = keys.first(where: { $0.key != command && Self.same($0.value, key) }) {
      problems[command] = "\(key.label) is used by \(other.key.title)."
      return
    }
    if let ref = refs.removeValue(forKey: command) { UnregisterEventHotKey(ref) }
    if let key, enabled, !register(key, for: command) {
      if let old = keys[command] { _ = register(old, for: command) }
      problems[command] = "\(key.label) is used by another app."
      return
    }
    keys[command] = key
    problems[command] = nil
    defaults.set(key.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: command.defaultsKey)
  }

  func reset() {
    suspend()
    for command in ShotCommand.allCases {
      defaults.removeObject(forKey: command.defaultsKey)
      keys[command] = command.standard
    }
    problems = [:]
    resume()
  }
}

/// Click, then press the new keys. Delete removes the shortcut and Escape cancels.
struct ShotShortcutField: View {
  let command: ShotCommand
  @ObservedObject private var shortcuts = ShotShortcuts.shared
  @State private var monitor: Any?
  @State private var hover = false

  var body: some View {
    Button {
      if monitor == nil { record() } else { stop() }
    } label: {
      Text(monitor != nil ? "Press keys…" : shortcuts.keys[command]?.label ?? "Add Shortcut")
        .font(.system(size: 11, weight: .medium)).monospacedDigit().lineLimit(1)
        .foregroundStyle(
          shortcuts.problems[command] != nil
            ? AnyShapeStyle(.red)
            : monitor != nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .padding(.horizontal, 9).frame(height: 22)
        .background(.primary.opacity(hover || monitor != nil ? 0.09 : 0.045), in: Capsule())
        .contentShape(Capsule())
    }.buttonStyle(.plain).onHover { hover = $0 }
      .help(shortcuts.problems[command] ?? "Click to change. Delete removes it. Escape cancels.")
      .accessibilityLabel("Shortcut for \(command.title)")
      .accessibilityValue(shortcuts.keys[command]?.label ?? "None")
      .contextMenu {
        Button("Use \(command.standard.label)") { shortcuts.set(command.standard, for: command) }
        Button("Remove Shortcut") { shortcuts.set(nil, for: command) }
      }
      .onDisappear { stop() }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
        _ in stop()
      }
  }

  private func stop() {
    guard let monitor else { return }
    NSEvent.removeMonitor(monitor)
    self.monitor = nil
    ShortcutKeys.resume()
  }

  private func record() {
    ShortcutKeys.suspend()
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
      // Clicking anywhere else ends this field before another one starts.
      if event.type == .leftMouseDown {
        DispatchQueue.main.async { stop() }
        return event
      }
      let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
      if plain, event.keyCode == kVK_Escape {
        stop()
      } else if plain, event.keyCode == kVK_Delete {
        stop()
        shortcuts.set(nil, for: command)
      } else if let key = NoteShortcut.from(event) {
        stop()
        shortcuts.set(key, for: command)
      } else {
        NSSound.beep()
      }
      return nil
    }
  }
}

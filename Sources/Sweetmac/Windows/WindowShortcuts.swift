import Carbon.HIToolbox
import Combine
import SwiftUI

/// A place and size of your own, as shares of the screen.
struct CustomSize: Codable, Identifiable, Equatable {
  var id = UUID()
  var name = "My Size"
  var width = 0.6
  var height = 1.0
  /// 0 is left or top, 0.5 the middle, 1 right or bottom.
  var x = 0.5
  var y = 0.5

  /// The window in an area that counts up from the bottom, with the same spacing as the rest.
  func frame(in area: CGRect, gap: CGFloat) -> CGRect {
    let space = area.insetBy(dx: gap, dy: gap)
    let size = CGSize(width: space.width * min(1, max(0.1, width)), height: space.height * min(1, max(0.1, height)))
    return CGRect(
      x: space.minX + (space.width - size.width) * x, y: space.maxY - size.height - (space.height - size.height) * y,
      width: size.width, height: size.height
    ).integral
  }
}

/// Something a shortcut does to the front window. Defaults follow the keys people know from
/// Rectangle.
enum WindowCommand: Hashable {
  case place(WindowAction)
  case leftTwoThirds, rightTwoThirds, maximizeHeight, larger, smaller, restore, nextDisplay, previousDisplay
  case custom(UUID)

  static let builtIn: [WindowCommand] =
    [WindowAction.left, .right, .top, .bottom, .topLeft, .topRight, .bottomLeft, .bottomRight, .leftThird, .centerThird,
      .rightThird].map(WindowCommand.place)
    + [.leftTwoThirds, .rightTwoThirds, .place(.maximize), .place(.almostMaximize), .maximizeHeight, .larger, .smaller,
      .place(.center), .restore, .nextDisplay, .previousDisplay]

  var id: String {
    switch self {
    case .place(let action): action.rawValue
    case .custom(let id): "custom." + id.uuidString
    default: String(describing: self)
    }
  }

  var title: String {
    switch self {
    case .place(let action): action.title
    case .leftTwoThirds: "Left Two Thirds"
    case .rightTwoThirds: "Right Two Thirds"
    case .maximizeHeight: "Maximize Height"
    case .larger: "Make Larger"
    case .smaller: "Make Smaller"
    case .restore: "Put Back"
    case .nextDisplay: "Next Display"
    case .previousDisplay: "Previous Display"
    case .custom: "Custom Size"
    }
  }

  var standard: NoteShortcut? {
    func keys(_ code: Int, _ label: String, _ extra: Int = 0, _ marks: String = "") -> NoteShortcut {
      NoteShortcut(key: UInt32(code), flags: UInt32(controlKey | optionKey | extra), label: "⌃⌥\(marks)\(label)")
    }
    switch self {
    case .place(let action):
      switch action {
      case .left: return keys(kVK_LeftArrow, "←")
      case .right: return keys(kVK_RightArrow, "→")
      case .top: return keys(kVK_UpArrow, "↑")
      case .bottom: return keys(kVK_DownArrow, "↓")
      case .topLeft: return keys(kVK_ANSI_U, "U")
      case .topRight: return keys(kVK_ANSI_I, "I")
      case .bottomLeft: return keys(kVK_ANSI_J, "J")
      case .bottomRight: return keys(kVK_ANSI_K, "K")
      case .leftThird: return keys(kVK_ANSI_D, "D")
      // ⌃⌥F is Focus’s.
      case .centerThird: return keys(kVK_ANSI_F, "F", shiftKey, "⇧")
      case .rightThird: return keys(kVK_ANSI_G, "G")
      case .maximize: return keys(kVK_Return, "↩")
      case .center: return keys(kVK_ANSI_C, "C")
      case .almostMaximize: return nil
      }
    case .leftTwoThirds: return keys(kVK_ANSI_E, "E")
    case .rightTwoThirds: return keys(kVK_ANSI_T, "T")
    case .maximizeHeight: return keys(kVK_UpArrow, "↑", shiftKey, "⇧")
    case .larger: return keys(kVK_ANSI_Equal, "=")
    case .smaller: return keys(kVK_ANSI_Minus, "−")
    case .restore: return keys(kVK_Delete, "⌫")
    case .nextDisplay: return keys(kVK_RightArrow, "→", cmdKey, "⌘")
    case .previousDisplay: return keys(kVK_LeftArrow, "←", cmdKey, "⌘")
    case .custom: return nil
    }
  }
}

@MainActor final class WindowShortcuts: ObservableObject {
  static let shared = WindowShortcuts()
  nonisolated static let ids: ClosedRange<UInt32> = 100...199

  /// What you have changed. A shortcut with no label has been taken away.
  @Published private var changed: [String: NoteShortcut] {
    didSet {
      UserDefaults.standard.set(try? JSONEncoder().encode(changed), forKey: "windowKeys")
      register()
    }
  }
  @Published var custom: [CustomSize] {
    didSet {
      UserDefaults.standard.set(try? JSONEncoder().encode(custom), forKey: "windowCustom")
      register()
    }
  }
  /// Those another app or feature is holding.
  @Published private(set) var taken: Set<String> = []

  private var held: [EventHotKeyRef] = []
  private var commands: [UInt32: WindowCommand] = [:]
  private var enabled = false
  private var suspended = false
  private var tiling = false
  private var watching: AnyCancellable?

  init() {
    func load<T: Decodable>(_ key: String, _ empty: T) -> T {
      UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? empty
    }
    changed = load("windowKeys", [:])
    custom = load("windowCustom", [])
  }

  var all: [WindowCommand] { WindowCommand.builtIn + custom.map { .custom($0.id) } }

  func shortcut(_ command: WindowCommand) -> NoteShortcut? {
    let found = changed[command.id] ?? command.standard
    return found?.label.isEmpty == false ? found : nil
  }

  /// Nil takes the shortcut away.
  func set(_ shortcut: NoteShortcut?, for command: WindowCommand) {
    var next = changed
    if let shortcut {
      // Two commands can't share keys.
      for other in all where other != command && self.shortcut(other).map({ $0.key == shortcut.key && $0.flags == shortcut.flags }) == true {
        next[other.id] = NoteShortcut(key: 0, flags: 0, label: "")
      }
    }
    next[command.id] = shortcut ?? NoteShortcut(key: 0, flags: 0, label: "")
    changed = next
  }

  func reset() { changed = [:] }

  func setEnabled(_ on: Bool) {
    enabled = on
    if on && watching == nil {
      // Tiling uses the arrows and −/= for itself, so let go of them before it takes them.
      watching = WindowTiler.shared.$on.removeDuplicates().sink { [weak self] on in
        MainActor.assumeIsolated {
          self?.tiling = on
          if on {
            self?.register()
          } else {
            // Once tiling has given them up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.register() }
          }
        }
      }
    }
    register()
  }

  func suspend() {
    suspended = true
    register()
  }

  func resume() {
    suspended = false
    register()
  }

  private static func tilerHolds(_ shortcut: NoteShortcut) -> Bool {
    let plain = UInt32(controlKey | optionKey)
    let arrows = [kVK_LeftArrow, kVK_RightArrow].map(UInt32.init)
    let size = [kVK_ANSI_Minus, kVK_ANSI_Equal].map(UInt32.init)
    return (arrows.contains(shortcut.key) && (shortcut.flags == plain || shortcut.flags == plain | UInt32(shiftKey)))
      || (size.contains(shortcut.key) && shortcut.flags == plain)
  }

  private func register() {
    held.forEach { UnregisterEventHotKey($0) }
    held = []
    commands = [:]
    var failed: Set<String> = []
    if enabled && !suspended {
      for (index, command) in all.prefix(100).enumerated() {
        guard let keys = shortcut(command), !(tiling && Self.tilerHolds(keys)) else { continue }
        let id = Self.ids.lowerBound + UInt32(index)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
          keys.key, keys.flags, EventHotKeyID(signature: 0x5357_4D43, id: id), GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
          held.append(ref)
          commands[id] = command
        } else {
          failed.insert(command.id)
        }
      }
    }
    if failed != taken { taken = failed }
  }

  func handle(_ id: UInt32) {
    if let command = commands[id] { WindowController.shared.perform(command) }
  }
}

/// Click, then press the keys. Delete takes the shortcut away, Escape keeps it.
struct WindowKeyField: View {
  @ObservedObject var shortcuts: WindowShortcuts
  let command: WindowCommand
  @State private var monitor: Any?

  var body: some View {
    Button(monitor != nil ? "Press keys…" : shortcuts.shortcut(command)?.label ?? "None") {
      if monitor != nil { return stop() }
      ShortcutKeys.suspend()
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        if event.keyCode == 53 {
          stop()
        } else if event.keyCode == 51 && event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
          stop()
          shortcuts.set(nil, for: command)
        } else if let next = NoteShortcut.from(event) {
          stop()
          shortcuts.set(next, for: command)
        }
        return nil
      }
    }
    .monospacedDigit()
    .help(shortcuts.taken.contains(command.id) ? "Something else holds these keys." : "Click to change")
    .foregroundStyle(shortcuts.taken.contains(command.id) ? .red : .primary)
    .onDisappear { stop() }
  }

  private func stop() {
    guard let monitor else { return }
    NSEvent.removeMonitor(monitor)
    self.monitor = nil
    ShortcutKeys.resume()
  }
}

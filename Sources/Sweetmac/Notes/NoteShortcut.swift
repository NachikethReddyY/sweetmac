import Carbon.HIToolbox
import Combine
import SwiftUI

struct NoteShortcut: Codable, Equatable {
  var key: UInt32
  var flags: UInt32
  var label: String
  static let standard = NoteShortcut(
    key: UInt32(kVK_ANSI_N), flags: UInt32(cmdKey | shiftKey), label: "⇧⌘N")

  static func from(_ event: NSEvent) -> Self? {
    let mods = event.modifierFlags
    let function = names[Int(event.keyCode)]?.hasPrefix("F") == true
    guard function || mods.contains(.control) || mods.contains(.command) || mods.contains(.option) else {
      return nil
    }
    var flags: UInt32 = 0
    var label = ""
    for (flag, mask, symbol) in [
      (NSEvent.ModifierFlags.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
      (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘"),
    ] where mods.contains(flag) {
      flags |= UInt32(mask)
      label += symbol
    }
    guard let key = name(event) else { return nil }
    return Self(key: UInt32(event.keyCode), flags: flags, label: label + key)
  }

  private static let names: [Int: String] = [
    kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
    kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑",
    kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
    kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
  ]

  /// The key's own name. `charactersIgnoringModifiers` still applies Shift, so ⇧4 would be "$".
  private static func name(_ event: NSEvent) -> String? {
    if let name = names[Int(event.keyCode)] { return name }
    guard let key = event.characters(byApplyingModifiers: [])?.uppercased(), !key.isEmpty,
      key.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil
    else { return nil }
    return key
  }
}

@MainActor final class NotesController: NSObject, ObservableObject, NSWindowDelegate {
  static let shared = NotesController()
  @Published private(set) var shortcut: NoteShortcut
  @Published var conflict: String?
  @Published private(set) var registered = false
  @Published var automatic = !UserDefaults.standard.bool(forKey: "disableRateUpdates") {
    didSet {
      UserDefaults.standard.set(!automatic, forKey: "disableRateUpdates")
      Notebook.shared.configureRefresh(enabled && automatic)
    }
  }
  @Published var floating = (UserDefaults.standard.object(forKey: "floatNotes") as? Bool) ?? true {
    didSet {
      UserDefaults.standard.set(floating, forKey: "floatNotes")
      window?.level = floating ? .floating : .normal
    }
  }
  private var window: NSWindow?
  private var observation: AnyCancellable?
  private var hotkey: EventHotKeyRef?
  private var enabled = false

  override init() {
    shortcut =
      UserDefaults.standard.data(forKey: "noteShortcut").flatMap {
        try? JSONDecoder().decode(NoteShortcut.self, from: $0)
      } ?? .standard
    super.init()
  }

  func observe() {
    observation = UtilityStore.shared.$installations.map {
      $0["notes"] == InstallationState.enabled.rawValue
    }
    .removeDuplicates().sink { [weak self] enabled in
      guard let self else { return }
      let wasEnabled = self.enabled
      self.enabled = enabled
      if enabled {
        register(shortcut)
        Notebook.shared.configureRefresh(automatic)
      } else {
        if let hotkey {
          UnregisterEventHotKey(hotkey)
          self.hotkey = nil
        }
        registered = false
        window?.close()
        if wasEnabled {
          Notebook.shared.configureRefresh(false)
          Notebook.shared.flush()
        }
      }
    }
  }

  func suspendShortcut() {
    if let hotkey { UnregisterEventHotKey(hotkey) }
    hotkey = nil
    registered = false
  }

  func resumeShortcut() {
    if enabled && hotkey == nil { register(shortcut) }
  }

  func register(_ value: NoteShortcut) {
    guard enabled else { return }
    if value == shortcut && registered {
      conflict = nil
      return
    }
    guard value != ClipboardShortcut.shared.key else {
      conflict = "\(value.label) is used by Clipboard."
      return
    }
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(
      value.key, value.flags, EventHotKeyID(signature: 0x5357_4D43, id: 2),
      GetApplicationEventTarget(), 0, &ref)
    guard status == noErr else {
      conflict = "\(value.label) is already in use. Choose another shortcut."
      return
    }
    if let hotkey { UnregisterEventHotKey(hotkey) }
    hotkey = ref
    registered = true
    shortcut = value
    conflict = nil
    UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: "noteShortcut")
  }

  @Published var autoSize = !UserDefaults.standard.bool(forKey: "fixedNoteSize") {
    didSet {
      UserDefaults.standard.set(!autoSize, forKey: "fixedNoteSize")
      requestFit()
    }
  }

  func windowWillStartLiveResize(_ notification: Notification) { autoSize = false }
  func windowDidChangeScreen(_ notification: Notification) { requestFit() }
  private var pendingFit = false

  func requestFit() {
    guard autoSize, !pendingFit else { return }
    pendingFit = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.pendingFit = false
      guard self.autoSize, let window = self.window, !window.inLiveResize,
        let content = window.contentView, let screen = window.screen else { return }
      content.layoutSubtreeIfNeeded()
      guard let editor = self.editor, let clip = editor.enclosingScrollView?.contentView,
        clip.bounds.height > 0, let manager = editor.layoutManager,
        let container = editor.textContainer else { return }
      manager.ensureLayout(for: container)
      let used = max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY)
      let height = used + 2 * editor.textContainerInset.height + window.frame.height - clip.bounds.height + 4
      let frame = Self.fitted(window.frame, height: height, screen: screen.visibleFrame)
      if abs(window.frame.height - frame.height) >= 1 {
        window.setFrame(frame, display: true)
      }
    }
  }

  static func fitted(_ frame: CGRect, height: CGFloat, screen: CGRect) -> CGRect {
    var next = frame
    next.size.height = min(max(150, ceil(height)), floor(screen.height * 0.88))
    next.origin.y = max(screen.minY, min(frame.maxY, screen.maxY) - next.height)
    return next
  }

  var editor: NoteEditorTextView? {
    func find(_ view: NSView) -> NoteEditorTextView? {
      if let host = view as? NoteEditorHostView { return host.textView }
      for child in view.subviews {
        if let editor = find(child) { return editor }
      }
      return nil
    }
    return window?.contentView.flatMap(find)
  }

  func makeWindow(book: Notebook) -> NSWindow {
      let host = NSHostingController(rootView: NoteSurface(book: book, controller: self))
      host.sizingOptions = []
      let panel = NSWindow(contentViewController: host)
      panel.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
      panel.title = "Sweetmac Notes"
      panel.titleVisibility = .hidden
      panel.titlebarAppearsTransparent = true
      panel.isReleasedWhenClosed = false
      panel.hidesOnDeactivate = false
      panel.toolbarStyle = .unifiedCompact
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      panel.level = floating ? .floating : .normal
      panel.contentMinSize = NSSize(width: 365, height: 150)
      panel.setContentSize(NSSize(width: 405, height: 250))
      panel.center()

      panel.delegate = self
      window = panel
      return panel
  }

  private var previousApp: NSRunningApplication?

  /// The note or one of its popovers has the keyboard.
  var isFocused: Bool {
    guard NSApp.isActive, let window, window.isVisible else { return false }
    return window.isKeyWindow || window.attachedSheet != nil || NSApp.keyWindow?.parent == window
  }

  /// Closes a focused note and returns to the app you were in.
  func close() {
    window?.close()
    previousApp?.activate()
    previousApp = nil
  }

  func open() {
    guard enabled else { return }
    let front = NSWorkspace.shared.frontmostApplication
    if front?.processIdentifier != getpid() { previousApp = front } else if !isFocused { previousApp = nil }
    if window == nil {
      let panel = makeWindow(book: Notebook.shared)
      panel.setFrameAutosaveName("SweetmacScratchpad")
    }
    if window?.isMiniaturized == true { window?.deminiaturize(nil) }
    NSApp.unhide(nil)
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
    requestFit()
  }

  func windowWillClose(_ notification: Notification) { Notebook.shared.flush() }
  func windowDidResignKey(_ notification: Notification) { Notebook.shared.flush() }
  func terminate() { if enabled { Notebook.shared.flush() } }
}

struct ShortcutRecorder: View {
  @ObservedObject var controller: NotesController
  @State private var monitor: Any?
  @State private var invalid = false

  private func stop() {
    if let monitor {
      NSEvent.removeMonitor(monitor)
      ShortcutKeys.resume()
    }
    monitor = nil
    invalid = false
  }

  var body: some View {
    Button(
      monitor == nil
        ? controller.shortcut.label : invalid ? "Use a modifier + key" : "Press shortcut…"
    ) {
      if monitor != nil {
        stop()
        return
      }
      ShortcutKeys.suspend()
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        if event.keyCode == kVK_Escape {
          stop()
          return nil
        }
        guard let new = NoteShortcut.from(event) else {
          invalid = true
          return nil
        }
        stop()
        controller.register(new)
        return nil
      }
    }.secondaryAction().help("Click, then press a shortcut. Escape cancels.")
      .onDisappear { stop() }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
        _ in stop()
      }
  }
}

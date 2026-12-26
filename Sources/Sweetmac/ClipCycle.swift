import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Hold the shortcut's modifiers and tap its key to step through recent copies; letting go pastes.
struct ClipCycle: Equatable {
  enum Input: Equatable { case next, previous, release, accept, cancel }
  enum Effect: Equatable { case none, move(Int), paste(Int), end }

  let count: Int
  private(set) var index = 0
  private(set) var done = false

  mutating func handle(_ input: Input) -> Effect {
    guard !done, count > 0 else { return .none }
    switch input {
    case .next: index = (index + 1) % count
    case .previous: index = (index + count - 1) % count
    case .release, .accept:
      done = true
      return .paste(index)
    case .cancel:
      done = true
      return .end
    }
    return .move(index)
  }

  /// The modifiers that keep the list open. Shift is left out, as it steps backwards.
  static func holding(_ shortcut: NoteShortcut) -> CGEventFlags {
    var flags = CGEventFlags()
    if shortcut.flags & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
    if shortcut.flags & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
    if shortcut.flags & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
    return flags
  }

  /// Letting go has to be noticeable, and ⌘V alone is the system's Paste.
  static func allows(_ shortcut: NoteShortcut) -> Bool {
    !holding(shortcut).isEmpty
      && !(shortcut.key == UInt32(kVK_ANSI_V) && shortcut.flags == UInt32(cmdKey))
  }

  /// What an event means while the list is open, and whether the app in front must not see it.
  static func input(_ type: CGEventType, key: Int, flags: CGEventFlags, shortcut: NoteShortcut)
    -> (input: Input?, swallow: Bool)
  {
    switch type {
    case .flagsChanged:
      return (flags.isSuperset(of: holding(shortcut)) ? nil : .release, false)
    case .keyDown:
      switch key {
      case Int(shortcut.key):
        let backwards = flags.contains(.maskShift) && shortcut.flags & UInt32(shiftKey) == 0
        return (backwards ? .previous : .next, true)
      case kVK_DownArrow: return (.next, true)
      case kVK_UpArrow: return (.previous, true)
      case kVK_Return, kVK_ANSI_KeypadEnter: return (.accept, true)
      case kVK_Escape: return (.cancel, true)
      default: return (.cancel, false)
      }
    case .leftMouseDown, .rightMouseDown, .otherMouseDown: return (.cancel, false)
    default: return (nil, false)
    }
  }
}

/// One row of the list. A private copy never carries its text or picture here.
struct ClipCycleRow: Identifiable {
  let id: UUID
  let title: String
  let symbol: String
  var image: NSImage?

  init(_ clip: Clip) {
    id = clip.id
    let privacy = PreviewPrivacy.classify(clip)
    guard privacy == .visible else {
      title = privacy == .checking ? "Analyzing image…" : "Private preview"
      symbol = "lock"
      return
    }
    switch clip.label {
    case "Image":
      let text = clip.index?.text.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
      title = text.isEmpty ? "Image" : String(text.prefix(120))
      symbol = "photo"
      if case .image(let data) = clip.availablePayload { image = Clip.thumbnail(data, pixels: 64) }
    default:
      let line = clip.preview.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      title = line.isEmpty ? "Blank text" : String(line.prefix(120))
      symbol = clip.label == "Link" ? "link" : clip.label == "Text" ? "text.alignleft" : "doc"
    }
  }
}

struct ClipCycleView: View {
  static let width: CGFloat = 300
  let rows: [ClipCycleRow]
  let selected: Int

  var body: some View {
    VStack(spacing: 2) {
      ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
        let chosen = index == selected
        HStack(spacing: 8) {
          Group {
            if let image = row.image {
              Image(nsImage: image).resizable().scaledToFill()
            } else {
              Image(systemName: row.symbol).foregroundStyle(chosen ? .white : .secondary)
            }
          }.frame(width: 22, height: 18).clipShape(RoundedRectangle(cornerRadius: 3))
          Text(row.title).lineLimit(1).truncationMode(.tail)
          Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .foregroundStyle(chosen ? .white : .primary)
        .padding(.horizontal, 8).frame(height: 26)
        .background(chosen ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(chosen ? .isSelected : [])
      }
      Divider().padding(.horizontal, 8).padding(.vertical, 3)
      Text("Release to paste · Esc to cancel").font(.system(size: 11)).foregroundStyle(.secondary)
    }
    .padding(6)
    .frame(width: Self.width)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.1)))
    .environment(\.controlActiveState, .key)
  }
}

/// Off, it holds no hot key. On, it holds only that: the key tap and panel exist while the list is up.
@MainActor final class ClipCycleController: ObservableObject {
  static let shared = ClipCycleController()
  static let limit = 8

  @Published var enabled: Bool {
    didSet {
      defaults.set(enabled, forKey: "clipCycle")
      apply()
    }
  }
  @Published private(set) var rejected: String?
  private let defaults: UserDefaults
  private weak var app: AppDelegate?
  private var clipboard = false

  private var cycle: ClipCycle?
  private var clips: [Clip] = []
  private var rows: [ClipCycleRow] = []
  private var target: PasteTarget?
  private var anchor = CGRect.zero
  private var panel: NSPanel?
  private var port: CFMachPort?
  private var source: CFRunLoopSource?
  private var observer: NSObjectProtocol?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    enabled = defaults.bool(forKey: "clipCycle")
  }

  func configure(app: AppDelegate, clipboard: Bool) {
    self.app = app
    self.clipboard = clipboard
    apply()
  }

  private func apply() {
    if !(enabled && clipboard) { end() }
    GlobalShortcut.clipCycle.setEnabled(enabled && clipboard)
  }

  func register(_ value: NoteShortcut) {
    guard ClipCycle.allows(value) else {
      rejected = "Use ⌘, ⌃ or ⌥ with a key. ⌘V stays as Paste."
      return
    }
    rejected = nil
    GlobalShortcut.clipCycle.register(value)
  }

  /// The hot key was pressed. Later taps of it arrive through the tap.
  func press() {
    guard cycle == nil, enabled, clipboard, let app, !GlanceGuard.shared.locked else { return }
    guard AXIsProcessTrusted() else { return app.enablePaste() }
    app.poll()
    clips = Array(app.history.clips.prefix(Self.limit))
    guard !clips.isEmpty, !IsSecureEventInputEnabled(), startTap() else { return NSSound.beep() }
    app.panel.orderOut(nil)
    cycle = ClipCycle(count: clips.count)
    target = PasteTarget.focused()
    // Already let go: a quick press pastes the latest copy without showing anything.
    let holding = ClipCycle.holding(GlobalShortcut.clipCycle.key)
    guard CGEventSource.flagsState(.combinedSessionState).isSuperset(of: holding) else {
      return apply(.release)
    }
    rows = clips.map(ClipCycleRow.init)
    anchor = target?.caretRect() ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
    show(0)
  }

  private func apply(_ input: ClipCycle.Input) {
    guard let effect = cycle?.handle(input) else { return }
    switch effect {
    case .none: break
    case .move(let index): show(index)
    case .end: end()
    case .paste(let index):
      let clip = clips[index], target = target
      end()
      paste(clip, at: target)
    }
  }

  private func paste(_ clip: Clip, at target: PasteTarget?) {
    guard !GlanceGuard.shared.locked, let payload = clip.availablePayload,
      payload.write(to: .general)
    else { return NSSound.beep() }
    let change = NSPasteboard.general.changeCount
    app?.lastChange = change
    guard let target else { return ScreenshotController.shared.notify("Copied") }
    // After the released modifiers have reached the app.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
      target.pasteIfStillFocused(changeCount: change)
    }
  }

  private func show(_ index: Int) {
    let view = ClipCycleView(rows: rows, selected: index)
    let panel = self.panel ?? makePanel()
    self.panel = panel
    let host = NSHostingView(rootView: view)
    let size = host.fittingSize
    panel.contentView = host
    let screen =
      NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.minX, y: anchor.midY)) }
      ?? NSScreen.main
    panel.setFrame(
      Self.frame(size, at: anchor, in: screen?.visibleFrame ?? .zero), display: true)
    panel.invalidateShadow()
    panel.orderFrontRegardless()
    NSAccessibility.post(
      element: NSApp as Any, notification: .announcementRequested,
      userInfo: [
        .announcement: rows[index].title,
        .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
  }

  /// Below the caret or pointer, above it when there is no room, and always on the screen.
  nonisolated static func frame(_ size: CGSize, at anchor: CGRect, in screen: CGRect) -> CGRect {
    var origin = CGPoint(x: anchor.minX, y: anchor.minY - size.height - 6)
    if origin.y < screen.minY { origin.y = anchor.maxY + 6 }
    origin.x = max(screen.minX + 4, min(origin.x, screen.maxX - size.width - 4))
    origin.y = max(screen.minY + 4, min(origin.y, screen.maxY - size.height - 4))
    return CGRect(origin: origin, size: size)
  }

  private func makePanel() -> NSPanel {
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: true)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.ignoresMouseEvents = true
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.animationBehavior = .none
    return panel
  }

  private func startTap() -> Bool {
    let types: [CGEventType] = [
      .keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
    ]
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
        eventsOfInterest: types.reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue },
        callback: { _, type, event, context in
          let swallow = MainActor.assumeIsolated {
            Unmanaged<ClipCycleController>.fromOpaque(context!).takeUnretainedValue()
              .receive(type, event)
          }
          return swallow ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return false }
    self.port = port
    source = CFMachPortCreateRunLoopSource(nil, port, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.end() } }
    return true
  }

  private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      end()
      return false
    }
    let result = ClipCycle.input(
      type, key: Int(event.getIntegerValueField(.keyboardEventKeycode)), flags: event.flags,
      shortcut: GlobalShortcut.clipCycle.key)
    if let input = result.input { apply(input) }
    return result.swallow
  }

  private func end() {
    if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    if let port { CFMachPortInvalidate(port) }
    panel?.orderOut(nil)
    panel = nil
    observer = nil
    source = nil
    port = nil
    cycle = nil
    clips = []
    rows = []
    target = nil
  }
}

import Carbon.HIToolbox
import Combine
import ScreenCaptureKit
import SwiftUI

@MainActor final class FloatController: ObservableObject {
  static let shared = FloatController()
  /// The window shortcut, then the region one.
  static let hotKeyIDs: [UInt32] = [5, 6]
  static let standardShortcuts = [
    NoteShortcut(key: UInt32(kVK_ANSI_P), flags: UInt32(controlKey | optionKey), label: "⌃⌥P"),
    NoteShortcut(key: UInt32(kVK_ANSI_P), flags: UInt32(controlKey | optionKey | shiftKey), label: "⌃⌥⇧P"),
  ]

  private let defaults: UserDefaults
  @Published private(set) var shortcuts: [NoteShortcut]
  @Published private(set) var problem: String?
  @Published private(set) var count = 0
  /// Fades out under the pointer, so what is behind can be used.
  @Published var clickThrough: Bool { didSet { defaults.set(clickThrough, forKey: "floatClickThrough") } }
  @Published var rate: Int { didSet { defaults.set(rate, forKey: "floatRate") } }

  private var windows: [FloatWindow] = []
  private var hotKeys: [EventHotKeyRef?] = [nil, nil]
  private var observation: AnyCancellable?
  private var timer: Timer?
  private var ticks = 0
  private var selection: Panel?
  private var enabled = false

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    clickThrough = defaults.bool(forKey: "floatClickThrough")
    rate = defaults.object(forKey: "floatRate") as? Int ?? 30
    shortcuts = Self.standardShortcuts.indices.map { index in
      defaults.data(forKey: "floatShortcut\(index)").flatMap { try? JSONDecoder().decode(NoteShortcut.self, from: $0) }
        ?? Self.standardShortcuts[index]
    }
  }

  func observe() {
    observation = UtilityStore.shared.$installations
      .map { $0["float"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] on in self?.setEnabled(on) }
  }

  private func setEnabled(_ on: Bool) {
    guard on != enabled else { return }
    enabled = on
    if on {
      for index in shortcuts.indices { register(shortcuts[index], at: index) }
    } else {
      suspendShortcuts()
      closeAll()
      endSelection()
    }
  }

  // MARK: Shortcuts

  func register(_ value: NoteShortcut, at index: Int) {
    var ref: EventHotKeyRef?
    if value == shortcuts[index] && hotKeys[index] != nil { return }
    if enabled {
      guard
        RegisterEventHotKey(
          value.key, value.flags, EventHotKeyID(signature: 0x5357_4D43, id: Self.hotKeyIDs[index]),
          GetApplicationEventTarget(), 0, &ref) == noErr
      else {
        problem = "\(value.label) is already in use. Choose another shortcut."
        return
      }
      if let old = hotKeys[index] { UnregisterEventHotKey(old) }
      hotKeys[index] = ref
    }
    problem = nil
    shortcuts[index] = value
    defaults.set(try? JSONEncoder().encode(value), forKey: "floatShortcut\(index)")
  }

  func suspendShortcuts() {
    for index in hotKeys.indices {
      if let key = hotKeys[index] { UnregisterEventHotKey(key) }
      hotKeys[index] = nil
    }
  }

  func resumeShortcuts() {
    guard enabled else { return }
    for index in shortcuts.indices where hotKeys[index] == nil { register(shortcuts[index], at: index) }
  }

  // MARK: Floating

  /// The front window of the app in use.
  private func frontWindow() -> (id: CGWindowID, frame: CGRect)? {
    guard let app = NSWorkspace.shared.frontmostApplication,
      let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]]
    else { return nil }
    for window in list where window[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier {
      guard window[kCGWindowLayer as String] as? Int == 0, let id = window[kCGWindowNumber as String] as? CGWindowID,
        let bounds = window[kCGWindowBounds as String] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 80, frame.height > 60
      else { continue }
      return (id, frame)
    }
    return nil
  }

  private func allowed() -> Bool {
    if CGPreflightScreenCaptureAccess() { return true }
    CGRequestScreenCaptureAccess()
    problem = "Allow Screen Recording for Sweetmac, then try again."
    NotificationCenter.default.post(name: .openPage, object: SuitePage.float)
    return false
  }

  /// Floats the front window, or puts it back if it is already floating.
  func floatFront() {
    guard enabled, allowed(), let front = frontWindow() else { return }
    if let existing = windows.first(where: { $0.id == front.id }) { return existing.close() }
    open(front.id, crop: FloatCrop.whole)
  }

  /// Lets you drag over part of the front window and floats just that.
  func floatRegion() {
    guard enabled, allowed(), selection == nil, let front = frontWindow(), let main = NSScreen.screens.first
    else { return }
    // Window bounds count down from the top of the main screen.
    let frame = CGRect(
      x: front.frame.minX, y: main.frame.height - front.frame.maxY, width: front.frame.width,
      height: front.frame.height)
    let panel = Panel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.contentView = FirstClickHostingView(
      rootView: FloatSelection(
        cancel: { [weak self] in self?.endSelection() },
        done: { [weak self] crop in
          self?.endSelection()
          self?.windows.first { $0.id == front.id }?.close()
          self?.open(front.id, crop: crop)
        }))
    panel.setFrame(frame, display: true)
    panel.makeKeyAndOrderFront(nil)
    selection = panel
  }

  private func endSelection() {
    selection?.orderOut(nil)
    selection = nil
  }

  private func open(_ id: CGWindowID, crop: CGRect) {
    Task {
      do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard enabled, let source = content.windows.first(where: { $0.windowID == id }),
          !windows.contains(where: { $0.id == id })
        else { return }
        let screen =
          NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }?.visibleFrame
          ?? NSScreen.main?.visibleFrame ?? .zero
        let shown = CGSize(width: source.frame.width * crop.width, height: source.frame.height * crop.height)
        let scale = min(1, 360 / shown.width, screen.height * 0.6 / shown.height)
        let size = CGSize(width: max(120, shown.width * scale), height: max(60, shown.height * scale))
        // Stack upwards from the bottom right corner.
        let above = windows.reduce(CGFloat(0)) { $0 + $1.panel.frame.height + 10 }
        let y = screen.minY + 16 + above
        let window = FloatWindow(
          source, crop: crop,
          rate: defaults.object(forKey: "floatRate." + (source.owningApplication?.bundleIdentifier ?? "")) as? Int ?? rate,
          frame: CGRect(
            x: screen.maxX - size.width - 16, y: min(y, screen.maxY - size.height - 16),
            width: size.width, height: size.height),
          controller: self)
        windows.append(window)
        count = windows.count
        startTimer()
        do { try await window.start() } catch {
          window.close()
          throw error
        }
        problem = nil
      } catch {
        problem = "Couldn’t float that window. \(error.localizedDescription)"
      }
    }
  }

  func remember(rate: Int, for app: String) { defaults.set(rate, forKey: "floatRate." + app) }

  func closeAll() { windows.forEach { $0.close() } }

  func closed(_ window: FloatWindow) {
    windows.removeAll { $0 === window }
    count = windows.count
    if windows.isEmpty {
      timer?.invalidate()
      timer = nil
    }
  }

  private func startTimer() {
    guard timer == nil else { return }
    let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  private func tick() {
    let mouse = NSEvent.mouseLocation
    // Holding ⌘ keeps a picture solid so it can be moved or closed.
    let holding = NSEvent.modifierFlags.contains(.command)
    for window in windows {
      let through = clickThrough && !holding && window.panel.frame.contains(mouse)
      if window.panel.ignoresMouseEvents != through {
        window.panel.ignoresMouseEvents = through
        window.panel.alphaValue = through ? 0.12 : 1
      }
    }
    ticks += 1
    guard ticks.isMultiple(of: 10) else { return }
    for window in windows {
      let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, window.id) as? [[String: Any]]
      let bounds = (info?.first?[kCGWindowBounds as String] as? NSDictionary)
        .flatMap { CGRect(dictionaryRepresentation: $0) }
      window.tick(sizeNow: bounds?.size)
    }
  }
}

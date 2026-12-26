import Carbon.HIToolbox
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum OrbitShake: String, CaseIterable {
  case off = "Off"
  case dragging = "While dragging files"
  case always = "Always"
}

enum OrbitSensitivity: String, CaseIterable {
  case low = "Low"
  case medium = "Medium"
  case high = "High"

  var tracker: DragGestureTracker {
    switch self {
    case .low: DragGestureTracker(distance: 70, needed: 4)
    case .medium: DragGestureTracker(distance: 45, needed: 3)
    case .high: DragGestureTracker(distance: 28, needed: 2)
    }
  }
}

enum OrbitGeometry {
  static let tile: CGFloat = 78

  static func radius(count: Int) -> CGFloat { max(112, CGFloat(count) * (tile + 8) / (2 * .pi)) }

  static func side(count: Int) -> CGFloat { (radius(count: count) + tile / 2 + 16) * 2 }

  /// From the middle, clockwise from the top.
  static func offset(_ index: Int, of count: Int) -> CGSize {
    let angle = 2 * CGFloat.pi * CGFloat(index) / CGFloat(max(1, count))
    let r = radius(count: count)
    return CGSize(width: sin(angle) * r, height: -cos(angle) * r)
  }

  /// Centred on the pointer, but kept on the screen.
  static func frame(side: CGFloat, near point: CGPoint, in screen: CGRect) -> CGRect {
    CGRect(
      x: max(screen.minX, min(point.x - side / 2, screen.maxX - side)),
      y: max(screen.minY, min(point.y - side / 2, screen.maxY - side)), width: side, height: side)
  }
}

@MainActor final class OrbitController: ObservableObject {
  static let shared = OrbitController()
  static let hotKeyID: UInt32 = 7
  static let standardShortcut = NoteShortcut(
    key: UInt32(kVK_ANSI_O), flags: UInt32(controlKey | optionKey), label: "⌃⌥O")

  let store = OrbitStore()
  private let defaults = UserDefaults.standard
  @Published private(set) var shortcut: NoteShortcut
  @Published var problem: String?
  @Published private(set) var showing = false
  @Published var shake: OrbitShake {
    didSet {
      defaults.set(shake.rawValue, forKey: "orbitShake")
      watchPointer()
    }
  }
  @Published var sensitivity: OrbitSensitivity {
    didSet {
      defaults.set(sensitivity.rawValue, forKey: "orbitSensitivity")
      tracker = sensitivity.tracker
    }
  }
  @Published var scale: Double { didSet { defaults.set(scale, forKey: "orbitScale") } }
  @Published var glass: Bool { didSet { defaults.set(glass, forKey: "orbitGlass") } }

  private var hotKey: EventHotKeyRef?
  private var observation: AnyCancellable?
  private var enabled = false
  private var panel: Panel?
  private var monitors: [Any] = []
  private var notice: Panel?
  private var noticeTimer: Task<Void, Never>?

  private var timer: Timer?
  private var pointerMonitors: [Any] = []
  private var tracker: DragGestureTracker
  private let board = NSPasteboard(name: .drag)
  private var changeAtRest = 0
  /// One appearance for each press or shake.
  private var shaken = false

  init() {
    shortcut =
      defaults.data(forKey: "orbitShortcut").flatMap { try? JSONDecoder().decode(NoteShortcut.self, from: $0) }
      ?? Self.standardShortcut
    shake = defaults.string(forKey: "orbitShake").flatMap(OrbitShake.init(rawValue:)) ?? .dragging
    let level = defaults.string(forKey: "orbitSensitivity").flatMap(OrbitSensitivity.init(rawValue:)) ?? .medium
    sensitivity = level
    tracker = level.tracker
    scale = defaults.object(forKey: "orbitScale") as? Double ?? 1
    glass = defaults.bool(forKey: "orbitGlass")
  }

  func observe() {
    observation = UtilityStore.shared.$installations
      .map { $0["orbit"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] on in self?.setEnabled(on) }
  }

  private func setEnabled(_ on: Bool) {
    guard on != enabled else { return }
    enabled = on
    if on {
      register(shortcut)
    } else {
      suspendShortcut()
      hide()
      dismissNotice()
    }
    watchPointer()
  }

  // MARK: Shortcut

  func register(_ value: NoteShortcut) {
    if value == shortcut && hotKey != nil { return }
    if enabled {
      var ref: EventHotKeyRef?
      guard
        RegisterEventHotKey(
          value.key, value.flags, EventHotKeyID(signature: 0x5357_4D43, id: Self.hotKeyID),
          GetApplicationEventTarget(), 0, &ref) == noErr
      else {
        problem = "\(value.label) is already in use. Choose another shortcut."
        return
      }
      suspendShortcut()
      hotKey = ref
    }
    problem = nil
    shortcut = value
    defaults.set(try? JSONEncoder().encode(value), forKey: "orbitShortcut")
  }

  func suspendShortcut() {
    if let hotKey { UnregisterEventHotKey(hotKey) }
    hotKey = nil
  }

  func resumeShortcut() {
    if enabled && hotKey == nil { register(shortcut) }
  }

  // MARK: Shaking

  private func watchPointer() {
    stopPolling()
    pointerMonitors.forEach(NSEvent.removeMonitor)
    pointerMonitors = []
    changeAtRest = board.changeCount
    guard enabled, shake != .off else { return }
    // Nothing is polled until a button goes down. Moves alone only matter when a bare shake does.
    let events: NSEvent.EventTypeMask = shake == .always ? [.leftMouseDown, .mouseMoved] : .leftMouseDown
    let heard: (NSEvent) -> Void = { [weak self] event in
      let down = event.type == .leftMouseDown
      MainActor.assumeIsolated {
        if down { self?.startPolling() } else { self?.tick() }
      }
    }
    pointerMonitors = [
      NSEvent.addGlobalMonitorForEvents(matching: events, handler: heard),
      NSEvent.addLocalMonitorForEvents(matching: events) { heard($0); return $0 },
    ].compactMap { $0 }
  }

  private func startPolling() {
    guard timer == nil else { return }
    let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    timer.tolerance = 0.008
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  private func stopPolling() {
    timer?.invalidate()
    timer = nil
  }

  private func tick() {
    let pressed = NSEvent.pressedMouseButtons & 1 != 0
    let dragging = pressed && board.changeCount != changeAtRest && board.types?.contains(.fileURL) == true
    if !pressed {
      changeAtRest = board.changeCount
      shaken = false
      stopPolling()
    }
    // Selecting text or drawing also wiggles the pointer, so a press counts only with files.
    // A shake with Backdrop's own key held is meant for Backdrop.
    if !pressed, BackdropController.shared.takesShake { return tracker = sensitivity.tracker }
    guard dragging || (shake == .always && !pressed), !shaken, panel == nil, !(dragging && converterWants()) else {
      if pressed && !dragging { tracker = sensitivity.tracker }
      return
    }
    if tracker.moved(to: NSEvent.mouseLocation.x, at: ProcessInfo.processInfo.systemUptime) {
      tracker = sensitivity.tracker
      shaken = pressed
      show()
    }
  }

  /// The converter's wheel answers a shake with a single picture or film, so leave that to it.
  private func converterWants() -> Bool {
    guard UtilityStore.shared.isEnabled(.converter), !defaults.bool(forKey: "disableConverterWheel"),
      let items = board.pasteboardItems, items.count == 1,
      let path = items[0].string(forType: .fileURL), let url = URL(string: path),
      let type = UTType(filenameExtension: url.pathExtension)
    else { return false }
    return type.conforms(to: .movie) || type.conforms(to: .image)
  }

  // MARK: Showing

  func toggle() {
    if panel == nil { show() } else { hide() }
  }

  func show() {
    guard enabled, panel == nil else { return }
    let mouse = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
    else { return }
    store.prune()
    let area = screen.visibleFrame
    let side = OrbitGeometry.side(count: store.items.count)
    let fit = min(CGFloat(scale), area.height / side, area.width / side)
    let panel = Panel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.animationBehavior = .none
    panel.title = "Orbit"
    panel.contentView = FirstClickHostingView(
      rootView: OrbitDial(controller: self, store: store, scale: fit))
    panel.setFrame(OrbitGeometry.frame(side: side * fit, near: mouse, in: area), display: true)
    self.panel = panel
    showing = true
    // Taking the keyboard in the middle of a drag would disturb it.
    if NSEvent.pressedMouseButtons == 0 { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
    watchPanel()
  }

  private func watchPanel() {
    let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
      MainActor.assumeIsolated { self?.hide() }
    }
    let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      MainActor.assumeIsolated {
        guard let self, event.window === self.panel else { return event }
        if event.keyCode == UInt16(kVK_Escape) {
          self.hide()
          return nil
        }
        guard let number = event.charactersIgnoringModifiers.flatMap(Int.init), number > 0,
          number <= self.store.items.count
        else { return event }
        self.open(self.store.items[number - 1], paste: event.modifierFlags.contains(.command))
        return nil
      }
    }
    monitors = [outside, keys].compactMap { $0 }
  }

  func hide() {
    monitors.forEach { NSEvent.removeMonitor($0) }
    monitors = []
    panel?.orderOut(nil)
    panel = nil
    showing = false
  }

  // MARK: Actions

  /// A click opens the destination; a ⌘-click hands it the clipboard.
  func open(_ item: OrbitItem, paste: Bool = false) {
    hide()
    if paste { return self.paste(into: item) }
    switch item.kind {
    case .folder, .file: opened(NSWorkspace.shared.open(item.url), item)
    case .app:
      NSWorkspace.shared.openApplication(at: item.url, configuration: .init()) { [weak self] _, error in
        if error != nil { Task { @MainActor in self?.opened(false, item) } }
      }
    case .script, .shortcut: run(item, with: [])
    case .airdrop:
      opened(
        NSWorkspace.shared.open(
          URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app")), item)
    case .trash: NSWorkspace.shared.open(DockFiles.home.appendingPathComponent(".Trash"))
    }
  }

  private func opened(_ worked: Bool, _ item: OrbitItem) {
    if !worked { tell("Couldn’t open \(item.name).") }
  }

  /// Files dropped on a destination. Holding ⌥ copies into a folder instead of moving.
  func deliver(_ files: [URL], to item: OrbitItem, copy: Bool) {
    guard !files.isEmpty else { return }
    hide()
    switch item.kind {
    case .folder:
      file(into: item.url) { try OrbitFiles.deliver(files, to: item.url, copy: copy) }
    case .app, .file:
      // A document pinned on its own has nothing to receive files with.
      guard item.kind == .app else { return tell("Drop files on a folder or an app.") }
      NSWorkspace.shared.open(files, withApplicationAt: item.url, configuration: .init()) { [weak self] _, error in
        if let error { Task { @MainActor in self?.tell(error.localizedDescription) } }
      }
    case .script, .shortcut: run(item, with: files)
    case .airdrop: airDrop(files)
    case .trash:
      NSWorkspace.shared.recycle(files) { [weak self] moved, error in
        Task { @MainActor in
          if let error { return self?.tell(error.localizedDescription) ?? () }
          let changes = moved.map { OrbitFiles.Change(from: $0.key, to: $0.value, moved: true) }
          self?.tell("Moved \(Self.count(changes.count)) to the Trash", undo: changes)
        }
      }
    }
  }

  private func file(into folder: URL, _ work: @escaping @Sendable () throws -> [OrbitFiles.Change]) {
    Task {
      do {
        let changes = try await Task.detached(priority: .userInitiated, operation: work).value
        guard !changes.isEmpty else { return }
        let verb = changes.allSatisfy(\.moved) ? "Moved" : "Added"
        tell("\(verb) \(Self.count(changes.count)) to \(folder.lastPathComponent)", undo: changes)
      } catch { tell(error.localizedDescription) }
    }
  }

  static func count(_ number: Int) -> String { number == 1 ? "1 item" : "\(number) items" }

  private func airDrop(_ items: [Any]) {
    guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: items)
    else { return tell("AirDrop can’t send that.") }
    NSApp.activate()
    service.perform(withItems: items)
  }

  private func paste(into item: OrbitItem) {
    guard let content = OrbitFiles.content(of: .general) else {
      return tell("There is nothing on the clipboard to paste.")
    }
    switch (item.kind, content) {
    case (.folder, _):
      file(into: item.url) { try OrbitFiles.paste(content, into: item.url) }
    case (.app, .files(let files)), (.script, .files(let files)), (.shortcut, .files(let files)):
      deliver(files, to: item, copy: true)
    case (.app, _):
      guard AXIsProcessTrusted() else {
        return tell("Allow Accessibility for Sweetmac to paste into an app.")
      }
      NSWorkspace.shared.openApplication(at: item.url, configuration: .init()) { app, _ in
        guard let pid = app?.processIdentifier else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
          // Only paste if that app really did come to the front.
          guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
          for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
          }
        }
      }
    case (.airdrop, .files(let files)): airDrop(files)
    case (.airdrop, .text(let text)): airDrop([text])
    default: tell("\(item.name) can’t take what is on the clipboard.")
    }
  }

  private func run(_ item: OrbitItem, with files: [URL]) {
    let process = Process()
    let paths = files.map(\.path)
    if item.kind == .shortcut {
      process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
      process.arguments = ["run", item.path] + paths.flatMap { ["--input-path", $0] }
    } else {
      let (tool, leading): (String, [String]) =
        switch item.url.pathExtension.lowercased() {
        case _ where FileManager.default.isExecutableFile(atPath: item.path): (item.path, [])
        case "scpt", "applescript": ("/usr/bin/osascript", [item.path])
        case "py": ("/usr/bin/env", ["python3", item.path])
        case "rb": ("/usr/bin/env", ["ruby", item.path])
        default: ("/bin/zsh", [item.path])
        }
      process.executableURL = URL(fileURLWithPath: tool)
      process.arguments = leading + paths
    }
    process.currentDirectoryURL = DockFiles.home
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let name = item.name
    process.terminationHandler = { [weak self] done in
      let status = done.terminationStatus
      Task { @MainActor in self?.tell(status == 0 ? "\(name) finished" : "\(name) failed (\(status))") }
    }
    do { try process.run() } catch { tell("Couldn’t run \(name). \(error.localizedDescription)") }
  }

  // MARK: Notices

  private func tell(_ text: String, undo changes: [OrbitFiles.Change] = []) {
    dismissNotice()
    guard enabled, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
    else { return }
    let panel = Panel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    let host = FirstClickHostingView(
      rootView: OrbitNotice(
        text: text,
        undo: changes.isEmpty
          ? nil
          : { [weak self] in
            do {
              try OrbitFiles.undo(changes)
              self?.dismissNotice()
            } catch { self?.tell("Couldn’t undo. \(error.localizedDescription)") }
          }))
    panel.contentView = host
    let size = host.fittingSize
    let area = screen.visibleFrame
    panel.setFrame(
      NSRect(x: area.midX - size.width / 2, y: area.minY + 40, width: size.width, height: size.height), display: true)
    panel.orderFrontRegardless()
    notice = panel
    noticeTimer = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(changes.isEmpty ? 3 : 7)) } catch { return }
      self?.dismissNotice()
    }
  }

  private func dismissNotice() {
    noticeTimer?.cancel()
    notice?.orderOut(nil)
    notice = nil
  }
}

import ApplicationServices
import Combine
import SwiftUI

/// Modifier keys on the right side, which are rarely needed for typing.
enum WindowTrigger: String, CaseIterable, Identifiable {
  case rightOption = "Right Option ⌥"
  case rightCommand = "Right Command ⌘"
  case rightControl = "Right Control ⌃"
  case function = "Fn"
  var id: Self { self }
  var key: Int64 {
    switch self {
    case .rightOption: 61
    case .rightCommand: 54
    case .rightControl: 62
    case .function: 63
    }
  }
  var flag: CGEventFlags {
    switch self {
    case .rightOption: .maskAlternate
    case .rightCommand: .maskCommand
    case .rightControl: .maskControl
    case .function: .maskSecondaryFn
    }
  }
}

/// Keys that, held while dragging, move a window from anywhere in it. With Shift they resize it.
enum WindowGrab: String, CaseIterable, Identifiable {
  case off = "Off"
  case controlCommand = "⌃⌘"
  case optionCommand = "⌥⌘"
  case controlOptionCommand = "⌃⌥⌘"
  var id: Self { self }

  private var flags: CGEventFlags {
    switch self {
    case .off: []
    case .controlCommand: [.maskControl, .maskCommand]
    case .optionCommand: [.maskAlternate, .maskCommand]
    case .controlOptionCommand: [.maskControl, .maskAlternate, .maskCommand]
    }
  }

  /// Whether exactly these keys are held, and if the drag should resize. Nil when it isn't ours.
  func resizes(_ held: CGEventFlags) -> Bool? {
    guard self != .off, held.intersection([.maskControl, .maskAlternate, .maskCommand]) == flags else { return nil }
    return held.contains(.maskShift)
  }
}

/// Holding the trigger shows a dial around the pointer; moving or pressing a key picks a place
/// for the front window, and letting go puts it there.
@MainActor final class WindowController: ObservableObject {
  static let shared = WindowController()

  private let defaults: UserDefaults
  @Published var trigger: WindowTrigger {
    didSet { if !yielding { defaults.set(trigger.rawValue, forKey: "windowTrigger") } }
  }
  /// While the key is being moved out of the way, which isn't anybody's choice to remember.
  private var yielding = false
  @Published var gap: Int { didSet { defaults.set(gap, forKey: "windowGap") } }
  @Published var showDial: Bool { didSet { defaults.set(showDial, forKey: "windowDial") } }
  @Published var showPreview: Bool { didSet { defaults.set(showPreview, forKey: "windowPreview") } }
  @Published var margin: Int { didSet { defaults.set(margin, forKey: "windowMargin") } }
  @Published var dragToSnap: Bool { didSet { defaults.set(dragToSnap, forKey: "windowDrag") } }
  @Published var swipeToSnap: Bool { didSet { defaults.set(swipeToSnap, forKey: "windowSwipe") } }
  @Published var grab: WindowGrab { didSet { defaults.set(grab.rawValue, forKey: "windowGrab") } }
  @Published private(set) var needsAccess = false
  @Published private(set) var choice: WindowAction?

  private struct Session {
    let window: AXUIElement
    let frame: CGRect
    let origin: CGPoint
    var screen: NSScreen
    var step = 0
  }
  private var session: Session?
  /// Where windows were before they were first moved, to put them back.
  private var originals: [(window: AXUIElement, frame: CGRect)] = []
  var pointerMonitors: [Any] = []
  var drag: (window: AXUIElement, from: CGRect, title: Bool, moving: Bool, target: CGRect?)?
  var swipe: (window: AXUIElement, frame: CGRect, by: CGSize)?
  var held: WindowHold?
  private var snap: Panel?
  /// The last shortcut, so that pressing it again steps through sizes.
  private var repeated: (command: WindowCommand, step: Int, frame: CGRect)?
  private var port: CFMachPort?
  private var source: CFRunLoopSource?
  private var observation: AnyCancellable?
  private var retry: Timer?
  private var tracking: Timer?
  private var dial: Panel?
  private var preview: Panel?
  private var enabled = false
  private var began = Date.distantPast
  private var swallowed: Set<Int64> = []

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    trigger = defaults.string(forKey: "windowTrigger").flatMap(WindowTrigger.init) ?? .rightOption
    gap = defaults.object(forKey: "windowGap") as? Int ?? 8
    showDial = defaults.object(forKey: "windowDial") as? Bool ?? true
    showPreview = defaults.object(forKey: "windowPreview") as? Bool ?? true
    margin = defaults.integer(forKey: "windowMargin")
    dragToSnap = defaults.object(forKey: "windowDrag") as? Bool ?? true
    swipeToSnap = defaults.object(forKey: "windowSwipe") as? Bool ?? true
    grab = defaults.string(forKey: "windowGrab").flatMap(WindowGrab.init) ?? .off
  }

  func observe() {
    observation = UtilityStore.shared.$installations
      .map { $0["windows"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] on in self?.setEnabled(on) }
  }

  private func setEnabled(_ on: Bool) {
    guard on != enabled else { return }
    enabled = on
    retry?.invalidate()
    retry = nil
    WindowShortcuts.shared.setEnabled(on)
    Switcher.shared.setAvailable(on)
    guard on else {
      stopPointer()
      removeTap()
      end(apply: false)
      needsAccess = false
      return
    }
    refresh()
    // Permission can be given or taken away at any time.
    retry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
  }

  private func refresh() {
    let working = AXIsProcessTrusted() && installTap()
    if !working { removeTap() }
    if needsAccess == working { needsAccess = !working }
    if working { startPointer() } else { stopPointer() }
  }

  /// Moves the dial off keys another feature uses, or back once they are free. A key somebody picked stays.
  func makeWay(for taken: Set<Int64>) {
    guard defaults.string(forKey: "windowTrigger") == nil, let free = WindowTrigger.free(besides: taken), free != trigger
    else { return }
    yielding = true
    trigger = free
    yielding = false
  }

  func requestAccess() {
    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
  }

  // MARK: Events

  private func installTap() -> Bool {
    guard port == nil else { return true }
    let mask = [CGEventType.flagsChanged, .keyDown, .keyUp, .leftMouseDown, .leftMouseUp]
      .reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
        callback: { _, type, event, context in
          let same = Unmanaged.passUnretained(event)
          guard let context else { return same }
          let controller = Unmanaged<WindowController>.fromOpaque(context).takeUnretainedValue()
          return MainActor.assumeIsolated { controller.swallows(type, event) } ? nil : same
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return false }
    let source = CFMachPortCreateRunLoopSource(nil, port, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    self.port = port
    self.source = source
    return true
  }

  private func removeTap() {
    if let port {
      CGEvent.tapEnable(tap: port, enable: false)
      CFMachPortInvalidate(port)
    }
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    port = nil
    source = nil
  }

  private func swallows(_ type: CGEventType, _ event: CGEvent) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      end(apply: false)
      if let port { CGEvent.tapEnable(tap: port, enable: true) }
      return false
    }
    let key = event.getIntegerValueField(.keyboardEventKeycode)
    switch type {
    case .flagsChanged:
      if key == trigger.key && event.flags.contains(trigger.flag) {
        begin()
      } else if session != nil {
        // Letting go applies the choice. Another modifier means this was a different shortcut.
        end(apply: key == trigger.key)
      }
      return false
    case .keyDown:
      guard session != nil else { return false }
      if key == 53 {
        end(apply: false)
      } else if key == 6 {
        restore()
      } else if let action = WindowAction.keys[Int(key)] {
        choose(action, repeated: true)
      } else {
        end(apply: false)
        return false
      }
      swallowed.insert(key)
      return true
    case .keyUp: return swallowed.remove(key) != nil
    case .leftMouseDown:
      if let resize = grab.resizes(event.flags), take(resize: resize) {
        end(apply: false)
        swallowed.insert(-1)
        return true
      }
      // A click steps through the sizes that have no direction.
      guard session != nil, choice != nil || Date().timeIntervalSince(began) > 0.15 else { return false }
      let order: [WindowAction] = [.maximize, .almostMaximize, .center]
      choose(order[((choice.flatMap(order.firstIndex) ?? -1) + 1) % order.count], repeated: false)
      swallowed.insert(-1)
      return true
    case .leftMouseUp:
      letGo()
      return swallowed.remove(-1) != nil
    default: return false
    }
  }

  // MARK: Session

  private func begin() {
    guard session == nil, let window = Self.frontWindow(), let frame = Self.frame(of: window) else { return }
    let mouse = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { $0.frame.intersects(frame) && $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
    guard let screen = screen ?? NSScreen.main else { return }
    session = Session(window: window, frame: frame, origin: mouse, screen: screen)
    choice = nil
    began = Date()
    var last = mouse
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let session = self.session else { return }
        // A brief tap of the key shouldn't flash anything.
        if self.showDial && self.dial == nil && Date().timeIntervalSince(self.began) > 0.15 { self.showDialPanel() }
        let now = NSEvent.mouseLocation
        guard now != last else { return }
        last = now
        let delta = CGSize(width: now.x - session.origin.x, height: now.y - session.origin.y)
        if let action = WindowAction.toward(delta), action != self.choice { self.choose(action, repeated: false) }
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    tracking = timer
  }

  private func choose(_ action: WindowAction, repeated: Bool) {
    guard var next = session else { return }
    next.step = repeated && choice == action ? next.step + 1 : 0
    session = next
    choice = action
    if showPreview { showPreviewPanel() }
    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
  }

  private var target: CGRect? {
    guard let session, let choice else { return nil }
    return snapped(choice, on: session.screen, window: session.frame.size, step: session.step)
  }

  /// The space windows are placed in on a screen.
  private func area(of screen: NSScreen) -> CGRect {
    screen.visibleFrame.insetBy(dx: CGFloat(margin), dy: CGFloat(margin))
  }

  func snapped(_ action: WindowAction, on screen: NSScreen, window: CGSize, step: Int = 0) -> CGRect {
    action.frame(in: area(of: screen), window: window, gap: CGFloat(gap), step: step)
  }

  /// Moves a window, remembering where it was.
  func move(_ window: AXUIElement, from frame: CGRect, to target: CGRect) {
    remember(window, frame)
    Self.set(target, of: window)
  }

  func remember(_ window: AXUIElement, _ frame: CGRect) {
    guard !originals.contains(where: { CFEqual($0.window, window) }) else { return }
    originals.append((window, frame))
    if originals.count > 50 { originals.removeFirst() }
  }

  func putBack(_ window: AXUIElement) {
    guard let index = originals.firstIndex(where: { CFEqual($0.window, window) }) else { return }
    Self.set(originals.remove(at: index).frame, of: window)
  }

  /// The frame a shortcut asks for. Nil for putting back.
  private func frame(_ command: WindowCommand, for window: CGRect, on screen: NSScreen, step: Int) -> CGRect? {
    let area = area(of: screen), space = CGFloat(gap)
    let inner = area.insetBy(dx: space, dy: space)
    switch command {
    case .place(let action): return snapped(action, on: screen, window: window.size, step: step)
    case .leftTwoThirds: return snapped(.left, on: screen, window: window.size, step: 1)
    case .rightTwoThirds: return snapped(.right, on: screen, window: window.size, step: 1)
    case .maximizeHeight:
      return CGRect(x: window.minX, y: inner.minY, width: window.width, height: inner.height)
    case .larger, .smaller:
      let by: CGFloat = command == .larger ? 30 : -30
      let next = window.insetBy(dx: -by, dy: -by)
      let size = CGSize(width: min(max(next.width, 200), inner.width), height: min(max(next.height, 150), inner.height))
      return CGRect(
        x: min(max(window.midX - size.width / 2, inner.minX), inner.maxX - size.width),
        y: min(max(window.midY - size.height / 2, inner.minY), inner.maxY - size.height),
        width: size.width, height: size.height
      ).integral
    case .custom(let id):
      return WindowShortcuts.shared.custom.first { $0.id == id }?.frame(in: area, gap: space)
    case .nextDisplay, .previousDisplay:
      let screens = NSScreen.screens
      guard screens.count > 1, let at = screens.firstIndex(of: screen) else { return nil }
      let other = self.area(of: screens[(at + (command == .nextDisplay ? 1 : screens.count - 1)) % screens.count])
      let size = CGSize(width: min(window.width, other.width), height: min(window.height, other.height))
      return CGRect(x: other.midX - size.width / 2, y: other.midY - size.height / 2, width: size.width, height: size.height)
        .integral
    case .restore, .workspace: return nil
    }
  }

  func perform(_ command: WindowCommand) {
    guard AXIsProcessTrusted() else { return requestAccess() }
    if case .workspace(let id) = command {
      let shortcuts = WindowShortcuts.shared
      if let workspace = shortcuts.workspaces.first(where: { $0.id == id }) { shortcuts.restore(workspace) }
      return
    }
    guard let window = Self.frontWindow(), let now = Self.frame(of: window),
      let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: now.midX, y: now.midY)) }) ?? NSScreen.main
    else { return }
    if command == .restore { return putBack(window) }
    // Pressed again on the window it just placed.
    let again = repeated.map { $0.command == command && Self.frame(of: window) == $0.frame } ?? false
    let step = again ? (repeated?.step ?? 0) + 1 : 0
    guard let target = frame(command, for: now, on: screen, step: step) else { return }
    move(window, from: now, to: target)
    repeated = (command, step, Self.frame(of: window) ?? target)
  }

  func showSnap(_ target: CGRect?) {
    guard let target, showPreview else {
      snap?.orderOut(nil)
      snap = nil
      return
    }
    if snap == nil {
      let panel = overlay(target)
      panel.contentView = NSHostingView(rootView: WindowPreview())
      snap = panel
    }
    snap?.setFrame(target, display: true)
    snap?.orderFrontRegardless()
  }

  private func restore() {
    guard let session, let index = originals.firstIndex(where: { CFEqual($0.window, session.window) }) else {
      return end(apply: false)
    }
    Self.set(originals.remove(at: index).frame, of: session.window)
    end(apply: false)
  }

  private func end(apply: Bool) {
    if apply, let session, let target {
      move(session.window, from: session.frame, to: target)
    }
    session = nil
    choice = nil
    tracking?.invalidate()
    tracking = nil
    dial?.orderOut(nil)
    dial = nil
    preview?.orderOut(nil)
    preview = nil
  }

  // MARK: Panels

  private func showDialPanel() {
    guard let origin = session?.origin else { return }
    let side: CGFloat = 140
    let panel = overlay(CGRect(x: origin.x - side / 2, y: origin.y - side / 2, width: side, height: side))
    panel.contentView = NSHostingView(rootView: WindowDial(controller: self))
    panel.orderFrontRegardless()
    dial = panel
  }

  private func showPreviewPanel() {
    guard let target else { return }
    if preview == nil {
      let panel = overlay(target)
      panel.contentView = NSHostingView(rootView: WindowPreview())
      panel.orderFrontRegardless()
      preview = panel
      dial?.orderFrontRegardless()
    } else {
      preview?.setFrame(target, display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
  }

  private func overlay(_ frame: CGRect) -> Panel {
    let panel = Panel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    return panel
  }

  // MARK: Accessibility

  static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
  }

  private static func frontWindow() -> AXUIElement? {
    guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    // An app that has stopped responding must not stall key presses.
    AXUIElementSetMessagingTimeout(element, 0.25)
    guard let window = value(element, kAXFocusedWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID()
    else { return nil }
    return (window as! AXUIElement)
  }

  /// Accessibility measures from the top of the main screen; AppKit from its bottom.
  nonisolated static func flipped(_ rect: CGRect, mainHeight: CGFloat) -> CGRect {
    CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
  }

  static func frame(of window: AXUIElement) -> CGRect? {
    var origin = CGPoint.zero, size = CGSize.zero
    guard let position = value(window, kAXPositionAttribute), let extent = value(window, kAXSizeAttribute),
      AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(extent as! AXValue, .cgSize, &size),
      let main = NSScreen.screens.first
    else { return nil }
    return flipped(CGRect(origin: origin, size: size), mainHeight: main.frame.height)
  }

  static func set(origin: CGPoint, of window: AXUIElement) {
    var point = origin
    guard let position = AXValueCreate(.cgPoint, &point) else { return }
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
  }

  static func set(size: CGSize, of window: AXUIElement) {
    var size = size
    guard let extent = AXValueCreate(.cgSize, &size) else { return }
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent)
  }

  static func set(_ frame: CGRect, of window: AXUIElement) {
    guard let main = NSScreen.screens.first else { return }
    var rect = flipped(frame, mainHeight: main.frame.height)
    guard let position = AXValueCreate(.cgPoint, &rect.origin), let size = AXValueCreate(.cgSize, &rect.size)
    else { return }
    // Size first, so the move isn't limited by the old size; again in case the screen clipped it.
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, size)
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, size)
  }
}

import UniformTypeIdentifiers
import SwiftUI
import AppKit
import Combine

/// Switches desktops by hiding one set of apps and showing another. It is instant and needs no
/// permission, but it works with whole apps: all of an app's windows go together.
@MainActor final class DesktopController: ObservableObject {
  static let shared = DesktopController()

  let store: DesktopStore
  private var changes: AnyCancellable?
  /// Hidden here, so that nothing is stranded when desktops are turned off.
  private var hidden: Set<pid_t> = []
  private var last: UUID?
  private var label: Panel?

  init(store: DesktopStore? = nil) {
    let store = store ?? DesktopStore()
    self.store = store
    changes = store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
  }

  private static func regular() -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter {
      $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier
    }
  }

  /// The apps with a window on screen, frontmost first. Window owners need no permission.
  static func showing() -> [String] {
    let windows =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
      ?? []
    let apps = Dictionary(regular().map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
    var found: [String] = []
    for window in windows where window[kCGWindowLayer as String] as? Int == 0 {
      guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, let app = apps[pid], !app.isHidden,
        let id = app.bundleIdentifier, !found.contains(id)
      else { continue }
      found.append(id)
    }
    return found
  }

  func go(to id: UUID) {
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    let from = store.current
    guard let target = store.go(to: id, showing: Self.showing(), front: front) else { return }
    last = from
    let wanted = Set(target.apps)
    for app in Self.regular() {
      if wanted.contains(app.bundleIdentifier ?? "") {
        app.unhide()
        hidden.remove(app.processIdentifier)
      } else if !app.isHidden {
        app.hide()
        hidden.insert(app.processIdentifier)
      }
    }
    let lead = target.front ?? target.apps.first
    Self.regular().first { $0.bundleIdentifier == lead }?.activate()
  }

  func back() {
    if let last { go(to: last) }
  }

  /// Names a desktop and its apps above the shelf while the pointer is on its icon, as the Dock
  /// names what you point at.
  func hover(_ desktop: Desktop?) {
    label?.orderOut(nil)
    label = nil
    guard let desktop else { return }
    let pointer = NSEvent.mouseLocation
    let number = store.desktops.firstIndex { $0.id == desktop.id }.map { $0 + 1 }
    let host = NSHostingView(
      rootView: DesktopLabel(name: desktop.name, apps: apps(of: desktop), keys: number.map { "⌃⌥\($0)" }))
    let size = host.fittingSize
    host.sizingOptions = []
    let top = DockShelfController.shared.top(at: pointer) ?? pointer.y + 30
    let screen = NSScreen.screens.first { $0.frame.contains(pointer) }?.visibleFrame ?? .zero
    let x = min(max(pointer.x - size.width / 2, screen.minX + 4), screen.maxX - size.width - 4)
    let panel = Panel(
      contentRect: CGRect(x: x, y: top + 6, width: size.width, height: size.height),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .popUpMenu
    panel.ignoresMouseEvents = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.contentView = host
    panel.orderFrontRegardless()
    label = panel
  }

  func setAlerts(_ on: Bool, of id: UUID) {
    if on {
      _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    store.setAlerts(on, of: id)
    ShelfAlerts.shared.update(active: store.desktops.contains { $0.alerts == true })
    objectWillChange.send()
  }

  /// Puts an app on a desktop without it having to be open first.
  func addApp(to id: UUID) {
    let picker = NSOpenPanel()
    picker.directoryURL = URL(fileURLWithPath: "/Applications")
    picker.allowedContentTypes = [.applicationBundle]
    picker.allowsMultipleSelection = true
    picker.prompt = "Add"
    NSApp.activate(ignoringOtherApps: true)
    guard picker.runModal() == .OK else { return }
    for url in picker.urls {
      if let app = Bundle(url: url)?.bundleIdentifier { store.move(app, to: id) }
    }
    objectWillChange.send()
  }

  /// The app in front, which is the one a menu on the shelf would move.
  var frontApp: NSRunningApplication? {
    let front = NSWorkspace.shared.frontmostApplication
    return Self.regular().first { $0.processIdentifier == front?.processIdentifier }
  }

  func move(_ app: NSRunningApplication, to id: UUID) {
    guard let bundle = app.bundleIdentifier else { return }
    store.move(bundle, to: id)
    if id == store.current {
      app.unhide()
      hidden.remove(app.processIdentifier)
      app.activate()
    } else {
      app.hide()
      hidden.insert(app.processIdentifier)
    }
  }

  func rename(_ desktop: Desktop) {
    let alert = NSAlert()
    alert.messageText = "Rename Desktop"
    alert.addButton(withTitle: "Rename")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
    field.stringValue = desktop.name
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    NSApp.activate(ignoringOtherApps: true)
    let name = alert.runModal() == .alertFirstButtonReturn ? field.stringValue.trimmingCharacters(in: .whitespaces) : ""
    if !name.isEmpty { store.rename(desktop.id, to: name) }
  }

  /// A new desktop starts empty, so go to it.
  func add() {
    if let next = store.add() { go(to: next.id) }
  }

  /// The apps to picture on a desktop: what is on screen for the current one.
  func apps(of desktop: Desktop) -> [String] {
    desktop.apps.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
  }

  /// Keeps the current desktop's picture up to date.
  func tick() {
    let showing = Self.showing()
    // Mission Control and full screen leave nothing to see for a moment.
    guard !showing.isEmpty else { return }
    // Order follows the screen, which would reshuffle the icons at every click.
    let known = store.active?.apps ?? []
    let apps = known.filter(showing.contains) + showing.filter { !known.contains($0) }
    store.remember(apps: apps, front: showing.first)
  }

  func stop() {
    hover(nil)
    guard !hidden.isEmpty else { return }
    for app in NSWorkspace.shared.runningApplications where hidden.contains(app.processIdentifier) { app.unhide() }
    hidden = []
  }
}

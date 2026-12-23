import SwiftUI

/// One notification taken over from macOS, kept in memory only.
struct ShelfAlert: Identifiable, Equatable {
  /// The notification's own identifier.
  let id: String
  let app: String
  let appName: String
  var title: String
  var body: String
  var due = Date()
}

/// Shows the notifications of chosen desktops' apps above the Dock Shelf instead of in macOS's
/// corner. macOS has no way to hand them over, so each banner is read through Accessibility as it
/// appears and then closed. Also reads the Dock's badge counts.
@MainActor final class ShelfAlerts: ObservableObject {
  static let shared = ShelfAlerts()

  @Published private(set) var alerts: [ShelfAlert] = []
  @Published private(set) var badges: [String: Int] = [:]
  @Published private(set) var showing = false

  private var watching: Task<Void, Never>?
  private var panel: Panel?
  private var hiding: Task<Void, Never>?
  private var ticks = 0

  /// Runs while some desktop wants its notifications here.
  func update(active: Bool) {
    if !active {
      watching?.cancel()
      watching = nil
      alerts = []
      badges = [:]
      hide()
      return
    }
    guard watching == nil else { return }
    watching = Task { [weak self] in
      while !Task.isCancelled {
        self?.tick()
        try? await Task.sleep(for: .milliseconds(400))
      }
    }
  }

  /// The apps of every desktop that has notifications on, by identifier and the name banners use.
  private func wanted() -> [(id: String, name: String)] {
    let ids = DesktopController.shared.store.desktops.filter { $0.alerts == true }.flatMap(\.apps)
    return ids.compactMap { id in
      if let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first,
        let name = running.localizedName
      {
        return (id, name)
      }
      guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
      return (id, FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
    }
  }

  private func tick() {
    ticks += 1
    // Waking snoozed ones.
    let now = Date()
    if alerts.contains(where: { $0.due > now.addingTimeInterval(-0.5) && $0.due <= now }) { show() }
    guard AXIsProcessTrusted() else { return }
    let apps = wanted()
    if ticks % 5 == 1 { readBadges(apps) }
    for banner in Self.banners() {
      guard let id = WindowController.value(banner, "AXIdentifier") as? String,
        let text = WindowController.value(banner, kAXDescriptionAttribute) as? String,
        let app = Self.sender(of: text, among: apps)
      else { continue }
      var parts: [String: String] = [:]
      for child in WindowController.value(banner, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        if let key = WindowController.value(child, "AXIdentifier") as? String {
          parts[key] = WindowController.value(child, kAXValueAttribute) as? String
        }
      }
      let body = [parts["subtitle"], parts["body"]].compactMap { $0 }.joined(separator: "\n")
      let alert = ShelfAlert(id: id, app: app.id, appName: app.name, title: parts["title"] ?? app.name, body: body)
      // Only once it is safely held here is it taken off the screen.
      if !alerts.contains(where: { $0.id == id }) {
        alerts.insert(alert, at: 0)
        alerts = Array(alerts.prefix(20))
        show()
      }
      Self.close(banner)
    }
  }

  private func readBadges(_ apps: [(id: String, name: String)]) {
    var next: [String: Int] = [:]
    if let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first {
      let element = AXUIElementCreateApplication(dock.processIdentifier)
      AXUIElementSetMessagingTimeout(element, 0.2)
      for list in WindowController.value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        for item in WindowController.value(list, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
          guard let label = WindowController.value(item, "AXStatusLabel") as? String,
            let title = WindowController.value(item, kAXTitleAttribute) as? String,
            let app = apps.first(where: { $0.name == title })
          else { continue }
          // A dot with no number still counts as one.
          next[app.id] = Int(label) ?? 1
        }
      }
    }
    if next != badges { badges = next }
  }

  /// The number on a desktop's icon.
  func count(for desktop: Desktop) -> Int {
    guard desktop.alerts == true else { return 0 }
    let held = alerts.filter { desktop.apps.contains($0.app) }.count
    return max(held, desktop.apps.reduce(0) { $0 + (badges[$1] ?? 0) })
  }

  /// A banner describes itself as "App, title, message".
  nonisolated static func sender(of description: String, among apps: [(id: String, name: String)]) -> (id: String, name: String)? {
    apps.first { description == $0.name || description.hasPrefix($0.name + ", ") }
  }

  /// The banners on screen. Nothing while Notification Center is open, so that its history is
  /// never touched.
  private static func banners() -> [AXUIElement] {
    guard
      let center = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first
    else { return [] }
    let element = AXUIElementCreateApplication(center.processIdentifier)
    AXUIElementSetMessagingTimeout(element, 0.2)
    var found: [AXUIElement] = []
    var open = false
    func walk(_ node: AXUIElement, depth: Int) {
      let subrole = WindowController.value(node, kAXSubroleAttribute) as? String
      let identifier = WindowController.value(node, "AXIdentifier") as? String
      if identifier == "AXNotificationListItems" || identifier == "widget-editor-button" { open = true }
      if subrole == "AXNotificationCenterBanner" || subrole == "AXNotificationCenterAlert" {
        found.append(node)
        return
      }
      guard depth < 7 else { return }
      for child in WindowController.value(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        walk(child, depth: depth + 1)
      }
    }
    for window in WindowController.value(element, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
      walk(window, depth: 0)
    }
    return open ? [] : found
  }

  private static func close(_ banner: AXUIElement) {
    var names: CFArray?
    AXUIElementCopyActionNames(banner, &names)
    if let close = (names as? [String])?.first(where: { $0.hasPrefix("Name:Close") || $0.hasPrefix("Name:Clear") }) {
      AXUIElementPerformAction(banner, close as CFString)
    }
  }

  // MARK: What you can do with one

  func open(_ alert: ShelfAlert) {
    dismiss(alert)
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: alert.app) else { return }
    NSRunningApplication.runningApplications(withBundleIdentifier: alert.app).first?.unhide()
    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
  }

  func snooze(_ alert: ShelfAlert, minutes: Double) {
    guard let index = alerts.firstIndex(where: { $0.id == alert.id }) else { return }
    alerts[index].due = Date().addingTimeInterval(minutes * 60)
    resize()
  }

  func dismiss(_ alert: ShelfAlert) {
    alerts.removeAll { $0.id == alert.id }
    resize()
  }

  var waiting: [ShelfAlert] { alerts.filter { $0.due <= Date() } }

  // MARK: The bubble

  /// Clicking a badge shows or puts away the messages.
  func toggle() {
    if showing { hide() } else { show(stay: true) }
  }

  func show(stay: Bool = false) {
    guard !waiting.isEmpty else { return }
    if panel == nil {
      let next = Panel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      next.isOpaque = false
      next.backgroundColor = .clear
      next.level = .popUpMenu
      next.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      next.hidesOnDeactivate = false
      next.isReleasedWhenClosed = false
      let host = NSHostingView(rootView: AlertStack(alerts: self))
      host.sizingOptions = []
      next.contentView = host
      panel = next
    }
    showing = true
    resize()
    panel?.orderFrontRegardless()
    hiding?.cancel()
    // It folds into the badge after a while, unless the pointer is on it.
    hiding = stay ? nil : Task { [weak self] in
      try? await Task.sleep(for: .seconds(12))
      while !Task.isCancelled, self?.panel?.frame.contains(NSEvent.mouseLocation) == true {
        try? await Task.sleep(for: .seconds(2))
      }
      if !Task.isCancelled { self?.hide() }
    }
  }

  private func hide() {
    hiding?.cancel()
    showing = false
    panel?.orderOut(nil)
  }

  private func resize() {
    guard showing, let panel else { return }
    if waiting.isEmpty { return hide() }
    let size = NSHostingView(rootView: AlertStack(alerts: self)).fittingSize
    guard let screen = NSScreen.screens.first?.visibleFrame else { return }
    let shelf = DockShelfController.shared.frame(.left)
    let x = min(max(shelf?.minX ?? screen.minX + 8, screen.minX + 4), screen.maxX - size.width - 4)
    let y = (shelf?.maxY ?? screen.minY + 8) + 6
    panel.setFrame(CGRect(x: x, y: y, width: size.width, height: size.height), display: true)
  }
}

struct AlertStack: View {
  @ObservedObject var alerts: ShelfAlerts

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      let waiting = alerts.waiting
      if waiting.count > 3 {
        Text("\(waiting.count - 3) more").font(.system(size: 11)).padding(.horizontal, 10).padding(.vertical, 4)
          .widgetGlass(Capsule())
      }
      ForEach(waiting.prefix(3).reversed()) { card($0) }
    }
    .padding(6)
    .fixedSize()
  }

  private func card(_ alert: ShelfAlert) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 9) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: alert.app) {
          Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 30, height: 30)
        }
        VStack(alignment: .leading, spacing: 2) {
          Text(alert.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
          Text(alert.body).font(.system(size: 12)).lineLimit(3)
          Text(alert.appName).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        Button { alerts.dismiss(alert) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
          .buttonStyle(.plain).accessibilityLabel("Dismiss")
      }
      HStack(spacing: 6) {
        Button("Open") { alerts.open(alert) }
        Menu("Snooze") {
          Button("10 minutes") { alerts.snooze(alert, minutes: 10) }
          Button("1 hour") { alerts.snooze(alert, minutes: 60) }
          Button("3 hours") { alerts.snooze(alert, minutes: 180) }
        }
        .fixedSize()
      }
      .controlSize(.small)
    }
    .padding(10)
    .frame(width: 300, alignment: .leading)
    .widgetGlass(RoundedRectangle(cornerRadius: 14, style: .continuous))
  }
}

import AppKit
import Quartz

/// What a right-click on a shelved file offers, much as in the Finder.
@MainActor enum DockFileMenu {
  final class Item: NSMenuItem {
    private var run: (() -> Void)?

    convenience init(_ title: String, _ run: @escaping () -> Void) {
      self.init(title: title, action: #selector(pick), keyEquivalent: "")
      self.run = run
      target = self
    }

    @objc private func pick() { run?() }
  }

  private static var preview: NSPanel?

  static func make(
    _ urls: [URL], remove: (([URL]) -> Void)?, removeTitle: String = "Remove from Shelf",
    changed: @escaping () -> Void
  ) -> NSMenu {
    let menu = NSMenu()
    guard let first = urls.first else { return menu }
    let one = urls.count == 1
    func add(_ title: String, _ run: @escaping () -> Void) { menu.addItem(Item(title, run)) }

    add("Open") { urls.forEach { NSWorkspace.shared.open($0) } }
    let apps = NSWorkspace.shared.urlsForApplications(toOpen: first)
    if !apps.isEmpty {
      let choices = NSMenu()
      for app in apps.prefix(15) {
        let item = Item(FileManager.default.displayName(atPath: app.path)) {
          NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: .init())
        }
        item.image = NSWorkspace.shared.icon(forFile: app.path)
        item.image?.size = NSSize(width: 16, height: 16)
        choices.addItem(item)
      }
      let item = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
      item.submenu = choices
      menu.addItem(item)
    }
    add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    if one {
      add("Quick Look") { look(first) }
      add("Get Info") { info(first) }
    }
    menu.addItem(.separator())
    if one { add("Rename…") { rename(first, then: changed) } }
    add("Duplicate") {
      attempt(then: changed) {
        for url in urls {
          try FileManager.default.copyItem(
            at: url, to: OrbitFiles.free(url.lastPathComponent, in: url.deletingLastPathComponent()))
        }
      }
    }
    add(one ? "Compress “\(first.lastPathComponent)”" : "Compress \(urls.count) Items") {
      compress(urls, then: changed)
    }
    menu.addItem(.separator())
    add("Copy") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.writeObjects(urls as [NSURL])
    }
    add(one ? "Copy Path" : "Copy Paths") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }
    let files = Payload.files(urls)
    if let places = SendTo.menu(for: SendKind(files), load: { files }) {
      let item = NSMenuItem(title: "Send To", action: nil, keyEquivalent: "")
      item.submenu = places
      menu.addItem(item)
    }
    menu.addItem(NSSharingServicePicker(items: urls).standardShareMenuItem)
    menu.addItem(.separator())
    if let remove { add(removeTitle) { remove(urls) } }
    add("Move to Trash") {
      NSWorkspace.shared.recycle(urls) { _, error in
        Task { @MainActor in
          if let error { tell(error.localizedDescription) }
          changed()
        }
      }
    }
    return menu
  }

  private static func attempt(then changed: () -> Void, _ work: () throws -> Void) {
    do { try work() } catch { tell(error.localizedDescription) }
    changed()
  }

  private static func tell(_ text: String) {
    let alert = NSAlert()
    alert.messageText = text
    NSApp.activate()
    alert.runModal()
  }

  private static func look(_ url: URL) {
    preview?.close()
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 720, height: 520), styleMask: [.titled, .closable, .resizable, .utilityWindow],
      backing: .buffered, defer: false)
    panel.title = url.lastPathComponent
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.level = .floating
    if let view = QLPreviewView(frame: panel.contentLayoutRect, style: .normal) {
      view.previewItem = url as NSURL
      panel.contentView = view
    }
    panel.center()
    NSApp.activate()
    panel.makeKeyAndOrderFront(nil)
    preview = panel
  }

  private static func info(_ url: URL) {
    let path = url.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let script = """
      tell application "Finder"
        activate
        open information window of (POSIX file "\(path)" as alias)
      end tell
      """
    FocusGuard.script(script) { _, refused in
      if refused { tell("Allow Sweetmac to control Finder in Privacy & Security → Automation.") }
    }
  }

  private static func rename(_ url: URL, then changed: () -> Void) {
    let alert = NSAlert()
    alert.messageText = "Rename “\(url.lastPathComponent)”"
    let field = NSTextField(string: url.lastPathComponent)
    field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
    alert.accessoryView = field
    alert.addButton(withTitle: "Rename")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    NSApp.activate()
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let name = field.stringValue
    guard !name.isEmpty, name != url.lastPathComponent, !name.contains("/") else { return }
    attempt(then: changed) {
      // Moving refuses to write over a file already there.
      try FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent(name))
    }
  }

  private static func compress(_ urls: [URL], then changed: @escaping () -> Void) {
    guard let first = urls.first else { return }
    let folder = first.deletingLastPathComponent()
    let name = urls.count == 1 ? first.lastPathComponent + ".zip" : "Archive.zip"
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    process.currentDirectoryURL = folder
    // Files from other folders are stored under their own paths from here.
    process.arguments =
      ["-r", "-y", "-q", OrbitFiles.free(name, in: folder).path, "--"]
      + urls.map { $0.deletingLastPathComponent().path == folder.path ? $0.lastPathComponent : $0.path }
    process.terminationHandler = { done in
      let failed = done.terminationStatus != 0
      Task { @MainActor in
        if failed { tell("Couldn’t compress that.") }
        changed()
      }
    }
    do { try process.run() } catch { tell(error.localizedDescription) }
  }
}

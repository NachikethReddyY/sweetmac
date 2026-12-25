import ApplicationServices
import ScreenCaptureKit
import SwiftUI

/// Point at an app in the Dock to see its windows, or at a folder to see what is in it.
@MainActor final class DockPeek {
  static let shared = DockPeek()
  static let windowsKey = "dockPeek.windows"
  static let foldersKey = "dockPeek.folders"
  static let hideKey = "dockPeek.hide"

  private struct Item {
    let url: URL
    let folder: Bool
    let frame: CGRect
  }

  private var watching: Task<Void, Never>?
  private var panel: Panel?
  private var monitors: [Any] = []
  /// The Dock item under the pointer, and since when.
  private var pointed: (url: URL, since: Date)?
  private var shown: (url: URL, anchor: CGRect)?
  private var left: Date?
  /// Clicked, so it stays shut until the pointer has been elsewhere.
  private var dismissed: URL?
  /// The front app, pressed on its own icon.
  private var pressed: (app: NSRunningApplication, frame: CGRect, at: CGPoint, since: Date)?

  private static func on(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

  func start() {
    guard watching == nil else { return }
    watching = Task { [weak self] in
      while !Task.isCancelled {
        self?.tick()
        try? await Task.sleep(for: .milliseconds(120))
      }
    }
    if let monitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp],
      handler: { [weak self] event in
        MainActor.assumeIsolated {
          if event.type == .leftMouseUp {
            self?.released()
            return
          }
          self?.press(event)
          self?.dismissed = self?.pointed?.url
          self?.close()
        }
      })
    {
      monitors.append(monitor)
    }
  }

  func stop() {
    watching?.cancel()
    watching = nil
    monitors.forEach(NSEvent.removeMonitor)
    monitors = []
    pointed = nil
    dismissed = nil
    pressed = nil
    close()
  }

  // MARK: Clicking the front app's icon

  /// The Dock acts when the button comes up, so the app in front is still the one from before.
  private func press(_ event: NSEvent) {
    pressed = nil
    let pointer = NSEvent.mouseLocation
    guard event.type == .leftMouseDown, UserDefaults.standard.bool(forKey: Self.hideKey), AXIsProcessTrusted(),
      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
      let app = NSWorkspace.shared.frontmostApplication, let item = Self.item(at: pointer, always: true), !item.folder,
      item.url.standardizedFileURL.path == app.bundleURL?.standardizedFileURL.path, Self.showsWindow(app)
    else { return }
    pressed = (app, item.frame, pointer, Date())
  }

  private func released() {
    guard let pressed else { return }
    self.pressed = nil
    let pointer = NSEvent.mouseLocation
    // Holding opens the icon's menu, and dragging moves it.
    guard Self.isClick(from: pressed.at, to: pointer, held: Date().timeIntervalSince(pressed.since)),
      pressed.frame.contains(pointer)
    else { return }
    // After the Dock has told the app about the click, which would bring it back.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
      if pressed.app.isActive { pressed.app.hide() }
    }
  }

  nonisolated static func isClick(from start: CGPoint, to end: CGPoint, held: TimeInterval) -> Bool {
    held < 0.4 && hypot(end.x - start.x, end.y - start.y) < 6
  }

  /// With nothing on screen, a click is for opening a window or bringing one back.
  private static func showsWindow(_ app: NSRunningApplication) -> Bool {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    return (list ?? []).contains {
      $0[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier && $0[kCGWindowLayer as String] as? Int == 0
        && $0[kCGWindowAlpha as String] as? Double != 0
    }
  }

  func close() {
    panel?.orderOut(nil)
    panel = nil
    shown = nil
    left = nil
  }

  private func tick() {
    // A drag out of a folder's list must not take the list away with it.
    guard NSEvent.pressedMouseButtons == 0 else { return }
    let pointer = NSEvent.mouseLocation
    let item = AXIsProcessTrusted() ? Self.item(at: pointer) : nil
    if item?.url != dismissed { dismissed = nil }

    if let panel, let shown {
      // The panel, the icon it belongs to and the way between them.
      let bridge = shown.anchor.union(
        CGRect(x: shown.anchor.minX, y: shown.anchor.maxY, width: shown.anchor.width, height: max(0, panel.frame.minY - shown.anchor.maxY)))
      if panel.frame.insetBy(dx: -8, dy: -8).contains(pointer) || bridge.contains(pointer) {
        left = nil
        if item == nil || item?.url == shown.url { return }
      } else if item == nil {
        if let left, Date().timeIntervalSince(left) > 0.25 { close() } else if left == nil { left = Date() }
        return
      }
    }
    guard let item, item.url != dismissed else {
      pointed = nil
      return
    }
    if pointed?.url != item.url { pointed = (item.url, Date()) }
    // At once when moving along from an open one, after a moment otherwise.
    guard item.url != shown?.url, let pointed, Date().timeIntervalSince(pointed.since) > (panel == nil ? 0.3 : 0.06) else { return }
    show(item)
  }

  // MARK: The Dock

  private static func frame(_ element: AXUIElement) -> CGRect? { WindowController.frame(of: element) }

  /// Only what is turned on for pointing at, unless `always`.
  private static func item(at point: CGPoint, always: Bool = false) -> Item? {
    guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
    let element = AXUIElementCreateApplication(dock.processIdentifier)
    AXUIElementSetMessagingTimeout(element, 0.15)
    for list in WindowController.value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
      guard let bounds = frame(list), bounds.insetBy(dx: -2, dy: -2).contains(point) else { continue }
      for child in WindowController.value(list, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        guard let rect = frame(child), rect.contains(point) else { continue }
        let kind = WindowController.value(child, kAXSubroleAttribute) as? String
        guard kind == "AXApplicationDockItem" || kind == "AXFolderDockItem",
          let url = WindowController.value(child, kAXURLAttribute) as? URL
        else { return nil }
        let folder = kind == "AXFolderDockItem"
        guard always || on(folder ? foldersKey : windowsKey) else { return nil }
        return Item(url: url, folder: folder, frame: rect)
      }
    }
    return nil
  }

  // MARK: Showing

  private func show(_ item: Item) {
    if item.folder {
      place(FolderList(folder: item.url), for: item)
      return
    }
    let path = item.url.standardizedFileURL.path
    guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL.path == path })
    else { return close() }
    let model = PeekModel(app: app)
    if !model.windows.isEmpty {
      place(WindowPeek(model: model), for: item)
      model.capture()
      return
    }
    // Accessibility only lists this desktop's windows; ask the window server about the others.
    close()
    shown = nil
    Task {
      await model.findElsewhere()
      guard pointed?.url == item.url, !model.windows.isEmpty else { return }
      place(WindowPeek(model: model), for: item)
      model.capture()
    }
  }

  private func place(_ view: some View, for item: Item) {
    close()
    let host = FirstClickHostingView(rootView: view)
    let size = host.fittingSize
    host.sizingOptions = []
    let screen = NSScreen.screens.first { $0.frame.intersects(item.frame) } ?? NSScreen.screens.first
    guard let screen else { return }
    let area = screen.frame.insetBy(dx: 6, dy: 6)
    // Above an icon in a Dock along the bottom, beside one in a Dock down a side.
    let dock = UserDefaults(suiteName: "com.apple.dock")
    let magnified = dock?.bool(forKey: "magnification") == true ? CGFloat(dock?.double(forKey: "largesize") ?? 0) : 0
    let clear = max(item.frame.maxY, screen.frame.minY + magnified + 14)
    var origin = CGPoint(x: item.frame.midX - size.width / 2, y: clear + 6)
    if item.frame.midY > screen.frame.minY + 160 {
      origin = CGPoint(
        x: item.frame.midX < screen.frame.midX ? item.frame.maxX + 12 : item.frame.minX - size.width - 12,
        y: item.frame.midY - size.height / 2)
    }
    origin.x = min(max(origin.x, area.minX), area.maxX - size.width)
    origin.y = min(max(origin.y, area.minY), max(area.minY, area.maxY - size.height))
    let next = Panel(
      contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    next.isOpaque = false
    next.backgroundColor = .clear
    next.level = .popUpMenu
    next.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    next.hidesOnDeactivate = false
    next.isReleasedWhenClosed = false
    next.contentView = host
    next.orderFrontRegardless()
    panel = next
    shown = (item.url, item.frame)
  }
}

@MainActor private final class PeekModel: ObservableObject {
  struct Entry: Identifiable {
    let id = UUID()
    /// Nil for a window on another desktop, which Accessibility doesn't hand over.
    let window: AXUIElement?
    let title: String
    let frame: CGRect
    let minimized: Bool
    var image: CGImage?
  }

  let app: NSRunningApplication
  @Published var windows: [Entry] = []

  init(app: NSRunningApplication) {
    self.app = app
    let element = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(element, 0.2)
    windows = (WindowController.value(element, kAXWindowsAttribute) as? [AXUIElement] ?? []).compactMap { window in
      let kind = WindowController.value(window, kAXSubroleAttribute) as? String
      guard kind == kAXStandardWindowSubrole || kind == kAXDialogSubrole,
        let frame = WindowController.frame(of: window)
      else { return nil }
      let title = WindowController.value(window, kAXTitleAttribute) as? String ?? ""
      return Entry(
        window: window, title: title.isEmpty ? app.localizedName ?? "Window" : title, frame: frame,
        minimized: WindowController.value(window, kAXMinimizedAttribute) as? Bool == true)
    }
  }

  /// Needs Screen Recording for the titles that tell real windows from an app's hidden helpers.
  func findElsewhere() async {
    guard CGPreflightScreenCaptureAccess(),
      let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
    else { return }
    windows = content.windows.filter {
      $0.owningApplication?.processID == app.processIdentifier && $0.windowLayer == 0 && $0.frame.width >= 200
        && $0.frame.height >= 150 && !($0.title ?? "").isEmpty
    }.prefix(6).map { Entry(window: nil, title: $0.title ?? "", frame: $0.frame, minimized: false) }
  }

  /// Pictures arrive after the panel, and only with Screen Recording already allowed.
  func capture() {
    guard CGPreflightScreenCaptureAccess() else { return }
    let pid = app.processIdentifier
    Task {
      guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return }
      var spare = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 }
      for index in windows.indices {
        let entry = windows[index]
        let sized = { (window: SCWindow) in window.frame.size == entry.frame.size }
        guard let at = spare.firstIndex(where: { $0.title == entry.title && sized($0) })
          ?? spare.firstIndex(where: sized) ?? spare.firstIndex(where: { $0.title == entry.title })
        else { continue }
        let window = spare.remove(at: at)
        let setup = SCStreamConfiguration()
        let scale = min(600 / max(1, window.frame.width), 320 / max(1, window.frame.height))
        setup.width = max(1, Int(window.frame.width * scale))
        setup.height = max(1, Int(window.frame.height * scale))
        setup.showsCursor = false
        let image = try? await SCScreenshotManager.captureImage(
          contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: setup)
        if windows.indices.contains(index) { windows[index].image = image }
      }
    }
  }

  func show(_ entry: Entry) {
    DockPeek.shared.close()
    app.unhide()
    guard let window = entry.window else {
      // Opening the app is what moves to its desktop; `activate()` is ignored from here.
      if let url = app.bundleURL { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
      return
    }
    AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(
      AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    AXUIElementPerformAction(window, kAXRaiseAction as CFString)
  }

  func minimize(_ entry: Entry) {
    guard let window = entry.window else { return }
    AXUIElementSetAttributeValue(
      window, kAXMinimizedAttribute as CFString, entry.minimized ? kCFBooleanFalse : kCFBooleanTrue)
    DockPeek.shared.close()
  }

  func fullScreen(_ entry: Entry) {
    show(entry)
    if let window = entry.window {
      AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanTrue)
    }
  }

  /// The window's own close button, so an app can still ask about unsaved work.
  func shut(_ entry: Entry) {
    if let window = entry.window, let button = WindowController.value(window, kAXCloseButtonAttribute),
      CFGetTypeID(button) == AXUIElementGetTypeID()
    {
      AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
    }
    DockPeek.shared.close()
  }

  func quit() {
    app.terminate()
    DockPeek.shared.close()
  }
}

private struct WindowPeek: View {
  @ObservedObject var model: PeekModel
  @State private var over: UUID?

  private static let tall: CGFloat = 150

  private func width(_ entry: PeekModel.Entry) -> CGFloat {
    min(max(Self.tall * entry.frame.width / max(entry.frame.height, 1), 170), 300)
  }

  var body: some View {
    let total = model.windows.map { width($0) + 16 }.reduce(0, +) + 8 * CGFloat(max(model.windows.count - 1, 0))
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 7) {
        if let icon = model.app.icon { Image(nsImage: icon).resizable().frame(width: 20, height: 20) }
        Text(model.app.localizedName ?? "").font(.system(size: 13, weight: .semibold)).lineLimit(1)
        if model.windows.count > 1 {
          Text("\(model.windows.count)").font(.system(size: 10, weight: .bold)).monospacedDigit()
            .padding(.horizontal, 6).padding(.vertical, 1).background(.primary.opacity(0.12), in: Capsule())
        }
        Spacer(minLength: 8)
        Button { model.quit() } label: { Image(systemName: "power") }
          .buttonStyle(.plain).foregroundStyle(.secondary).help("Quit \(model.app.localizedName ?? "app")")
          .accessibilityLabel("Quit")
      }.padding(.horizontal, 8)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(alignment: .top, spacing: 8) { ForEach(model.windows) { card($0) } }
      }
    }
    .padding(10)
    .frame(width: min(total, 1100) + 20)
    .fixedSize(horizontal: false, vertical: true)
    .widgetGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
  }

  private func card(_ entry: PeekModel.Entry) -> some View {
    let hovered = over == entry.id
    let width = width(entry)
    return VStack(spacing: 6) {
      ZStack {
        if let image = entry.image {
          Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
        } else if let icon = model.app.icon {
          Image(nsImage: icon).resizable().frame(width: 56, height: 56)
        }
      }
      .frame(width: width, height: Self.tall)
      .opacity(entry.minimized ? 0.55 : 1)
      Text(entry.title).font(.system(size: 11, weight: .medium)).lineLimit(1).frame(width: width)
      if entry.minimized || entry.window == nil {
        Label(entry.minimized ? "Minimised" : "Another desktop", systemImage: entry.minimized ? "minus.circle" : "macwindow.on.rectangle")
          .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
      }
    }
    .padding(8)
    .background(.primary.opacity(hovered ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(alignment: .topLeading) {
      // Like a window's own buttons, they show up when you're on it.
      if hovered && entry.window != nil {
        HStack(spacing: 6) {
          dot("xmark", .red, "Close window") { model.shut(entry) }
          dot("minus", .yellow, entry.minimized ? "Restore window" : "Minimize window") { model.minimize(entry) }
          dot("arrow.up.left.and.arrow.down.right", .green, "Full screen") { model.fullScreen(entry) }
        }
        .padding(8)
      }
    }
    .contentShape(Rectangle())
    .onTapGesture { model.show(entry) }
    .onHover { over = $0 ? entry.id : over == entry.id ? nil : over }
    .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    .accessibilityAction { model.show(entry) }
  }

  private func dot(_ symbol: String, _ color: Color, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 8, weight: .black)).foregroundStyle(.black.opacity(0.7))
        .frame(width: 16, height: 16).background(color, in: Circle())
    }
    .buttonStyle(.plain).help(label).accessibilityLabel(label)
  }
}

struct FolderEntry: Identifiable, Equatable {
  let url: URL
  let modified: Date
  var id: URL { url }

  /// What is in a folder, without hidden files. Nil when it can't be read.
  static func list(_ folder: URL, byName: Bool, limit: Int = 60) -> [FolderEntry]? {
    guard
      let found = try? FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
    else { return nil }
    let all = found.map {
      FolderEntry(url: $0, modified: (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
    }
    let sorted = all.sorted {
      byName
        ? $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        : $0.modified > $1.modified
    }
    return Array(sorted.prefix(limit))
  }
}

private struct FolderList: View {
  let folder: URL
  @AppStorage("dockPeek.byName") private var byName = false

  var body: some View {
    let entries = FolderEntry.list(folder, byName: byName)
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path)).resizable().frame(width: 26, height: 26)
        Text(folder.lastPathComponent).font(.system(size: 14, weight: .semibold)).lineLimit(1)
        Spacer()
        Button(byName ? "Name" : "Date Modified", systemImage: "arrow.up.arrow.down") { byName.toggle() }
          .controlSize(.small).help("Change the order")
        Button("Open in Finder", systemImage: "arrow.up.forward.square") {
          NSWorkspace.shared.open(folder)
          DockPeek.shared.close()
        }
        .labelStyle(.iconOnly).buttonStyle(.plain)
      }
      if let entries, !entries.isEmpty {
        ScrollView {
          LazyVStack(spacing: 2) { ForEach(entries) { row($0) } }
        }
        .frame(height: min(CGFloat(entries.count) * 40, 320))
      } else {
        Text(entries == nil ? "Sweetmac may not read this folder. Allow it in Privacy & Security." : "This folder is empty.")
          .font(.system(size: 12)).foregroundStyle(.secondary)
      }
    }
    .padding(12)
    .frame(width: 320)
    .widgetGlass(RoundedRectangle(cornerRadius: 18, style: .continuous))
  }

  private func row(_ entry: FolderEntry) -> some View {
    HoverRow {
      NSWorkspace.shared.open(entry.url)
      DockPeek.shared.close()
    } content: {
      HStack(spacing: 8) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: entry.url.path)).resizable().frame(width: 26, height: 26)
        VStack(alignment: .leading, spacing: 1) {
          Text(entry.url.lastPathComponent).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
          Text(entry.modified, format: .relative(presentation: .named)).font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
      }
      .frame(height: 30)
    }
    .onDrag { NSItemProvider(contentsOf: entry.url) ?? NSItemProvider() }
  }
}

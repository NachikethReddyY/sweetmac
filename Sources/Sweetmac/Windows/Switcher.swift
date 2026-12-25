import ApplicationServices
import Carbon.HIToolbox
import Combine
import ScreenCaptureKit
import SwiftUI

/// The switcher's decisions, apart from the windows and the keys.
enum SwitcherRules {
  enum Action: Equatable {
    /// `appOnly` lists just the windows of the app in front.
    case open(back: Bool, appOnly: Bool)
    case move(Int)
    /// Up or down a row.
    case row(Int)
    case close, minimize, hide, quit
    case search, type(String), erase
    case commit, cancel
  }

  /// What a key press means. Nil leaves it for the app in front.
  static func action(
    code: Int, flags: CGEventFlags, open: CGEventFlags?, commandTab: Bool, searching: Bool = false,
    character: String = ""
  ) -> Action? {
    guard let open else {
      let held = flags.intersection([.maskCommand, .maskAlternate, .maskControl])
      let back = flags.contains(.maskShift)
      if code == kVK_ANSI_Grave && held == .maskAlternate { return .open(back: back, appOnly: true) }
      guard code == kVK_Tab, held == .maskAlternate || (commandTab && held == .maskCommand) else { return nil }
      return .open(back: back, appOnly: false)
    }
    // Only while the key that opened it is still down.
    guard flags.contains(open) else { return nil }
    switch code {
    case kVK_Tab, kVK_ANSI_Grave: return .move(flags.contains(.maskShift) ? -1 : 1)
    case kVK_RightArrow: return .move(1)
    case kVK_LeftArrow: return .move(-1)
    case kVK_DownArrow: return .row(1)
    case kVK_UpArrow: return .row(-1)
    case kVK_Return: return .commit
    case kVK_Escape: return .cancel
    case kVK_Delete: return searching ? .erase : nil
    default: break
    }
    if searching {
      return character.count == 1 && character.first.map { $0.isLetter || $0.isNumber || $0 == " " } == true
        ? .type(character) : nil
    }
    switch character.lowercased() {
    case "w": return .close
    case "m": return .minimize
    case "h": return .hide
    case "q": return .quit
    case "/": return .search
    default: return nil
    }
  }

  /// Items packed left to right into rows no wider than `width`, as their indices.
  static func rows(_ widths: [CGFloat], into width: CGFloat, spacing: CGFloat) -> [[Int]] {
    var rows: [[Int]] = []
    var used: CGFloat = 0
    for (index, item) in widths.enumerated() {
      if rows.isEmpty || used + spacing + item > width {
        rows.append([index])
        used = item
      } else {
        rows[rows.count - 1].append(index)
        used += spacing + item
      }
    }
    return rows
  }

  /// The item closest to straight above or below, with each row centred.
  static func vertical(_ index: Int, by: Int, rows: [[Int]], widths: [CGFloat], spacing: CGFloat) -> Int {
    guard let at = rows.firstIndex(where: { $0.contains(index) }) else { return index }
    let target = rows[step(at, by: by, count: rows.count)]
    func centres(_ row: [Int]) -> [(Int, CGFloat)] {
      var x = -(row.map { widths[$0] }.reduce(0, +) + spacing * CGFloat(row.count - 1)) / 2
      return row.map { item in
        defer { x += widths[item] + spacing }
        return (item, x + widths[item] / 2)
      }
    }
    let here = centres(rows[at]).first { $0.0 == index }?.1 ?? 0
    return centres(target).min { abs($0.1 - here) < abs($1.1 - here) }?.0 ?? index
  }

  static func step(_ index: Int, by: Int, count: Int) -> Int {
    count > 0 ? ((index + by) % count + count) % count : 0
  }

  /// Apps most recently used first; any not seen yet keep their order after them.
  static func order(_ apps: [pid_t], recent: [pid_t]) -> [pid_t] {
    recent.filter(apps.contains) + apps.filter { !recent.contains($0) }
  }

  /// The desktop a window is on: the current one if it is there, else the first that holds it.
  static func home(of app: String, desktops: [Desktop], current: UUID, hidden: Bool) -> UUID {
    let holds = desktops.filter { $0.apps.contains(app) }
    if !hidden || holds.contains(where: { $0.id == current }) { return current }
    return holds.first?.id ?? current
  }
}

enum SwitcherStyle: String, CaseIterable {
  case thumbnails = "Thumbnails", icons = "Icons", list = "List"
}

/// ⌥Tab through every window on every desktop. Choosing one on another desktop takes you there,
/// and leaves this desktop as it was.
@MainActor final class Switcher: ObservableObject {
  static let shared = Switcher()
  static let spacing: CGFloat = 8

  struct Entry: Identifiable {
    let id = UUID()
    let app: NSRunningApplication
    let icon: NSImage
    let window: AXUIElement
    let title: String
    let frame: CGRect
    let desktop: UUID
    var minimized = false
    var image: CGImage?
  }

  @Published var on: Bool { didSet { UserDefaults.standard.set(on, forKey: "switcher.enabled"); refresh() } }
  @Published var commandTab: Bool { didSet { UserDefaults.standard.set(commandTab, forKey: "switcher.commandTab") } }
  @Published var style: SwitcherStyle {
    didSet { UserDefaults.standard.set(style.rawValue, forKey: "switcher.style") }
  }
  @Published private(set) var entries: [Entry] = []
  @Published private(set) var index = 0
  /// Nil until "/" starts a search.
  @Published private(set) var query: String?
  /// The widest a row may be, from the screen it opens on.
  private(set) var room: CGFloat = 1100

  /// The modifier holding it open. Nil while closed.
  private var holding: CGEventFlags?
  private var panel: Panel?
  private var showing: Task<Void, Never>?
  private var capturing: Task<Void, Never>?
  /// The last picture of each window, kept in memory so the next opening has them straight away.
  private var pictures: [AXUIElement: CGImage] = [:]
  private var icons: [pid_t: NSImage] = [:]
  private var port: CFMachPort?
  private var source: CFRunLoopSource?
  private var recent: [pid_t] = []
  private var observer: NSObjectProtocol?
  private var retry: Timer?
  private var available = false

  private init() {
    on = UserDefaults.standard.object(forKey: "switcher.enabled") as? Bool ?? true
    commandTab = UserDefaults.standard.bool(forKey: "switcher.commandTab")
    style = SwitcherStyle(rawValue: UserDefaults.standard.string(forKey: "switcher.style") ?? "") ?? .thumbnails
  }

  /// The windows left after searching; `index` counts through these.
  var shown: [Entry] {
    guard let query, !query.isEmpty else { return entries }
    return entries.filter {
      $0.title.localizedCaseInsensitiveContains(query) || ($0.app.localizedName ?? "").localizedCaseInsensitiveContains(query)
    }
  }

  func width(_ entry: Entry) -> CGFloat {
    switch style {
    case .thumbnails: min(max(130 * entry.frame.width / max(entry.frame.height, 1), 160), 300) + 16
    case .icons: 104
    case .list: 520
    }
  }

  var rows: [[Int]] {
    let widths = shown.map(width)
    return style == .list
      ? widths.indices.map { [$0] } : SwitcherRules.rows(widths, into: room, spacing: Self.spacing)
  }

  /// Follows the Window Snap utility.
  func setAvailable(_ value: Bool) {
    available = value
    refresh()
  }

  private func refresh() {
    guard available, on else { return stop() }
    if observer == nil {
      if let front = NSWorkspace.shared.frontmostApplication { recent = [front.processIdentifier] }
      observer = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
      ) { [weak self] note in
        let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
        MainActor.assumeIsolated {
          guard let self, let pid else { return }
          self.recent = [pid] + self.recent.filter { $0 != pid }
        }
      }
      // Accessibility can be granted while we run.
      retry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.listen() }
      }
    }
    listen()
  }

  private func stop() {
    cancel()
    pictures = [:]
    icons = [:]
    retry?.invalidate()
    retry = nil
    if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    observer = nil
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    if let port { CFMachPortInvalidate(port) }
    source = nil
    port = nil
  }

  // MARK: Keys

  private func listen() {
    guard port == nil, AXIsProcessTrusted() else { return }
    let mask = [CGEventType.keyDown, .flagsChanged].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
    // At the HID level, which is ahead of macOS's own ⌘Tab.
    guard
      let port = CGEvent.tapCreate(
        tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
        callback: { _, type, event, context in
          let same = Unmanaged.passUnretained(event)
          guard let context else { return same }
          let switcher = Unmanaged<Switcher>.fromOpaque(context).takeUnretainedValue()
          return MainActor.assumeIsolated { switcher.swallows(type, event) } ? nil : same
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return }
    self.port = port
    source = CFMachPortCreateRunLoopSource(nil, port, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: port, enable: true)
  }

  private func swallows(_ type: CGEventType, _ event: CGEvent) -> Bool {
    switch type {
    case .keyDown:
      let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
      // The letter on the key, whatever Option would make of it.
      let character = holding == nil ? "" : NSEvent(cgEvent: event)?.charactersIgnoringModifiers ?? ""
      guard
        let action = SwitcherRules.action(
          code: code, flags: event.flags, open: holding, commandTab: commandTab, searching: query != nil,
          character: character)
      else { return false }
      switch action {
      case .open(let back, let appOnly):
        let held: CGEventFlags = event.flags.contains(.maskCommand) ? .maskCommand : .maskAlternate
        // Listing windows asks other apps, which must not stall the keyboard.
        holding = held
        let pressed = ContinuousClock.now
        DispatchQueue.main.async {
          MainActor.assumeIsolated { self.open(back: back, appOnly: appOnly, pressed: pressed) }
        }
      case .move(let by): move(by)
      case .row(let by):
        index = SwitcherRules.vertical(index, by: by, rows: rows, widths: shown.map(width), spacing: Self.spacing)
      case .close, .minimize, .hide, .quit:
        DispatchQueue.main.async { MainActor.assumeIsolated { self.act(action) } }
      case .search: query = ""
      case .type(let letter): search((query ?? "") + letter)
      case .erase: search(String((query ?? "").dropLast()))
      case .commit: DispatchQueue.main.async { MainActor.assumeIsolated { self.commit() } }
      case .cancel: cancel()
      }
      return true
    case .flagsChanged:
      if let holding, !event.flags.contains(holding) {
        // After any opening still waiting its turn.
        DispatchQueue.main.async { MainActor.assumeIsolated { self.commit() } }
      }
      return false
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
      cancel()
      if let port { CGEvent.tapEnable(tap: port, enable: true) }
      return false
    default:
      return false
    }
  }

  // MARK: Windows

  /// What an app says about one of its windows. The frame is measured from the top of the main screen.
  struct Found {
    let window: AXUIElement
    let title: String
    let frame: CGRect
    let minimized: Bool
  }

  /// An app's windows, asking for everything about each in one go. Safe away from the main thread.
  nonisolated static func find(_ pid: pid_t) -> [Found] {
    let element = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(element, 0.1)
    var list: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &list) == .success else { return [] }
    let wanted = [kAXSubroleAttribute, kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXMinimizedAttribute]
    return (list as? [AXUIElement] ?? []).compactMap { window in
      AXUIElementSetMessagingTimeout(window, 0.1)
      var answer: CFArray?
      guard AXUIElementCopyMultipleAttributeValues(window, wanted as CFArray, [], &answer) == .success,
        let values = answer as? [AnyObject], values.count == wanted.count,
        let kind = values[0] as? String, kind == kAXStandardWindowSubrole || kind == kAXDialogSubrole,
        CFGetTypeID(values[2]) == AXValueGetTypeID(), CFGetTypeID(values[3]) == AXValueGetTypeID()
      else { return nil }
      var origin = CGPoint.zero, size = CGSize.zero
      guard AXValueGetValue(values[2] as! AXValue, .cgPoint, &origin),
        AXValueGetValue(values[3] as! AXValue, .cgSize, &size)
      else { return nil }
      return Found(
        window: window, title: values[1] as? String ?? "", frame: CGRect(origin: origin, size: size),
        minimized: values[4] as? Bool ?? false)
    }
  }

  /// Every app is asked at once, so the wait is for the slowest rather than all of them in turn.
  nonisolated static func find(in pids: [pid_t]) -> [[Found]] {
    var found = [[Found]](repeating: [], count: pids.count)
    found.withUnsafeMutableBufferPointer { slots in
      let slots = UncheckedSlots(slots: slots)
      DispatchQueue.concurrentPerform(iterations: pids.count) { slots.slots[$0] = find(pids[$0]) }
    }
    return found
  }

  /// Each app writes only its own slot.
  private struct UncheckedSlots: @unchecked Sendable { let slots: UnsafeMutableBufferPointer<[Found]> }

  private func windows() -> [Entry] {
    let apps = NSWorkspace.shared.runningApplications.filter {
      $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
    }
    let byPID = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
    let store = DesktopController.shared.store
    let mainHeight = NSScreen.screens.first?.frame.height ?? 0
    icons = icons.filter { byPID[$0.key] != nil }
    let pids = SwitcherRules.order(apps.map(\.processIdentifier), recent: recent)
    return zip(pids, Self.find(in: pids)).flatMap { pid, found -> [Entry] in
      guard let app = byPID[pid], !found.isEmpty else { return [] }
      let icon = icons[pid] ?? app.icon ?? NSImage()
      icons[pid] = icon
      let desktop = SwitcherRules.home(
        of: app.bundleIdentifier ?? "", desktops: store.desktops, current: store.current, hidden: app.isHidden)
      return found.map {
        Entry(
          app: app, icon: icon, window: $0.window, title: $0.title.isEmpty ? app.localizedName ?? "Window" : $0.title,
          frame: WindowController.flipped($0.frame, mainHeight: mainHeight), desktop: desktop, minimized: $0.minimized,
          image: pictures[$0.window])
      }
    }
  }

  private func open(back: Bool, appOnly: Bool, pressed: ContinuousClock.Instant) {
    guard holding != nil else { return }
    query = nil
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let all = windows()
    let open = Set(all.map(\.window))
    pictures = pictures.filter { open.contains($0.key) }
    entries = all.filter { !appOnly || $0.app.processIdentifier == front }
    guard !entries.isEmpty else { return cancel() }
    let pointer = NSEvent.mouseLocation
    let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main
    room = min((screen?.visibleFrame.width ?? 1400) * 0.82, 1400)
    // The first is the window you are in, so start on the one before it.
    index = SwitcherRules.step(0, by: back ? -1 : 1, count: entries.count)
    // New pictures start now, so they are usually ready by the time the panel is.
    if style == .thumbnails { capturing = Task { [weak self] in await self?.capture() } }
    // A quick tap goes straight back without the panel flashing up. Finding the windows counts towards the wait.
    showing = Task { [weak self] in
      try? await Task.sleep(until: pressed + .milliseconds(100), clock: .continuous)
      guard !Task.isCancelled else { return }
      self?.show()
    }
  }

  private func move(_ by: Int) { index = SwitcherRules.step(index, by: by, count: shown.count) }

  private func search(_ text: String) {
    query = text
    index = 0
  }

  func point(at entry: Entry) {
    if let at = shown.firstIndex(where: { $0.id == entry.id }) { index = at }
  }

  func choose(_ entry: Entry) {
    point(at: entry)
    commit()
  }

  /// Closes, minimises, hides or quits without letting go of the switcher.
  func act(_ action: SwitcherRules.Action, on chosen: Entry? = nil) {
    guard let entry = chosen ?? (shown.indices.contains(index) ? shown[index] : nil) else { return }
    switch action {
    case .close:
      guard let button = WindowController.value(entry.window, kAXCloseButtonAttribute) else { return }
      AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
      entries.removeAll { $0.id == entry.id }
    case .minimize:
      let minimized = !entry.minimized
      AXUIElementSetAttributeValue(
        entry.window, kAXMinimizedAttribute as CFString, minimized ? kCFBooleanTrue : kCFBooleanFalse)
      if let at = entries.firstIndex(where: { $0.id == entry.id }) { entries[at].minimized = minimized }
    case .hide:
      entry.app.hide()
    case .quit:
      // The app may still ask to save; it does that in its own window.
      entry.app.terminate()
      entries.removeAll { $0.app.processIdentifier == entry.app.processIdentifier }
    default: return
    }
    guard !entries.isEmpty else { return cancel() }
    index = min(index, max(shown.count - 1, 0))
  }

  func cancel() {
    holding = nil
    showing?.cancel()
    showing = nil
    capturing?.cancel()
    capturing = nil
    panel?.orderOut(nil)
    panel = nil
    entries = []
    query = nil
  }

  private func commit() {
    guard holding != nil, shown.indices.contains(index) else { return cancel() }
    let entry = shown[index]
    cancel()
    let desktops = DesktopController.shared
    let elsewhere = entry.desktop != desktops.store.current
    if elsewhere { desktops.go(to: entry.desktop, bringing: entry.app.bundleIdentifier) }
    Task {
      // Apps being unhidden need a moment before their windows can be raised.
      if elsewhere || entry.app.isHidden {
        entry.app.unhide()
        try? await Task.sleep(for: .milliseconds(150))
      }
      Self.raise(entry)
    }
  }

  private static func raise(_ entry: Entry) {
    let app = AXUIElementCreateApplication(entry.app.processIdentifier)
    if entry.minimized {
      AXUIElementSetAttributeValue(entry.window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    }
    AXUIElementSetAttributeValue(entry.window, kAXMainAttribute as CFString, kCFBooleanTrue)
    // `activate()` is ignored from an app that isn't in front; this is not.
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    AXUIElementPerformAction(entry.window, kAXRaiseAction as CFString)
  }

  // MARK: Showing

  private func show() {
    guard holding != nil else { return }
    let host = FirstClickHostingView(rootView: SwitcherView(switcher: self))
    host.sizingOptions = []
    let pointer = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
    // The whole screen, clear around the picker, so it can change size as windows close.
    let area = screen.visibleFrame
    let next = Panel(
      contentRect: area, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    next.isOpaque = false
    next.backgroundColor = .clear
    next.level = .popUpMenu
    next.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    next.hidesOnDeactivate = false
    next.isReleasedWhenClosed = false
    next.animationBehavior = .none
    next.contentView = host
    next.orderFrontRegardless()
    panel = next
  }

  /// Takes every picture at once, and only with Screen Recording already allowed.
  private func capture() async {
    guard CGPreflightScreenCaptureAccess(),
      let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
      !Task.isCancelled
    else { return }
    var spare = content.windows.filter { $0.windowLayer == 0 }
    var jobs: [Task<Void, Never>] = []
    for entry in entries {
      let mine = { (window: SCWindow) in
        window.owningApplication?.processID == entry.app.processIdentifier && window.frame.size == entry.frame.size
      }
      guard let at = spare.firstIndex(where: { mine($0) && $0.title == entry.title }) ?? spare.firstIndex(where: mine)
      else { continue }
      let window = spare.remove(at: at)
      jobs.append(Task { [weak self] in
        // One that fails keeps its last picture.
        guard !Task.isCancelled, let image = await Self.picture(of: window), let self, self.on else { return }
        self.pictures[entry.window] = image
        if let at = self.entries.firstIndex(where: { $0.id == entry.id }) { self.entries[at].image = image }
      })
    }
    await withTaskCancellationHandler {
      for job in jobs { await job.value }
    } onCancel: { [jobs] in
      jobs.forEach { $0.cancel() }
    }
  }

  static func picture(of window: SCWindow) async -> CGImage? {
    let setup = SCStreamConfiguration()
    let scale = min(360 / max(1, window.frame.width), 220 / max(1, window.frame.height))
    setup.width = max(1, Int(window.frame.width * scale))
    setup.height = max(1, Int(window.frame.height * scale))
    setup.showsCursor = false
    return try? await SCScreenshotManager.captureImage(
      contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: setup)
  }
}

private struct SwitcherView: View {
  @ObservedObject var switcher: Switcher

  var body: some View {
    let shown = switcher.shown
    let rows = switcher.rows
    let tall: CGFloat = switcher.style == .thumbnails ? 172 : switcher.style == .icons ? 96 : 34
    VStack(spacing: 10) {
      if let query = switcher.query {
        Label(query.isEmpty ? "Type to search" : query, systemImage: "magnifyingglass")
          .font(.system(size: 15, weight: .medium)).foregroundStyle(query.isEmpty ? .secondary : .primary)
      }
      ScrollViewReader { scroll in
        ScrollView {
          VStack(spacing: Switcher.spacing) {
            ForEach(rows, id: \.self) { row in
              HStack(spacing: Switcher.spacing) {
                ForEach(row, id: \.self) { at in
                  if shown.indices.contains(at) {
                    card(shown[at], selected: at == switcher.index, height: tall).id(at)
                  }
                }
              }
            }
          }
        }
        .onChange(of: switcher.index) { _, index in scroll.scrollTo(index) }
      }
      .frame(height: min(CGFloat(rows.count) * (tall + Switcher.spacing), 620))
      if shown.isEmpty { Text("No window matches").foregroundStyle(.secondary) }
      Text("W close  ·  M minimise  ·  H hide  ·  Q quit  ·  / search")
        .font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
    }
    .padding(16)
    .frame(width: max(rows.map { row in
      row.filter(shown.indices.contains).map { switcher.width(shown[$0]) }.reduce(0, +)
        + Switcher.spacing * CGFloat(row.count - 1)
    }.max() ?? 0, 360) + 32)
    .widgetGlass(RoundedRectangle(cornerRadius: 28, style: .continuous))
    .animation(.snappy(duration: 0.18), value: switcher.entries.count)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func card(_ entry: Switcher.Entry, selected: Bool, height: CGFloat) -> some View {
    let store = DesktopController.shared.store
    let desktop = entry.desktop == store.current ? nil : store.desktops.first { $0.id == entry.desktop }
    let width = switcher.width(entry)
    let title = HStack(spacing: 6) {
      icon(entry).frame(width: 18, height: 18)
      Text(entry.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
      Spacer(minLength: 0)
      if entry.minimized { Image(systemName: "minus.circle").help("Minimised") }
      if entry.app.isHidden { Image(systemName: "eye.slash").help("Hidden") }
      // Says where you will be taken, when it is not here.
      if let desktop {
        Image(systemName: desktop.symbol ?? "rectangle.on.rectangle").help("On \(desktop.name)")
      }
    }
    return Group {
      switch switcher.style {
      case .thumbnails:
        VStack(spacing: 8) {
          title
          ZStack {
            if let image = entry.image {
              Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
            } else {
              icon(entry).frame(width: 64, height: 64)
            }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      case .icons:
        VStack(spacing: 4) {
          icon(entry).frame(width: 52, height: 52)
          Text(entry.title).font(.system(size: 10, weight: .medium)).lineLimit(1)
        }
      case .list:
        title
      }
    }
    .padding(8)
    .frame(width: width, height: height)
    .background(Color.primary.opacity(selected ? 0.18 : 0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay {
      if selected {
        RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2.5)
      }
    }
    .overlay(alignment: .topTrailing) {
      if selected && switcher.style != .list {
        Button { switcher.act(.close, on: entry) } label: {
          Image(systemName: "xmark").font(.system(size: 9, weight: .black)).foregroundStyle(.white)
            .frame(width: 20, height: 20).background(.red, in: Circle())
        }.buttonStyle(.plain).offset(x: 5, y: -5).help("Close window").accessibilityLabel("Close window")
      }
    }
    .contentShape(Rectangle())
    .onTapGesture { switcher.choose(entry) }
    .onHover { if $0 { switcher.point(at: entry) } }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(entry.app.localizedName ?? ""), \(entry.title)\(desktop.map { ", on \($0.name)" } ?? "")")
    .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    .accessibilityAction { switcher.choose(entry) }
  }

  private func icon(_ entry: Switcher.Entry) -> some View {
    Image(nsImage: entry.icon).resizable()
  }
}

import Combine
import Dictation
import SwiftUI

/// One thing Highlight turned up, whichever utility it lives in.
struct FindResult: Identifiable {
  enum Section: String { case selection = "Selected Text", answer = "Answer", apps = "Apps", actions = "Actions", clipboard = "Clipboard", notes = "Notes",
    captures = "Captures", dictations = "Dictations", files = "Files", extensions = "Raycast Commands", todo = "Timers and To-dos", create = "Create" }

  let id: String
  let section: Section
  let title: String
  var detail = ""
  let symbol: String
  let tool: SuitePage
  /// An app's own icon, in place of the symbol.
  var icon: NSImage?
  /// A file that can be dragged out.
  var file: URL?
  /// For passing it on. Read only when somewhere is chosen.
  var kind: SendKind?
  var load: () -> Payload? = { nil }
  let run: @MainActor () -> Void
}

/// The parts of a search that need no utility to answer.
enum FindQuery {
  static func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

  static func matches(_ query: String, _ fields: String...) -> Bool {
    let words = words(query)
    return !words.isEmpty && words.allSatisfy { word in fields.contains { $0.localizedCaseInsensitiveContains(word) } }
  }

  /// “tea 5 min”, “5 minutes tea” or “1h”: a timer's length and what it is for.
  static func timer(in text: String) -> (minutes: Int, title: String)? {
    let pattern = #"(?i)(?<![\d.,\p{L}])(\d{1,3})\s*(m|mins?|minutes?|h|hrs?|hours?)(?!\p{L})"#
    guard let match = text.range(of: pattern, options: .regularExpression) else { return nil }
    let found = text[match].lowercased()
    guard let number = Int(found.prefix { $0.isNumber }), number > 0 else { return nil }
    let minutes = found.contains("h") ? number * 60 : number
    guard minutes <= ReminderStore.limit else { return nil }
    var title = words(String(text[..<match.lowerBound]) + " " + String(text[match.upperBound...]))
    if let first = title.first?.lowercased(), ["timer", "remind", "reminder"].contains(first) { title.removeFirst() }
    if let last = title.last?.lowercased(), ["in", "for"].contains(last) { title.removeLast() }
    return (minutes, title.joined(separator: " "))
  }

  /// The words around the first match, for a long text.
  static func excerpt(_ text: String, around query: String) -> String {
    let flat = words(text).joined(separator: " ")
    guard let word = words(query).first, let hit = flat.range(of: word, options: .caseInsensitive),
      flat.distance(from: flat.startIndex, to: hit.lowerBound) > 40
    else { return String(flat.prefix(140)) }
    return "…" + flat[flat.index(hit.lowerBound, offsetBy: -24)...].prefix(140)
  }
}

@MainActor final class FindModel: ObservableObject {
  @Published var query = "" {
    didSet {
      guard query != oldValue else { return }
      if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { expanded = true }
      search()
    }
  }
  @Published var expanded = false
  @Published var dismissing = false
  @Published private(set) var results: [FindResult] = []
  @Published var selected: String?
  private weak var app: AppDelegate?
  var target: PasteTarget?
  /// What was selected in the app in front as the panel opened.
  private var selection: String?
  private var work: Task<Void, Never>?
  private var store: UtilityStore { .shared }

  init(app: AppDelegate?, results: [FindResult] = []) {
    self.app = app
    self.results = results
    selected = results.first?.id
    expanded = !results.isEmpty
  }

  func open() {
    dismissing = false
    target = PasteTarget.focused()
    selection = SelectedText.read()
    AppIndex.shared.refresh { [weak self] in
      if self?.query.isEmpty == false { self?.search() }
    }
    query = ""
    expanded = UserDefaults.standard.bool(forKey: "highlightOpenExpanded")
    if store.isEnabled(.dockshelf) || store.isEnabled(.notch) { DockMedia.shared.refresh() }
    if store.isEnabled(.screenshot) {
      CaptureArchive.shared.reload()
      CaptureArchive.shared.index()
    }
    search()
  }

  func close() {
    work?.cancel()
    selection = nil
  }

  var current: FindResult? { results.first { $0.id == selected } }

  func move(_ step: Int) {
    guard !results.isEmpty else { return }
    let index = results.firstIndex { $0.id == selected } ?? 0
    selected = results[min(results.count - 1, max(0, index + step))].id
  }

  /// Results on hand show at once. Dictations come from a database, so they follow.
  func search() {
    work?.cancel()
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else {
      show(onSelection() + actions(""))
      return
    }
    work = Task {
      try? await Task.sleep(for: .milliseconds(60))
      guard !Task.isCancelled else { return }
      let first = answer(text) + apps(text) + actions(text) + clips(text) + notes(text) + captures(text)
      let last = HighlightRaycastCommand.results(text) + files(text) + todos(text) + create(text)
      show(first + last)
      guard text.count > 1 else { return }
      let spoken = await dictations(text)
      guard !Task.isCancelled else { return }
      if !spoken.isEmpty { show(first + spoken + last, keeping: true) }
      let more = await documents(text, beside: last)
      guard !Task.isCancelled, !more.isEmpty else { return }
      show(first + spoken + more + last, keeping: true)
    }
  }

  private func show(_ found: [FindResult], keeping: Bool = false) {
    results = found
    if !keeping || !found.contains(where: { $0.id == selected }) { selected = found.first?.id }
  }

  // MARK: Sources

  /// Things to do with the selected text, before anything is typed.
  private func onSelection() -> [FindResult] {
    guard let text = selection else { return [] }
    let kind = SendKind(.text(text))
    let shown = PreviewPrivacy.classify(text) == .visible ? FindQuery.excerpt(text, around: "") : "Private preview"
    var found: [FindResult] = []
    func add(_ id: String, _ title: String, _ detail: String, _ symbol: String, _ tool: SuitePage,
      _ run: @escaping @MainActor () -> Void) {
      found.append(
        .init(id: "selection." + id, section: .selection, title: title, detail: detail, symbol: symbol, tool: tool,
          kind: kind, load: { .text(text) }, run: run))
    }
    // Pasting puts the answer in place of the sum.
    if let sum = answer(text).first { add("answer", sum.title, shown, "equal", .notes, sum.run) }
    if kind == .link, let link = URL(string: text) {
      add("open", "Open Link", shown, "safari", .general) { NSWorkspace.shared.open(link) }
    }
    if let file = SelectedText.file(in: text) {
      add("finder", "Show in Finder", shown, "folder", .general) {
        NSWorkspace.shared.activateFileViewerSelecting([file])
      }
    }
    if let event = SelectedText.event(in: text) {
      let when = event.start.formatted(date: .abbreviated, time: .shortened)
      add("calendar", "Add to Calendar", when, "calendar.badge.plus", .general) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Event \(UUID().uuidString.prefix(6)).ics")
        let words = SelectedText.calendarFile(title: SendTo.line(text), notes: text, start: event.start, end: event.end)
        guard (try? Data(words.utf8).write(to: file)) != nil, NSWorkspace.shared.open(file) else { return NSSound.beep() }
      }
    }
    let web = WebSearch.chosen
    if kind == .text, text.count <= 200, let link = web.link(text) {
      add("web", "Search \(web.rawValue)", shown, "globe", .general) { NSWorkspace.shared.open(link) }
    }
    for target in SendTo.targets(for: kind) {
      add(target.rawValue, SendTo.title(target), shown, target.symbol, target.tool) { SendTo.send(.text(text), to: target) }
    }
    return found
  }

  private func answer(_ text: String) -> [FindResult] {
    guard store.isEnabled(.notes),
      let value = NoteMath.results(for: text, rates: Notebook.shared.table.rates).first ?? nil, value != text
    else { return [] }
    return [
      .init(id: "answer", section: .answer, title: value, detail: text, symbol: "equal", tool: .notes, kind: .text,
        load: { .text(value) }) { [weak app, target] in app?.use(.text(value), at: target, saved: false) }
    ]
  }

  private func apps(_ text: String) -> [FindResult] {
    AppIndex.search(text, in: AppIndex.shared.apps).map { app in
      .init(id: "app." + app.url.path, section: .apps, title: app.name, symbol: "app", tool: .general,
        icon: NSWorkspace.shared.icon(forFile: app.url.path)) { AppIndex.open(app.url) }
    }
  }

  /// Files anywhere in the home folder, once that is turned on. Those on a shelf are listed already.
  private func documents(_ text: String, beside shown: [FindResult]) async -> [FindResult] {
    guard UserDefaults.standard.object(forKey: FileSearch.key) as? Bool ?? true else { return [] }
    let found = await Task.detached { FileSearch.find(text, limit: 8) }.value
    let listed = Set(shown.map(\.id))
    return found.filter { !listed.contains("file." + $0.path) }.prefix(6).map { url in
      let folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
      return .init(id: "file." + url.path, section: .files, title: url.lastPathComponent, detail: folder, symbol: "doc",
        tool: .general, file: url, kind: .files([url.lastPathComponent]), load: { .files([url]) }
      ) { NSWorkspace.shared.open(url) }
    }
  }

  private func actions(_ text: String) -> [FindResult] {
    guard let app else { return [] }
    let all = text.isEmpty ? SuiteAction.available(app) : SuiteAction.searchable(app)
    return all.filter { text.isEmpty || FindQuery.matches(text, $0.title, $0.tool.rawValue) }
      .prefix(text.isEmpty ? 30 : 5)
      .map {
        .init(id: "action." + $0.key, section: .actions, title: $0.title, detail: $0.shortcut, symbol: $0.symbol,
          tool: $0.tool, run: $0.run)
      }
  }

  private func clips(_ text: String) -> [FindResult] {
    guard let history = app?.history, store.isEnabled(.clipboard), !GlanceGuard.shared.locked else { return [] }
    let search = ClipSearch(text, sources: history.sources)
    return history.clips.lazy.filter { search.matches($0) }.prefix(5).map { clip in
      // The same previews are hidden here as on the shelf.
      let hidden = PreviewPrivacy.classify(clip) != .visible
      let shown = clip.label == "Image" ? clip.index?.text ?? "" : clip.preview
      let title = hidden ? "Private preview" : FindQuery.excerpt(shown, around: text)
      return .init(
        id: "clip." + clip.id.uuidString, section: .clipboard, title: title.isEmpty ? clip.label : title,
        detail: clip.source, symbol: hidden ? "lock" : Self.symbol(SendKind(clip)), tool: .clipboard,
        kind: SendKind(clip), load: { clip.availablePayload }
      ) { [weak app, target] in
        guard !GlanceGuard.shared.locked, let payload = clip.availablePayload else { return NSSound.beep() }
        app?.use(payload, at: target, saved: true)
      }
    }
  }

  private func notes(_ text: String) -> [FindResult] {
    guard store.isEnabled(.notes) else { return [] }
    return Notebook.shared.notes.filter { FindQuery.matches(text, $0.title, $0.text) }
      .sorted { $0.modified > $1.modified }.prefix(4).map { note in
        .init(id: "note." + note.id.uuidString, section: .notes, title: note.title,
          detail: FindQuery.excerpt(note.text, around: text), symbol: "note.text", tool: .notes, kind: .text,
          load: { .text(note.text) }
        ) {
          Notebook.shared.select(note.id)
          NotesController.shared.open()
        }
      }
  }

  private func captures(_ text: String) -> [FindResult] {
    guard store.isEnabled(.screenshot) else { return [] }
    let archive = CaptureArchive.shared
    return archive.files.lazy.filter { file in
      FindQuery.matches(text, file.kind, archive.text[file.url.lastPathComponent] ?? "")
    }.prefix(4).map { file in
      let read = archive.text[file.url.lastPathComponent] ?? ""
      // Text in a picture can hold secrets too.
      let detail = PreviewPrivacy.classify(read) == .visible ? FindQuery.excerpt(read, around: text) : ""
      return .init(id: "capture." + file.id.path, section: .captures,
        title: "\(file.kind), \(file.date.formatted(date: .abbreviated, time: .shortened))", detail: detail,
        symbol: file.movie ? "film" : "photo", tool: .screenshot, kind: .files([file.url.lastPathComponent]),
        load: { .files([file.url]) }) { ScreenshotController.shared.restore(file) }
    }
  }

  private func dictations(_ text: String) async -> [FindResult] {
    guard store.isEnabled(.dictation) else { return [] }
    return await Dictation.shared.find(text, limit: 4).map { entry in
      let hidden = PreviewPrivacy.classify(entry.text) != .visible
      return .init(id: "dictation." + entry.id, section: .dictations,
        title: hidden ? "Private preview" : FindQuery.excerpt(entry.text, around: text),
        detail: entry.createdAt.formatted(date: .abbreviated, time: .shortened), symbol: "mic", tool: .dictation,
        kind: .text, load: { .text(entry.text) }
      ) { [weak app, target] in app?.use(.text(entry.text), at: target, saved: false) }
    }
  }

  private func files(_ text: String) -> [FindResult] {
    var places: [(SuitePage, String, [URL])] = []
    if store.isEnabled(.dockshelf) { places.append((.dockshelf, "Dock Shelf", DockShelfStore.shared.files)) }
    if store.isEnabled(.notch) { places.append((.notch, "Notch Tray", NotchController.shared.shelf.files)) }
    if store.isEnabled(.orbit) { places.append((.orbit, "Orbit Hold", OrbitController.shared.store.hold)) }
    var seen: Set<String> = []
    var found: [FindResult] = []
    for (tool, name, urls) in places {
      for url in urls where FindQuery.matches(text, url.lastPathComponent) && seen.insert(url.path).inserted {
        found.append(
          .init(id: "file." + url.path, section: .files, title: url.lastPathComponent, detail: name, symbol: "doc",
            tool: tool, file: url, kind: .files([url.lastPathComponent]), load: { .files([url]) }
          ) { NSWorkspace.shared.open(url) })
      }
    }
    return Array(found.prefix(4))
  }

  private func todos(_ text: String) -> [FindResult] {
    var found: [FindResult] = []
    if store.isEnabled(.reminders) {
      found += RemindersController.shared.store.active.filter { FindQuery.matches(text, $0.title) }.map {
        .init(id: "timer." + $0.id.uuidString, section: .todo, title: $0.title, detail: $0.clock() + " left",
          symbol: "timer", tool: .reminders) { NotificationCenter.default.post(name: .openPage, object: SuitePage.reminders) }
      }
    }
    if store.isEnabled(.notch) {
      found += NotchController.shared.shelf.todos.filter { !$0.done && FindQuery.matches(text, $0.title) }.map {
        .init(id: "todo." + $0.id.uuidString, section: .todo, title: $0.title, detail: "To-do", symbol: "circle",
          tool: .notch) { NotchController.shared.reveal(.nook) }
      }
    }
    return Array(found.prefix(4))
  }

  /// There is always something to do with what was typed.
  private func create(_ text: String) -> [FindResult] {
    var found: [FindResult] = []
    if store.isEnabled(.reminders), let timer = FindQuery.timer(in: text) {
      let length = timer.minutes == 1 ? "1 minute" : "\(timer.minutes) minutes"
      found.append(
        .init(id: "new.timer", section: .create, title: "Start a timer for \(length)", detail: timer.title,
          symbol: "timer", tool: .reminders) {
          RemindersController.shared.add(timer.title, minutes: timer.minutes)
          ScreenshotController.shared.notify("Timer started: \(length)")
        })
    }
    let kind = SendKind(.text(text))
    found += SendTo.targets(for: kind).filter { [.video, .note, .todo].contains($0) }.map { target in
      .init(id: "new." + target.rawValue, section: .create, title: target == .todo ? "Add to-do" : target.rawValue,
        detail: text, symbol: target.symbol, tool: target.tool, kind: kind, load: { .text(text) }
      ) { SendTo.send(.text(text), to: target) }
    }
    let web = WebSearch.chosen
    if let link = web.link(text) {
      found.append(
        .init(id: "new.web", section: .create, title: "Search \(web.rawValue)", detail: text, symbol: "globe",
          tool: .general) { NSWorkspace.shared.open(link) })
    }
    return found
  }

  private static func symbol(_ kind: SendKind) -> String {
    switch kind {
    case .text: "text.alignleft"
    case .link: "link"
    case .picture, .pictureFile: "photo"
    case .movie: "film"
    case .audio: "waveform"
    case .files: "doc"
    }
  }
}

/// The search field and results grow downward from the same top edge.
struct HighlightPlacement {
  let width: CGFloat
  let expandedHeight: CGFloat
  let camera: CGSize?
  let top: CGFloat
  let center: CGFloat

  init(frame: CGRect, visible: CGRect, metrics: NotchMetrics) {
    camera = metrics.physical ? CGSize(width: metrics.width, height: metrics.height) : nil
    width = min(QuickFind.size.width, visible.width - 32)
    expandedHeight = min(QuickFind.size.height, visible.height - 40)
    center = frame.midX
    top = metrics.physical ? frame.maxY : min(visible.maxY - 20,
      visible.midY + expandedHeight / 2 + visible.height * 0.08)
  }

  func frame(expanded: Bool) -> CGRect {
    let height = (camera.map { $0.height + 10 } ?? 0) + (expanded ? expandedHeight : QuickFind.compactHeight)
    return CGRect(x: center - width / 2, y: top - height, width: width, height: height)
  }
}

/// Searches every utility from anywhere. Like the menu bar panel it never activates Sweetmac, so
/// what is chosen can go straight back into the app in front.
@MainActor final class QuickFind {
  static let size = CGSize(width: 650, height: 416)
  static let compactHeight: CGFloat = 64
  private let model: FindModel
  private var panel: Panel?
  private var keys: Any?
  private var resigned: NSObjectProtocol?
  private var expansion: AnyCancellable?
  private var attached = false
  private var dismissal: DispatchWorkItem?

  init(app: AppDelegate) { model = FindModel(app: app) }

  func toggle() { if panel == nil { open() } else { collapse() } }

  func open() {
    guard panel == nil else { return }
    guard let screen = NSScreen.underPointer else { return }
    model.open()
    let placement = HighlightPlacement(frame: screen.frame, visible: screen.visibleFrame, metrics: .of(screen))
    let panel = Panel(
      contentRect: placement.frame(expanded: model.expanded),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    let host = FirstClickHostingView(
      rootView: FindView(model: model, choose: { [weak self] in self?.choose($0) },
        close: { [weak self] in self?.close() }, width: placement.width, expandedHeight: placement.expandedHeight,
        camera: placement.camera,
        ask: { [weak self] in
          self?.close()
          DispatchQueue.main.async { SkyHigh.shared.open() }
        }))
    host.sizingOptions = []
    panel.contentView = host
    self.panel = panel
    attached = placement.camera != nil
    if attached { NotchController.shared.setHighlightPresented(true) }
    expansion = model.$expanded.removeDuplicates().dropFirst().sink { [weak panel] expanded in
      panel?.setFrame(placement.frame(expanded: expanded), display: true,
        animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    panel.makeKeyAndOrderFront(nil)
    keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      MainActor.assumeIsolated { self?.handle(event) == true ? nil : event }
    }
    resigned = NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
  }

  private func collapse() {
    guard dismissal == nil else { return }
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return close() }
    model.dismissing = true
    let work = DispatchWorkItem { [weak self] in self?.close() }
    dismissal = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
  }

  func close() {
    guard let panel else { return }
    self.panel = nil
    dismissal?.cancel()
    dismissal = nil
    expansion = nil
    keys.map(NSEvent.removeMonitor)
    keys = nil
    resigned.map(NotificationCenter.default.removeObserver)
    resigned = nil
    model.close()
    panel.orderOut(nil)
    panel.contentView = nil
    if attached {
      attached = false
      NotchController.shared.setHighlightPresented(false)
    }
  }

  private func handle(_ event: NSEvent) -> Bool {
    guard let panel, event.window === panel else { return false }
    // The keys belong to an input method while it is composing.
    if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
    if model.dismissing { return true }
    switch event.keyCode {
    case 53: collapse()
    case 125:
      if model.expanded { model.move(1) } else { model.expanded = true }
    case 126:
      if model.expanded { model.move(-1) } else { return false }
    case 36, 76:
      guard !event.isARepeat else { return true }
      if !model.expanded { model.expanded = true }
      else if let result = model.current { choose(result) }
    case 40 where event.modifierFlags.contains(.command): sendMenu()
    default: return false
    }
    return true
  }

  /// The panel leaves first, so it isn't captured or pasted into.
  private func choose(_ result: FindResult) {
    close()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { result.run() }
  }

  private func sendMenu() {
    guard let result = model.current, let kind = result.kind, let view = panel?.contentView,
      let menu = SendTo.menu(for: kind, load: result.load, sent: { [weak self] in self?.close() })
    else { return NSSound.beep() }
    menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.maxX - 230, y: view.isFlipped ? 60 : view.bounds.maxY - 60), in: view)
  }
}

struct FindView: View {
  @ObservedObject var model: FindModel
  let choose: (FindResult) -> Void
  let close: () -> Void
  var width = QuickFind.size.width
  var expandedHeight = QuickFind.size.height
  var camera: CGSize?
  var ask: () -> Void = {}
  @State private var emerged = false
  @FocusState private var typing: Bool
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.accessibilityReduceMotion) private var still
  @ObservedObject private var utilities = UtilityStore.shared

  var body: some View {
    let shape = HighlightShape(camera: camera, expanded: model.expanded)
    let cameraHeight = camera.map { $0.height + 10 } ?? 0
    let visible = emerged && !model.dismissing
    VStack(spacing: 0) {
      searchBar
      if model.expanded {
        Divider().padding(.horizontal, 16)
        if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          HighlightWidgets(close: close)
        }
        if model.results.isEmpty {
          ContentUnavailableView.search(text: model.query)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          list
        }
        footer
      }
    }
    .padding(.top, cameraHeight)
    .frame(width: width, height: cameraHeight + (model.expanded ? expandedHeight : QuickFind.compactHeight), alignment: .top)
    .background {
      if opaque {
        shape.fill(Color(nsColor: .windowBackgroundColor))
      } else if #available(macOS 26, *) {
        if camera != nil {
          // Let the regular Spotlight glass draw a rounded body. The backdrop extends the
          // same material through the camera housing without refracting the concave shoulders.
          shape.fill(.regularMaterial)
          Color.clear.glassEffect(.regular, in: RoundedRectangle(cornerRadius: model.expanded ? 22 : 29))
            .padding(.top, cameraHeight)
        } else {
          Color.clear.glassEffect(.regular, in: RoundedRectangle(cornerRadius: model.expanded ? 22 : 30))
        }
      } else {
        shape.fill(.regularMaterial)
      }
    }
    .overlay { shape.strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false) }
    .clipShape(shape)
    .scaleEffect(x: visible || still ? 1 : camera.map { $0.width / width } ?? 0.94,
      y: visible || still ? 1 : camera == nil ? 0.89 : 0.52, anchor: .top)
    .opacity(visible || still ? 1 : camera == nil ? 0 : 0.6)
    .animation(still ? nil : .easeIn(duration: 0.18), value: model.dismissing)
    .animation(still ? nil : .easeOut(duration: 0.15), value: model.expanded)
    .environment(\.controlActiveState, .key)
    .onAppear {
      typing = true
      withAnimation(still ? nil : .spring(duration: 0.32, bounce: 0.12)) { emerged = true }
    }
  }

  private var searchBar: some View {
    HStack(spacing: 13) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 19, weight: .medium)).foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField("Highlight", text: $model.query, prompt: Text("Search apps, files, or commands"))
        .textFieldStyle(.plain).font(.system(size: 21)).focused($typing)
      if utilities.isEnabled(.skyhigh) {
        Button(action: ask) {
          Label("Ask Sky High", systemImage: "sparkle").labelStyle(.iconOnly)
            .frame(width: 29, height: 29)
        }.buttonStyle(.plain).help("Ask Sky High about the front window")
      }
      Button {
        if model.expanded { model.query = "" }
        model.expanded.toggle()
      } label: {
        Image(systemName: model.expanded ? "chevron.up" : "chevron.down")
          .font(.system(size: 12, weight: .semibold))
          .frame(width: 29, height: 29)
          .background(.primary.opacity(0.08), in: Circle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(model.expanded ? "Collapse Highlight" : "Show widgets and suggestions")
      .help(model.expanded ? "Collapse Highlight" : "Show widgets and suggestions (↓)")
    }
    .padding(.horizontal, 19)
    .frame(height: QuickFind.compactHeight)
  }

  private var footer: some View {
    HStack(spacing: 16) {
      Text("Highlight").fontWeight(.semibold)
      Spacer()
      if model.current?.kind != nil { Text("⌘K Send to…") }
      if model.current != nil { Text("↩ Open") }
      Text("esc Close")
    }
    .font(.caption).foregroundStyle(.secondary)
    .padding(.horizontal, 17).frame(height: 34)
    .background(.primary.opacity(0.04))
  }

  private var list: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 1) {
          ForEach(Array(model.results.enumerated()), id: \.element.id) { index, result in
            if index == 0 || model.results[index - 1].section != result.section {
              Text(result.section.rawValue).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.top, index == 0 ? 2 : 10).padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
            }
            row(result)
          }
        }.padding(8)
      }
      .onChange(of: model.selected) { _, id in if let id { proxy.scrollTo(id) } }
    }
  }

  @ViewBuilder private func row(_ result: FindResult) -> some View {
    let chosen = result.id == model.selected
    Group {
      if let file = result.file {
        // A button would keep the drag to itself.
        label(result, chosen: chosen).onTapGesture { choose(result) }
          .onDrag { NSItemProvider(object: file as NSURL) }
          .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
          .accessibilityAction { choose(result) }
      } else {
        Button { choose(result) } label: { label(result, chosen: chosen) }.buttonStyle(.plain)
      }
    }
    .contextMenu { if let kind = result.kind { SendToMenu(kind: kind, sent: close, load: result.load) } }
    .accessibilityAddTraits(chosen ? .isSelected : [])
  }

  private func label(_ result: FindResult, chosen: Bool) -> some View {
    HStack(spacing: 10) {
      if let icon = result.icon {
        Image(nsImage: icon).resizable().frame(width: 22, height: 22)
      } else {
        Image(systemName: result.symbol).font(.system(size: 14, weight: .medium))
          .foregroundStyle(result.tool.gradient[1]).frame(width: 22)
      }
      Text(result.title).lineLimit(1).layoutPriority(1)
      Spacer(minLength: 8)
      // A long title gives way to a short detail, and a long detail to the title.
      Text(result.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        .layoutPriority(result.detail.count <= 24 ? 2 : 0)
    }
    .padding(.horizontal, 10).frame(height: 32)
    .background(.primary.opacity(chosen ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .contentShape(Rectangle())
  }
}

/// On a notched display the glass begins at the camera housing and widens into the search surface.
private struct HighlightShape: InsettableShape {
  var camera: CGSize?
  var expanded: Bool
  var insetAmount: CGFloat = 0

  func inset(by amount: CGFloat) -> some InsettableShape {
    var shape = self
    shape.insetAmount += amount
    return shape
  }

  func path(in bounds: CGRect) -> Path {
    let rect = bounds.insetBy(dx: insetAmount, dy: insetAmount)
    let radius: CGFloat = expanded ? 22 : 29
    guard let camera else { return RoundedRectangle(cornerRadius: radius).path(in: rect) }
    let half = min(camera.width / 2, rect.width / 2 - 1)
    let shoulder = rect.minY + camera.height + 10
    let left = rect.midX - half, right = rect.midX + half
    var path = Path()
    path.move(to: CGPoint(x: left, y: rect.minY))
    path.addLine(to: CGPoint(x: right, y: rect.minY))
    path.addLine(to: CGPoint(x: right, y: shoulder - 13))
    path.addQuadCurve(to: CGPoint(x: right + 14, y: shoulder), control: CGPoint(x: right, y: shoulder))
    path.addLine(to: CGPoint(x: rect.maxX - radius, y: shoulder))
    path.addQuadCurve(to: CGPoint(x: rect.maxX, y: shoulder + radius), control: CGPoint(x: rect.maxX, y: shoulder))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
    path.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
    path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - radius), control: CGPoint(x: rect.minX, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.minX, y: shoulder + radius))
    path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: shoulder), control: CGPoint(x: rect.minX, y: shoulder))
    path.addLine(to: CGPoint(x: left - 14, y: shoulder))
    path.addQuadCurve(to: CGPoint(x: left, y: shoulder - 13), control: CGPoint(x: left, y: shoulder))
    path.closeSubpath()
    return path
  }
}

/// Its keys, on the Settings page.
struct FindSettings: View {
  @ObservedObject private var shortcut = GlobalShortcut.find
  @AppStorage(FileSearch.key) private var files = true
  @AppStorage("highlightOpenExpanded") private var expanded = false
  @AppStorage("highlightWidgetMedia") private var media = true
  @AppStorage("highlightWidgetCalendar") private var calendar = true
  @AppStorage("highlightWidgetFocus") private var focus = true
  @AppStorage(WebSearch.key) private var web = WebSearch.google

  var body: some View {
    Section {
      LabeledContent("Search everything") { KeyRecorder(label: shortcut.key.label, register: shortcut.register) }
      if let problem = shortcut.problem { Text(problem).foregroundStyle(.red) }
      Toggle("Open with widgets and suggestions", isOn: $expanded)
      Toggle("Now Playing widget", isOn: $media)
      Toggle("Calendar widget", isOn: $calendar)
      Toggle("Focus & Reminders widget", isOn: $focus)
      Toggle(isOn: $files) {
        Text("Find files on this Mac")
        Text("By name, in your home folder, using Spotlight’s index. Some folders need Full Disk Access.")
      }
      Picker("Search the web with", selection: $web) { ForEach(WebSearch.allCases) { Text($0.rawValue).tag($0) } }
    } header: {
      Text("Highlight")
    } footer: {
      Text("Opens apps and finds copies, notes, captures, dictations, shelved files and actions. It also does sums, starts timers (“tea 5 min”) and sends what it finds to another utility with ⌘K. Select text in an app first to act on it.")
    }
  }
}

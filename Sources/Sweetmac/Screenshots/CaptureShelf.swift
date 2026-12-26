import AVFoundation
import Carbon.HIToolbox
import SwiftUI

/// Capture History in the same place and style as the clipboard shelf.
@MainActor final class CaptureShelf: NSObject, ObservableObject, NSWindowDelegate {
  static let shared = CaptureShelf(archive: .shared)

  enum Filter: String, CaseIterable, Identifiable {
    case all = "Captures"
    case images = "Screenshots"
    case movies = "Recordings"
    var id: Self { self }
  }

  let archive: CaptureArchive
  @Published var filter = Filter.all
  @Published var query = ""
  @Published var searching = false
  @Published var selection = ItemSelection<URL>()
  /// Matches the clipboard shelf, where Return can paste into the previous app.
  var pastesOnReturn: () -> Bool = { false }
  private var panel: Panel?
  private var target: PasteTarget?

  init(archive: CaptureArchive) { self.archive = archive }

  var results: [ShotFile] {
    let words = query.split(separator: " ").map(String.init)
    return archive.files.filter { file in
      (filter == .all || file.movie == (filter == .movies))
        && words.allSatisfy { word in
          file.name.localizedStandardContains(word)
            || file.date.formatted(date: .complete, time: .shortened).localizedStandardContains(word)
            || archive.text[file.url.lastPathComponent]?.localizedStandardContains(word) == true
        }
    }
  }

  /// The whole selection when the file belongs to it, otherwise just the file.
  func batch(for file: ShotFile) -> [ShotFile] {
    guard selection.ids.count > 1, selection.ids.contains(file.id) else { return [file] }
    return results.filter { selection.ids.contains($0.id) }
  }

  func select(_ file: ShotFile, modifiers: NSEvent.ModifierFlags = []) {
    selection.select(file.id, in: results.map(\.id), modifiers: modifiers)
  }

  // MARK: Actions

  @discardableResult func copy(_ files: [ShotFile]) -> Bool {
    let shots = ScreenshotController.shared
    if files.count == 1, let file = files.first, !file.movie {
      guard let image = NSImage(contentsOf: file.url), image.isValid, shots.copy(image) else {
        NSSound.beep()
        return false
      }
    } else {
      let board = NSPasteboard.general
      board.clearContents()
      guard !files.isEmpty, board.writeObjects(files.map { $0.url as NSURL }) else {
        NSSound.beep()
        return false
      }
    }
    close()
    shots.notify(files.count == 1 ? "Copied" : "Copied \(files.count) captures")
    return true
  }

  func restore(_ file: ShotFile) {
    close()
    ScreenshotController.shared.restore(file, quick: true)
  }

  func edit(_ file: ShotFile) {
    close()
    ScreenshotController.shared.restore(file)
  }

  func trash(_ files: [ShotFile]) { archive.trash(files) }

  // MARK: Panel

  func toggle() {
    if panel?.isVisible == true { close() } else { open() }
  }

  func close() { panel?.orderOut(nil) }

  func open() {
    guard UtilityStore.shared.isEnabled(.screenshot),
      let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
        ?? NSScreen.main
    else { return }
    archive.reload()
    archive.index()
    searching = false
    query = ""
    filter = .all
    selection.reset(archive.files.first?.id)
    target = PasteTarget.focused()
    let panel = self.panel ?? makePanel()
    self.panel = panel
    panel.setFrame(Panel.shelfFrame(on: screen.frame), display: true)
    let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    panel.alphaValue = animate ? 0 : 1
    panel.makeKeyAndOrderFront(nil)
    if animate {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.18
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.animator().alphaValue = 1
      }
    }
    panel.makeFirstResponder(nil)
  }

  private func makePanel() -> Panel {
    let panel = Panel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.delegate = self
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    let host = NSHostingView(
      rootView: ProtectedHistory { [unowned self] in
        CaptureShelfView(shelf: self, archive: archive)
      })
    host.sizingOptions = []
    panel.contentView = host
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.window === self.panel else { return event }
      return handle(event) ? nil : event
    }
    return panel
  }

  func windowDidResignKey(_ notification: Notification) {
    if panel?.childWindows?.isEmpty != false { close() }
  }

  private func handle(_ event: NSEvent) -> Bool {
    let command = event.modifierFlags.contains(.command)
    if Int(event.keyCode) == kVK_Escape {
      if searching || !query.isEmpty {
        searching = false
        query = ""
        panel?.makeFirstResponder(nil)
      } else {
        close()
      }
      return true
    }
    guard !GlanceGuard.shared.locked else { return false }
    let editing = panel?.firstResponder is NSTextView
    let items = results
    let current = items.first { $0.id == selection.focus }
    switch Int(event.keyCode) {
    case kVK_ANSI_F where command: searching = true
    case kVK_Return, kVK_ANSI_KeypadEnter:
      guard !event.isARepeat else { return true }
      if (panel?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
      if editing {
        // Return leaves the search field first, as in the clipboard shelf.
        panel?.makeFirstResponder(nil)
        selection.reset(items.first?.id)
      } else if let current {
        paste(batch(for: current))
      }
    case kVK_LeftArrow, kVK_RightArrow:
      guard !editing else { return false }
      guard !items.isEmpty else { return true }
      let index = items.firstIndex { $0.id == selection.focus } ?? 0
      let next = min(items.count - 1, max(0, index + (event.keyCode == kVK_LeftArrow ? -1 : 1)))
      select(items[next], modifiers: event.modifierFlags.intersection(.shift))
    case kVK_ANSI_A where command && !editing: selection.selectAll(items.map(\.id))
    case kVK_ANSI_C where command && !editing: if let current { copy(batch(for: current)) }
    case kVK_ANSI_E where command: if let current { edit(current) }
    case kVK_Delete where command && !editing: if let current { trash(batch(for: current)) }
    default: return false
    }
    return true
  }

  private func paste(_ files: [ShotFile]) {
    let target = target
    guard copy(files), pastesOnReturn(), let target else { return }
    let change = NSPasteboard.general.changeCount
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
      guard self?.panel?.isVisible == false else { return }
      target.pasteIfStillFocused(changeCount: change)
    }
  }
}

struct CaptureShelfView: View {
  @ObservedObject var shelf: CaptureShelf
  @ObservedObject var archive: CaptureArchive
  @State private var today = Date()
  @FocusState private var focused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private enum Entry: Identifiable {
    case day(Date)
    case file(ShotFile)
    enum ID: Hashable { case day(Date), file(URL) }
    var id: ID {
      switch self {
      case .day(let date): .day(date)
      case .file(let file): .file(file.id)
      }
    }
  }

  private func entries(_ files: [ShotFile]) -> [Entry] {
    var previous = Calendar.current.startOfDay(for: today)
    return files.flatMap { file -> [Entry] in
      let date = Calendar.current.startOfDay(for: file.date)
      defer { previous = date }
      return date == previous ? [.file(file)] : [.day(date), .file(file)]
    }
  }

  var body: some View {
    let results = shelf.results
    VStack(spacing: 4) {
      HStack(spacing: 12) {
        search
        ForEach(CaptureShelf.Filter.allCases) { tab($0) }
      }
      .font(.system(size: 13, weight: .medium)).buttonStyle(.plain).frame(height: 52)
      .frame(maxWidth: .infinity)
      .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.1), value: expanded)
      if results.isEmpty {
        ContentUnavailableView {
          Label(
            shelf.query.isEmpty ? "No captures yet" : "No matches",
            systemImage: shelf.query.isEmpty ? "camera.viewfinder" : "magnifyingglass")
        } description: {
          Text(
            archive.error
              ?? (shelf.query.isEmpty
                ? "Your screenshots and recordings appear here."
                : "Try a date, a capture type or words shown in the screenshot."))
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollViewReader { proxy in
          ScrollView(.horizontal, showsIndicators: false) {
            // Include the focus ring and shadow in each scroll target.
            LazyHStack(spacing: 0) {
              ForEach(entries(results)) { entry in
                Group {
                  switch entry {
                  case .day(let date): ShelfDay(date: date)
                  case .file(let file): CaptureCard(file: file, shelf: shelf)
                  }
                }.padding(.horizontal, 11)
              }
            }
          }
          .padding(.horizontal, 11)
          .onChange(of: shelf.selection.focus) { _, id in
            guard let id else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
              proxy.scrollTo(Entry.ID.file(id))
            }
          }
        }
      }
    }
    .padding(.bottom, 14)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26))
    .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(.white.opacity(0.35)))
    .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
      today = Date()
    }
    .onChange(of: results.map(\.id)) { _, ids in shelf.selection.reconcile(ids) }
  }

  private var expanded: Bool { shelf.searching || !shelf.query.isEmpty }

  private var search: some View {
    HStack(spacing: 6) {
      Button { shelf.searching = true } label: {
        Image(systemName: "magnifyingglass").font(.system(size: 15)).frame(width: 20, height: 20)
      }.help("Search (⌘F)").accessibilityLabel("Search captures")
      if expanded {
        TextField("Search text in captures, dates or types", text: $shelf.query)
          .focused($focused).textFieldStyle(.plain).onAppear { focused = true }
        if !shelf.query.isEmpty {
          Button {
            shelf.query = ""
            focused = true
          } label: {
            Image(systemName: "xmark.circle.fill")
          }.accessibilityLabel("Clear search")
        }
      }
    }
    .padding(.horizontal, 8).frame(width: expanded ? 418 : 36, height: 34)
    .background(.primary.opacity(expanded ? 0.08 : 0), in: Capsule())
    .overlay(Capsule().strokeBorder(Color.accentColor, lineWidth: focused ? 2 : 0))
    .contentShape(Capsule())
    .onChange(of: shelf.searching) { _, on in focused = on }
    .onChange(of: focused) { _, on in
      if !on && shelf.query.isEmpty { shelf.searching = false }
    }
  }

  private func tab(_ filter: CaptureShelf.Filter) -> some View {
    Button {
      shelf.filter = filter
      shelf.query = ""
      shelf.searching = false
      shelf.selection.reset(shelf.results.first?.id)
    } label: {
      HStack(spacing: 5) {
        if filter == .all {
          Image(systemName: "clock.arrow.circlepath")
        } else {
          Circle().fill(filter == .images ? Color.pink : .purple).frame(width: 11, height: 11)
        }
        if !expanded { Text(filter.rawValue).lineLimit(1).transition(.opacity) }
      }.padding(.horizontal, 10).padding(.vertical, 6)
        .background(.primary.opacity(shelf.filter == filter ? 0.12 : 0), in: Capsule())
        .contentShape(Capsule())
    }
    .help(filter.rawValue).accessibilityLabel(filter.rawValue)
    .accessibilityAddTraits(shelf.filter == filter ? .isSelected : [])
  }
}

private struct CaptureCard: View {
  let file: ShotFile
  @ObservedObject var shelf: CaptureShelf
  @State private var thumbnail: CGImage?
  @State private var detail = ""
  @State private var hovering = false

  private var style: (title: String, symbol: String, tint: Color) {
    switch file.kind {
    case "Select Area": ("Area", "viewfinder", Color(red: 0.94, green: 0.16, blue: 0.26))
    case "Window": ("Window", "macwindow", Color(red: 0, green: 0.44, blue: 0.91))
    case "Main Display": ("Display", "display", .indigo)
    case "Scrolling": ("Scrolling", "arrow.up.and.down.square", Color(red: 0.04, green: 0.61, blue: 0.3))
    case "Recording": ("Recording", "video.fill", .purple)
    default: (file.kind, file.movie ? "video.fill" : "photo", file.movie ? .purple : .pink)
    }
  }

  var body: some View {
    let style = style
    let selected = shelf.selection.ids.contains(file.id)
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 1) {
          Text(style.title).font(.headline).lineLimit(1)
          Text(file.date, format: .dateTime.hour().minute()).font(.caption)
        }
        Spacer()
        Image(systemName: style.symbol).font(.system(size: 26, weight: .medium)).opacity(0.9)
      }.padding(.horizontal, 13).frame(width: 236, height: 52)
        .foregroundStyle(.white).background(style.tint)
      // Gives up height before anything is cut off, so the size label always shows.
      Color.clear.frame(width: 236).frame(minHeight: 120, maxHeight: 184)
        .overlay {
          if let thumbnail {
            Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
          }
        }.clipped()
        .overlay {
          if file.movie && !hovering {
            Image(systemName: "play.circle.fill").font(.system(size: 38)).foregroundStyle(.white)
              .shadow(radius: 4)
          }
        }
        .overlay(alignment: .bottomLeading) {
          if !detail.isEmpty && !hovering {
            Text(detail).font(.caption.monospacedDigit()).padding(.horizontal, 8).padding(.vertical, 4)
              .background(.regularMaterial, in: Capsule()).padding(8)
          }
        }
    }
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 15))
    .shadow(color: .black.opacity(hovering ? 0.18 : 0.09), radius: 5, y: 3)
    .overlay {
      if selected {
        RoundedRectangle(cornerRadius: 18).inset(by: -4).stroke(Color.blue, lineWidth: 3)
      }
    }
    .overlay {
      FileDrag(
        urls: shelf.batch(for: file).map(\.url), id: UUID(),
        dragType: "com.nachikethreddyy.sweetmac.capture",
        select: { shelf.select(file, modifiers: NSApp.currentEvent?.modifierFlags ?? []) },
        copy: { shelf.copy([file]) },
        currentURLs: { shelf.batch(for: file).map(\.url) }, picture: picture)
    }
    .overlay(alignment: .bottom) {
      if hovering {
        HStack(spacing: 8) {
          button("Copy", "doc.on.doc.fill") { shelf.copy([file]) }
          if !file.movie {
            button("Restore to Quick Access", "arrow.uturn.backward") { shelf.restore(file) }
          }
          button(file.movie ? "Open Studio" : "Edit", file.movie ? "slider.horizontal.below.rectangle" : "pencil") {
            shelf.edit(file)
          }
          button("Show in Finder", "folder.fill") { reveal() }
        }.padding(.bottom, 10)
      }
    }
    .onHover { hovering = $0 }
    .help("Double-click to copy • Drag into any app • Right-click for options")
    .contextMenu { menu }
    .task(id: file.id) {
      // The tile tops out at 236 points, including on Retina displays.
      thumbnail = await file.thumbnail(size: 512)
      detail = await file.detail()
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(style.title + ", " + file.date.formatted())
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityHint("Copy to the clipboard")
    .accessibilityAction { shelf.copy([file]) }
    .accessibilityAction(named: file.movie ? "Open Studio" : "Edit") { shelf.edit(file) }
  }

  @ViewBuilder private var menu: some View {
    let batch = shelf.batch(for: file)
    Button(batch.count == 1 ? "Copy" : "Copy \(batch.count) Captures") { shelf.copy(batch) }
    if batch.count == 1 {
      if file.movie {
        Button("Open Studio") { shelf.edit(file) }
      } else {
        Button("Restore to Quick Access") { shelf.restore(file) }
        Button("Edit") { shelf.edit(file) }
        Button("Pin") {
          shelf.close()
          ScreenshotController.shared.withImage(file.url) { ScreenshotController.shared.pin($0) }
        }
        Button("Copy Text or QR Code") {
          shelf.close()
          ScreenshotController.shared.readFile(file.url)
        }
      }
      Button("Show in Finder") { reveal() }
    }
    SendToMenu(.files(batch.map(\.url)), sent: shelf.close)
    Divider()
    Button(
      batch.count == 1 ? "Move to Trash" : "Move \(batch.count) Captures to Trash",
      role: .destructive
    ) { shelf.trash(batch) }
  }

  private func reveal() {
    shelf.close()
    NSWorkspace.shared.activateFileViewerSelecting([file.url])
  }

  private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: symbol) }
      .buttonStyle(ShotCardButtonStyle(pill: false)).help(title).accessibilityLabel(title)
  }

  /// The image that follows the pointer during a drag.
  private func picture() -> NSImage {
    let size = NSSize(width: 150, height: 112)
    return NSImage(size: size, flipped: false) { rect in
      NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).addClip()
      NSColor.controlBackgroundColor.setFill()
      rect.fill()
      if let thumbnail {
        let scale = max(
          rect.width / CGFloat(thumbnail.width), rect.height / CGFloat(thumbnail.height))
        let width = CGFloat(thumbnail.width) * scale
        let height = CGFloat(thumbnail.height) * scale
        NSImage(cgImage: thumbnail, size: NSSize(width: width, height: height)).draw(
          in: NSRect(
            x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height))
      }
      return true
    }
  }
}

import SwiftUI
import UniformTypeIdentifiers

/// What kind of thing is being passed on, known without reading the thing itself.
enum SendKind: Equatable {
  case text, link
  /// A picture held in memory, and one that is a file.
  case picture, pictureFile
  case movie
  /// Other files. Only Converter tells one sound apart from the rest.
  case files(audio: Bool)
  static let files = SendKind.files(audio: false)
  static let audio = SendKind.files(audio: true)

  init(_ payload: Payload) {
    switch payload {
    case .text: self = payload.label == "Link" ? .link : .text
    case .image: self = .picture
    case .files(let urls): self = Self.files(urls.map(\.lastPathComponent))
    }
  }

  /// A clip's payload may be on disk, so this goes by what is kept beside it.
  init(_ clip: Clip) {
    switch clip.label {
    case "Link": self = .link
    case "Image": self = .picture
    case "File": self = Self.files([clip.preview])
    case "Files": self = .files
    default: self = .text
    }
  }

  static func files(_ names: [String]) -> SendKind {
    guard names.count == 1, let type = UTType(filenameExtension: (names[0] as NSString).pathExtension) else {
      return .files
    }
    if type.conforms(to: .movie) { return .movie }
    return type.conforms(to: .image) ? .pictureFile : .files(audio: type.conforms(to: .audio))
  }

  var isFile: Bool { self == .pictureFile || self == .movie || self == .files || self == .audio }
  var isPicture: Bool { self == .picture || self == .pictureFile }
}

/// Somewhere in Sweetmac that can take a clip, a capture, a file, a note or a dictation.
enum SendTarget: String, CaseIterable, Identifiable {
  case video = "Video Downloader", edit = "Screenshot Editor", pin = "Pin on Screen", textNote = "Text in a New Note"
  case note = "New Note", currentNote = "Current Note", timer = "New Timer", todo = "Notch To-dos"
  case prompter = "Prompter", dockShelf = "Dock Shelf", tray = "Notch Tray", orbit = "Orbit Hold"
  case optimize = "Optimizer", convert = "Converter"

  var id: Self { self }

  /// The utility that has to be on for it.
  var tool: SuitePage {
    switch self {
    case .video: .video
    case .edit, .pin, .optimize: .screenshot
    case .textNote, .note, .currentNote: .notes
    case .timer: .reminders
    case .todo, .prompter, .tray: .notch
    case .dockShelf: .dockshelf
    case .orbit: .orbit
    case .convert: .converter
    }
  }

  var symbol: String {
    switch self {
    case .edit: "pencil.tip.crop.circle"
    case .pin: "pin"
    case .textNote: "text.viewfinder"
    case .currentNote: "text.append"
    case .todo: "checklist"
    case .prompter: "text.alignleft"
    case .tray: "tray.and.arrow.down"
    case .optimize: "arrow.down.right.and.arrow.up.left"
    default: tool.symbol
    }
  }

  func takes(_ kind: SendKind) -> Bool {
    switch self {
    case .video: kind == .link
    case .note, .currentNote, .timer, .todo, .prompter: kind == .text || kind == .link
    case .edit, .pin, .textNote: kind.isPicture
    case .dockShelf, .tray, .orbit: kind.isFile || kind == .picture
    case .optimize: kind == .pictureFile || kind == .movie
    case .convert: kind == .pictureFile || kind == .movie || kind == .audio
    }
  }

  static func offered(for kind: SendKind, enabled: (SuitePage) -> Bool) -> [SendTarget] {
    allCases.filter { $0.takes(kind) && enabled($0.tool) }
  }
}

/// The one way anything in Sweetmac is handed to another utility.
@MainActor enum SendTo {
  /// Set by the app, which owns the converter.
  static var convert: (URL) -> Void = { _ in }

  static func targets(for kind: SendKind) -> [SendTarget] {
    SendTarget.offered(for: kind) { UtilityStore.shared.isEnabled($0) }.filter {
      switch $0 {
      // A page hidden from the notch would take it out of sight.
      case .prompter: NotchController.shared.pages.contains(.prompter)
      case .tray: NotchController.shared.pages.contains(.tray)
      default: true
      }
    }
  }

  static func title(_ target: SendTarget) -> String {
    target == .currentNote ? "Add to “\(Notebook.shared.current.title.prefix(30))”" : target.rawValue
  }

  static func send(_ payload: Payload?, to target: SendTarget) {
    guard let payload else { return NSSound.beep() }
    switch (payload, target) {
    case (.text(let text), _): send(text, to: target)
    case (_, .edit), (_, .pin):
      guard let image = image(payload) else { return NSSound.beep() }
      if target == .edit { ScreenshotController.shared.openEditor(image) } else { ScreenshotController.shared.pin(image) }
    case (_, .textNote): readText(payload)
    default:
      let files = files(payload)
      guard let first = files.first else { return tell("Couldn’t send that") }
      switch target {
      case .dockShelf: DockShelfStore.shared.add(files)
      case .tray: NotchController.shared.shelf.add(files: files)
      case .orbit: OrbitController.shared.store.keep(files)
      case .convert: return convert(first)
      case .optimize:
        ShotOptimizer.shared.add(first, manual: true)
        ScreenshotController.shared.tab = "Optimize"
        NotificationCenter.default.post(name: .openPage, object: SuitePage.screenshot)
        return
      default: return
      }
      tell("Added to \(target.rawValue)")
    }
  }

  private static func send(_ text: String, to target: SendTarget) {
    switch target {
    case .note:
      Notebook.shared.add(text: text)
      NotesController.shared.open()
    case .currentNote:
      let book = Notebook.shared
      book.edit(book.current.id) { $0.text = joined($0.text, text) }
      tell("Added to “\(book.current.title.prefix(30))”")
    case .timer: RemindersController.shared.newReminder(title: line(text))
    case .todo:
      let todos = todos(in: text)
      todos.forEach(NotchController.shared.shelf.add(todo:))
      tell(todos.count == 1 ? "Added a to-do" : "Added \(todos.count) to-dos")
    case .prompter:
      // Added to what is there, so a script is never lost.
      let shelf = NotchController.shared.shelf
      shelf.script = joined(shelf.script, text)
      NotchController.shared.reveal(.prompter)
    case .video:
      VideoController.shared.download(text)
      NotificationCenter.default.post(name: .openPage, object: SuitePage.video)
    default: NSSound.beep()
    }
  }

  // MARK: Pieces

  nonisolated static func joined(_ old: String, _ new: String) -> String {
    let kept = old.trimmingCharacters(in: .whitespacesAndNewlines)
    return kept.isEmpty ? new : kept + "\n\n" + new
  }

  /// The first line with anything on it, short enough for a title.
  nonisolated static func line(_ text: String) -> String {
    let first = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty }
    return String((first ?? "").prefix(120))
  }

  /// The open items of a checklist, or the first line of anything else.
  nonisolated static func todos(in text: String) -> [String] {
    let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    let open = lines.compactMap { line -> String? in
      guard let mark = line.range(of: #"^[-*+] \[ \] +"#, options: .regularExpression) else { return nil }
      return String(line[mark.upperBound...])
    }
    if !open.isEmpty { return open }
    let first = line(text)
    return first.isEmpty ? [] : [first]
  }

  private static func image(_ payload: Payload) -> NSImage? {
    let image: NSImage? =
      switch payload {
      case .image(let data): NSImage(data: data)
      case .files(let urls): urls.first.flatMap { NSImage(contentsOf: $0) }
      case .text: nil
      }
    return image?.isValid == true ? image : nil
  }

  /// A picture without a file gets one, kept where the shelf keeps those dropped on it.
  private static func files(_ payload: Payload) -> [URL] {
    switch payload {
    case .files(let urls): return urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    case .text: return []
    case .image(let data):
      let file = DockDrop.folder.appendingPathComponent("Image \(UUID().uuidString.prefix(6)).png")
      do {
        try FileManager.default.createDirectory(
          at: DockDrop.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .withoutOverwriting)
        return [file]
      } catch { return [] }
    }
  }

  private static func readText(_ payload: Payload) {
    guard let pixels = image(payload)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return NSSound.beep()
    }
    tell("Reading text…")
    Task {
      let text = (try? await ScreenshotController.recognize(pixels)) ?? ""
      if text.isEmpty { tell("No text found") } else { send(text, to: .note) }
    }
  }

  private static func tell(_ text: String) { ScreenshotController.shared.notify(text) }

  /// For the menus built with AppKit.
  static func menu(for kind: SendKind, load: @escaping () -> Payload?, sent: @escaping () -> Void = {}) -> NSMenu? {
    let targets = targets(for: kind)
    guard !targets.isEmpty else { return nil }
    let menu = NSMenu(title: "Send To")
    for target in targets {
      let item = DockFileMenu.Item(title(target)) {
        let payload = load()
        sent()
        send(payload, to: target)
      }
      item.image = NSImage(systemSymbolName: target.symbol, accessibilityDescription: nil)
      menu.addItem(item)
    }
    return menu
  }
}

/// The Send To submenu. The thing itself is only read once somewhere is chosen.
struct SendToMenu: View {
  let kind: SendKind
  var sent: () -> Void = {}
  let load: @MainActor () -> Payload?

  init(kind: SendKind, sent: @escaping () -> Void = {}, load: @escaping @MainActor () -> Payload?) {
    self.kind = kind
    self.sent = sent
    self.load = load
  }

  init(_ payload: Payload, sent: @escaping () -> Void = {}) {
    self.init(kind: SendKind(payload), sent: sent) { payload }
  }

  var body: some View {
    let targets = SendTo.targets(for: kind)
    if !targets.isEmpty {
      Menu("Send To") {
        ForEach(targets) { target in
          Button(SendTo.title(target), systemImage: target.symbol) {
            let payload = load()
            sent()
            SendTo.send(payload, to: target)
          }
        }
      }
    }
  }
}

import AppKit
import EventKit
import ImageIO
import UniformTypeIdentifiers

/// The pages of the open notch, in the order of the bar beneath it.
enum NotchTab: String, CaseIterable {
  case nook = "Nook", music = "Music", flow = "Flow", calendar = "Calendar", stats = "Stats", tray = "Tray", prompter = "Prompter",
    agents = "Agents", plugins = "Plugins"

  var symbol: String {
    switch self {
    case .nook: "lamp.desk"
    case .music: "play.fill"
    case .flow: "timer"
    case .calendar: "calendar"
    case .stats: "gauge.with.dots.needle.50percent"
    case .tray: "tray.fill"
    case .prompter: "text.alignleft"
    case .agents: "sparkles"
    case .plugins: "puzzlepiece.extension.fill"
    }
  }

  /// Header and weekday names, then as many weeks as this month spans.
  static func calendarHeight(for date: Date = .now, calendar: Calendar = .current) -> CGFloat {
    50 + CGFloat(calendar.range(of: .weekOfMonth, in: .month, for: date)?.count ?? 6) * 31
  }

  /// The black panel below the camera housing.
  var body: CGSize {
    switch self {
    case .nook: CGSize(width: 780, height: 146)
    case .music: CGSize(width: 420, height: 140)
    case .flow: CGSize(width: 560, height: 104)
    case .calendar: CGSize(width: 600, height: Self.calendarHeight())
    case .stats: CGSize(width: 700, height: 146)
    case .tray: CGSize(width: 480, height: 122)
    case .prompter: CGSize(width: 600, height: 232)
    case .agents: CGSize(width: 600, height: 150)
    case .plugins: CGSize(width: 600, height: 146)
    }
  }
}

struct NotchTodo: Codable, Identifiable, Equatable {
  var id = UUID()
  var title: String
  var done = false
}

/// The to-dos, the tray's files and the prompter's script, kept in Sweetmac's preferences.
@MainActor final class NotchShelf: ObservableObject {
  private let defaults: UserDefaults
  @Published private(set) var todos: [NotchTodo] { didSet { save(todos, "notchTodos") } }
  @Published private(set) var files: [URL] { didSet { defaults.set(files.map(\.path), forKey: "notchTray") } }
  /// The Nook's scratch note.
  @Published var note: String { didSet { defaults.set(note, forKey: "notchNote") } }
  @Published var script: String { didSet { defaults.set(script, forKey: "notchScript") } }
  @Published var speed: Double { didSet { defaults.set(speed, forKey: "notchSpeed") } }
  @Published var textSize: Int { didSet { defaults.set(textSize, forKey: "notchTextSize") } }

  static let textSizes: [CGFloat] = [16, 20, 26]

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    todos = defaults.data(forKey: "notchTodos").flatMap { try? JSONDecoder().decode([NotchTodo].self, from: $0) } ?? []
    files = (defaults.stringArray(forKey: "notchTray") ?? []).map { URL(fileURLWithPath: $0) }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
    note = defaults.string(forKey: "notchNote") ?? ""
    script = defaults.string(forKey: "notchScript") ?? ""
    speed = defaults.object(forKey: "notchSpeed") as? Double ?? 1
    textSize = min(Self.textSizes.count - 1, max(0, defaults.integer(forKey: "notchTextSize")))
  }

  private func save(_ value: some Encodable, _ key: String) {
    defaults.set(try? JSONEncoder().encode(value), forKey: key)
  }

  func add(todo title: String) {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if !title.isEmpty { todos.append(NotchTodo(title: title)) }
  }
  func toggle(_ id: UUID) {
    if let index = todos.firstIndex(where: { $0.id == id }) { todos[index].done.toggle() }
  }
  func remove(todo id: UUID) { todos.removeAll { $0.id == id } }
  func clearDone() { todos.removeAll(where: \.done) }

  func add(files new: [URL]) {
    for url in new where !files.contains(url) { files.append(url) }
  }
  /// Takes files out of the tray. The files themselves stay where they are.
  func remove(files gone: Set<URL>) { files.removeAll { gone.contains($0) } }
  /// Forgets files that have since been renamed, moved or deleted.
  func prune() { files.removeAll { !FileManager.default.fileExists(atPath: $0.path) } }

  enum ImageFormat: String, CaseIterable, Identifiable {
    case jpeg = "JPEG", png = "PNG", tiff = "TIFF", pdf = "PDF"
    var id: String { rawValue }
    var type: UTType {
      switch self {
      case .jpeg: .jpeg
      case .png: .png
      case .tiff: .tiff
      case .pdf: .pdf
      }
    }
  }

  static func isImage(_ url: URL) -> Bool {
    UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
  }

  /// Writes a copy in another format beside the original, never over an existing file.
  nonisolated static func convert(_ url: URL, to type: UTType) -> URL? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let ending = type.preferredFilenameExtension
    else { return nil }
    let base = url.deletingPathExtension()
    var target = base.appendingPathExtension(ending)
    var number = 2
    while FileManager.default.fileExists(atPath: target.path) {
      target = URL(fileURLWithPath: "\(base.path) \(number)").appendingPathExtension(ending)
      number += 1
    }
    guard let destination = CGImageDestinationCreateWithURL(target as CFURL, type.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImageFromSource(destination, source, 0, nil)
    return CGImageDestinationFinalize(destination) ? target : nil
  }
}

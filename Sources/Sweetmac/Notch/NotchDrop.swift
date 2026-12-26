import AppKit
import UniformTypeIdentifiers

/// What the notch's shelf takes, and how each thing becomes a file that can be dragged out again.
enum NotchDrop {
  static let types: [UTType] = [.fileURL, .image, .url, .plainText]

  static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
    let objects = pasteboard.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? []
    return objects.compactMap { $0 as? URL }.filter(\.isFileURL)
  }

  static func file(from provider: NSItemProvider, saveTo folder: URL = DockDrop.folder) async -> URL? {
    if let file = await DockDrop.file(from: provider, saveTo: folder) { return file }
    if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
      let link: URL? = await withCheckedContinuation { done in
        _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
      }
      if let link { return keep(link: link, in: folder) }
    }
    guard provider.canLoadObject(ofClass: String.self) else { return nil }
    let text: String? = await withCheckedContinuation { done in
      _ = provider.loadObject(ofClass: String.self) { text, _ in done.resume(returning: text) }
    }
    return text.flatMap { keep(text: $0, in: folder) }
  }

  /// Text that is only a web address is kept as a link.
  static func keep(text: String, in folder: URL) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if !trimmed.contains(where: \.isWhitespace), let link = URL(string: trimmed),
      ["http", "https"].contains(link.scheme?.lowercased()), link.host != nil
    {
      return keep(link: link, in: folder)
    }
    return write(Data(text.utf8), named: String(trimmed.prefix { !$0.isNewline }), "txt", in: folder)
  }

  static func keep(link: URL, in folder: URL) -> URL? {
    guard let data = try? PropertyListEncoder().encode(["URL": link.absoluteString]) else { return nil }
    return write(data, named: link.host ?? "Link", "webloc", in: folder)
  }

  /// Never over a file that is there already. The name comes from another app, so it is cleaned.
  private static func write(_ data: Data, named name: String, _ ending: String, in folder: URL) -> URL? {
    let clean = String(name.map { "/:\\".contains($0) ? "-" : $0 }.prefix(40))
      .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.controlCharacters))
    let base = clean.isEmpty ? "Dropped" : clean
    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      var file = folder.appendingPathComponent("\(base).\(ending)")
      var number = 2
      while FileManager.default.fileExists(atPath: file.path) {
        file = folder.appendingPathComponent("\(base) \(number).\(ending)")
        number += 1
      }
      try data.write(to: file, options: .withoutOverwriting)
      return file
    } catch { return nil }
  }
}

/// Notices something being dragged toward the notch, so the shelf can open before it gets there.
/// It only hears mouse events from other apps: nothing runs between them, and no permission is
/// needed. The drag pasteboard says whether anything is being carried, and is only asked near the
/// notch.
@MainActor final class NotchDragWatch {
  /// Where a drag counts as heading for the notch, in screen coordinates.
  var zone: () -> CGRect = { .zero }
  var changed: (Bool) -> Void = { _ in }
  private let pasteboard: NSPasteboard
  private var monitor: Any?
  /// The pasteboard's count when the button went down. A drag of something raises it.
  private var baseline = 0
  private(set) var near = false

  init(pasteboard: NSPasteboard = NSPasteboard(name: .drag)) { self.pasteboard = pasteboard }

  static let carried: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .png, .tiff, .string]

  func start() {
    guard monitor == nil else { return }
    baseline = pasteboard.changeCount
    monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
      [weak self] event in
      MainActor.assumeIsolated { self?.handle(event.type, at: NSEvent.mouseLocation) }
    }
  }

  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    near = false
  }

  func handle(_ type: NSEvent.EventType, at point: CGPoint) {
    switch type {
    case .leftMouseDown:
      set(false)
      baseline = pasteboard.changeCount
    case .leftMouseDragged:
      // The top edge of the screen counts, which `contains` leaves out.
      let inside = zone().insetBy(dx: 0, dy: -1).contains(point)
      if inside && !near {
        guard pasteboard.changeCount != baseline, pasteboard.availableType(from: Self.carried) != nil else { return }
      }
      set(inside)
    case .leftMouseUp: set(false)
    default: break
    }
  }

  private func set(_ now: Bool) {
    guard now != near else { return }
    near = now
    changed(now)
  }
}

import AppKit
import SwiftUI

/// Sweetmac's items in Finder's right-click menu. They are macOS Services, declared in build.sh,
/// so nothing runs until one is chosen.
enum FinderTool: String, CaseIterable, Identifiable {
  case convert, newText, copyPath, rename, shelf
  var id: Self { self }

  /// The same words as the menu item in build.sh.
  var title: String {
    switch self {
    case .convert: "Convert with Sweetmac…"
    case .newText: "New Text File Here"
    case .copyPath: "Copy Path"
    case .rename: "Rename with Sweetmac…"
    case .shelf: "Send to Notch Shelf"
    }
  }

  var key: String { "finderTool." + rawValue }
  func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
}

/// What the items do to files.
enum FinderActions {
  static func paths(_ urls: [URL]) -> String { urls.map(\.path).joined(separator: "\n") }

  private static func isFolder(_ url: URL) -> Bool {
    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
    return values?.isDirectory == true && values?.isPackage != true
  }

  /// Inside a folder, or beside a file. Never over an existing one.
  static func newTextFile(at url: URL) throws -> URL {
    let folder = isFolder(url) ? url : url.deletingLastPathComponent()
    var file = folder.appendingPathComponent("Untitled.txt")
    var number = 2
    while FileManager.default.fileExists(atPath: file.path) {
      file = folder.appendingPathComponent("Untitled \(number).txt")
      number += 1
    }
    try Data().write(to: file, options: .withoutOverwriting)
    return file
  }

  /// Where each file would go. In the pattern, {name} is the old name after replacing and {n} counts from 1.
  /// Extensions are kept.
  static func renames(_ urls: [URL], find: String, replace: String, pattern: String) -> [(from: URL, to: URL)] {
    urls.enumerated().map { index, url in
      let ext = isFolder(url) ? "" : url.pathExtension
      var name = url.lastPathComponent
      if !ext.isEmpty { name = String(name.dropLast(ext.count + 1)) }
      if !find.isEmpty { name = name.replacingOccurrences(of: find, with: replace) }
      name = pattern.replacingOccurrences(of: "{n}", with: String(index + 1))
        .replacingOccurrences(of: "{name}", with: name)
      if !ext.isEmpty, !name.isEmpty { name += "." + ext }
      // Appending an empty name would give the folder itself.
      let parent = url.deletingLastPathComponent().path
      return (url, URL(fileURLWithPath: parent + "/" + name))
    }
  }

  /// Why these can't be done, or nil.
  static func problem(_ moves: [(from: URL, to: URL)]) -> String? {
    var taken = Set<String>()
    // Compared without case, as most Mac disks do.
    let leaving = Set(moves.map { $0.from.path.lowercased() })
    for (from, to) in moves {
      let name = String(to.path.dropFirst(from.deletingLastPathComponent().path.count + 1))
      if name.isEmpty || name.hasPrefix(".") || name.contains("/") || name.contains(":") {
        return "“\(name)” can’t be used as a name."
      }
      if !taken.insert(to.path.lowercased()).inserted { return "Two items would be called “\(name)”." }
      if !leaving.contains(to.path.lowercased()), FileManager.default.fileExists(atPath: to.path) {
        return "“\(name)” already exists."
      }
    }
    return nil
  }

  /// All or nothing. Goes by way of temporary names, so files can trade names.
  static func rename(_ moves: [(from: URL, to: URL)]) throws {
    if let problem = problem(moves) {
      throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: problem])
    }
    let files = FileManager.default
    var done: [(URL, URL)] = []
    func move(_ from: URL, _ to: URL) throws {
      try files.moveItem(at: from, to: to)
      done.append((from, to))
    }
    do {
      let waiting = moves.map { $0.from.deletingLastPathComponent().appendingPathComponent(".sweetmac-\(UUID().uuidString)") }
      for (item, temp) in zip(moves, waiting) { try move(item.from, temp) }
      for (item, temp) in zip(moves, waiting) { try move(temp, item.to) }
    } catch {
      for (from, to) in done.reversed() { try? files.moveItem(at: to, to: from) }
      throw error
    }
  }

  /// One after another through Converter, each saved beside its original.
  @MainActor static func convert(
    _ urls: [URL], image: ImageFormat, audio: AudioFormat, video: VideoSize?, progress: (Int) -> Void = { _ in }
  ) async -> (made: [URL], failed: [String]) {
    var made: [URL] = [], failed: [String] = []
    for (index, url) in urls.enumerated() {
      progress(index)
      let model = ConverterModel()
      model.imageFormat = image
      model.audioFormat = audio
      model.audioOnly = video == nil
      model.size = video ?? .full
      await withCheckedContinuation { done in
        model.start(url) { output, error in
          if let output { made.append(output) } else { failed.append("\(url.lastPathComponent): \(error ?? "Cancelled")") }
          done.resume()
        }
      }
    }
    return (made, failed)
  }
}

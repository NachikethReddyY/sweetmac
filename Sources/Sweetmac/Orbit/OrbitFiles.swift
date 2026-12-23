import AppKit

/// Moving, copying and pasting into a folder. Nothing is ever written over.
enum OrbitFiles {
  struct Change: Equatable {
    var from: URL
    var to: URL
    var moved: Bool
  }

  enum Content: Equatable {
    case files([URL])
    case image(Data)
    case text(String)
  }

  /// "name 2.ext" and so on until the name is free.
  static func free(_ name: String, in folder: URL) -> URL {
    let base = (name as NSString).deletingPathExtension
    let type = (name as NSString).pathExtension
    var url = folder.appendingPathComponent(name)
    var number = 2
    while FileManager.default.fileExists(atPath: url.path) {
      url = folder.appendingPathComponent(type.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(type)")
      number += 1
    }
    return url
  }

  /// Like the Finder: moves on the same disk, copies to another one or when asked to.
  static func deliver(_ files: [URL], to folder: URL, copy: Bool) throws -> [Change] {
    var changes: [Change] = []
    let target = folder.standardizedFileURL.resolvingSymlinksInPath()
    for file in files.map(\.standardizedFileURL) {
      let real = file.resolvingSymlinksInPath()
      if !copy && real.deletingLastPathComponent().path == target.path { continue }
      // A folder cannot go inside itself.
      if target.path == real.path || target.path.hasPrefix(real.path + "/") { continue }
      let to = free(file.lastPathComponent, in: folder)
      let move = !copy && sameVolume(file, folder)
      if move {
        try FileManager.default.moveItem(at: file, to: to)
      } else {
        try FileManager.default.copyItem(at: file, to: to)
      }
      changes.append(Change(from: file, to: to, moved: move))
    }
    return changes
  }

  private static func sameVolume(_ a: URL, _ b: URL) -> Bool {
    func volume(_ url: URL) -> NSObject? {
      (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
    }
    return volume(a) == volume(b)
  }

  /// Puts moved files back, and sends copies to the Trash.
  static func undo(_ changes: [Change]) throws {
    for change in changes.reversed() {
      if change.moved {
        try FileManager.default.moveItem(
          at: change.to, to: free(change.from.lastPathComponent, in: change.from.deletingLastPathComponent()))
      } else {
        try FileManager.default.trashItem(at: change.to, resultingItemURL: nil)
      }
    }
  }

  /// What is on the clipboard. Passwords and other concealed items are left alone.
  static func content(of board: NSPasteboard) -> Content? {
    guard board.types?.contains(.init("org.nspasteboard.ConcealedType")) != true else { return nil }
    let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    if let urls, !urls.isEmpty { return .files(urls) }
    if let png = board.data(forType: .png) { return .image(png) }
    if let tiff = board.data(forType: .tiff),
      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    {
      return .image(png)
    }
    if let text = board.string(forType: .string), !text.isEmpty { return .text(text) }
    return nil
  }

  static func paste(_ content: Content, into folder: URL, at date: Date = Date()) throws -> [Change] {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    let stamp = format.string(from: date)
    let file: URL
    switch content {
    case .files(let urls): return try deliver(urls, to: folder, copy: true)
    case .image(let data):
      file = free("Pasted Image \(stamp).png", in: folder)
      try data.write(to: file, options: .withoutOverwriting)
    case .text(let text):
      file = free("Pasted Text \(stamp).txt", in: folder)
      try Data(text.utf8).write(to: file, options: .withoutOverwriting)
    }
    return [Change(from: file, to: file, moved: false)]
  }
}

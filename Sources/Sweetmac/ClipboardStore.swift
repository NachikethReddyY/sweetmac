import AppKit

/// One atomic file per clip keeps small copies from rewriting the entire image history.
final class ClipboardStore {
  static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".sweet/clipboard", isDirectory: true)

  let directory: URL
  private let manager = FileManager.default

  private struct Record: Codable {
    let payload: Payload
    let date: Date
    let source: String
    let collection: String?
    let icon: Data?
  }

  struct Tabs: Codable {
    let names: [String]
    let colors: [String: Int]
  }

  init(directory: URL) throws {
    self.directory = directory
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let attributes = try manager.attributesOfItem(atPath: directory.path)
    guard attributes[.type] as? FileAttributeType == .typeDirectory,
      attributes[.ownerAccountID] as? UInt32 == getuid()
    else {
      throw CocoaError(.fileWriteNoPermission)
    }
    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
  }

  private func write<T: Encodable>(_ value: T, to url: URL) throws {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    try encoder.encode(value).write(to: url, options: .atomic)
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }

  private var tabsURL: URL { directory.appendingPathComponent("tabs.plist") }

  func loadTabs() throws -> Tabs? {
    guard manager.fileExists(atPath: tabsURL.path) else { return nil }
    return try PropertyListDecoder().decode(Tabs.self, from: Data(contentsOf: tabsURL))
  }

  func saveTabs(_ tabs: Tabs) throws {
    let before = size(tabsURL)
    try write(tabs, to: tabsURL)
    bytes += size(tabsURL) - before
  }

  private func files() throws -> [URL] {
    try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .filter {
        $0.pathExtension == "clip"
          && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil
      }
  }

  struct Metadata: Codable {
    let date: Date
    let source: String
    let collection: String?
    let icon: Data?
    let index: ImageIndex?
    let label: String
    let fingerprint: Data
    let preview: String
    let truncated: Bool
  }

  private let lock = NSLock()
  private var cache: [(UUID, Payload)] = []
  var cachedCount: Int { lock.withLock { cache.count } }
  private(set) var bytes: Int64 = 0

  private func url(_ id: UUID, _ ext: String) -> URL {
    directory.appendingPathComponent(id.uuidString).appendingPathExtension(ext)
  }

  private func size(_ url: URL) -> Int64 {
    (try? manager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
  }

  private func remember(_ id: UUID, _ payload: Payload) {
    cache.removeAll { $0.0 == id }
    let budget = 16 * 1024 * 1024
    guard payload.bytes <= budget else { return }
    cache.append((id, payload))
    var bytes = cache.reduce(0) { $0 + $1.1.bytes }
    while cache.count > 20 || bytes > budget {
      bytes -= cache.removeFirst().1.bytes
    }
  }

  func read(_ id: UUID, cache shouldCache: Bool = true) -> Payload? {
    lock.withLock {
      if let hit = cache.first(where: { $0.0 == id }) {
        if shouldCache { remember(id, hit.1) }
        return hit.1
      }
      guard let data = try? Data(contentsOf: url(id, "clip"), options: .mappedIfSafe),
        let record = try? PropertyListDecoder().decode(Record.self, from: data)
      else { return nil }
      if shouldCache { remember(id, record.payload) }
      return record.payload
    }
  }

  // A running application's TIFF can contain dozens of high-resolution representations.
  private func compactIcon(_ icon: NSImage?) -> Data? {
    guard let icon,
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 96,
        pixelsHigh: 96, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: rep)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    icon.draw(in: NSRect(x: 0, y: 0, width: 96, height: 96))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
  }

  private func writeMetadata(_ clip: Clip) throws {
    let file = url(clip.id, "meta")
    let before = size(file)
    let metadata = Metadata(
      date: clip.date, source: clip.source, collection: clip.collection,
      icon: compactIcon(clip.icon), index: clip.index, label: clip.label,
      fingerprint: clip.fingerprint, preview: clip.preview, truncated: clip.truncated)
    try write(metadata, to: file)
    bytes += size(file) - before
  }

  func save(_ clip: Clip) throws {
    guard let payload = clip.availablePayload else { throw CocoaError(.fileReadUnknown) }
    let file = url(clip.id, "clip")
    let record = Record(
      payload: payload, date: clip.date, source: clip.source,
      collection: clip.collection, icon: compactIcon(clip.icon))
    let before = size(file)
    try write(record, to: file)
    bytes += size(file) - before
    try writeMetadata(clip)
    lock.withLock { remember(clip.id, payload) }
  }

  func load() throws -> [Clip] {
    bytes = size(tabsURL)
    return try files().compactMap { file -> Clip? in
      try autoreleasepool { () throws -> Clip? in
        guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
          try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { return nil }
        let sidecar = url(id, "meta")
        bytes += size(file) + size(sidecar)
        let metadata = (try? Data(contentsOf: sidecar, options: .mappedIfSafe)).flatMap {
          try? PropertyListDecoder().decode(Metadata.self, from: $0)
        }
        if let metadata, (metadata.icon?.count ?? 0) < 100_000 {
          return Clip(id: id, metadata: metadata, disk: self)
        }
        // Upgrade existing records one at a time, keeping their original payload intact.
        guard
          let record = try? PropertyListDecoder().decode(Record.self, from: Data(contentsOf: file))
        else { return nil }
        var clip = Clip(
          id: id, payload: record.payload, date: record.date, source: record.source,
          icon: compactIcon(record.icon.flatMap { NSImage(data: $0) }).flatMap {
            NSImage(data: $0)
          },
          collection: metadata == nil ? record.collection : metadata?.collection,
          index: metadata?.index)
        if (record.icon?.count ?? 0) >= 100_000 {
          try save(clip)
        } else {
          try writeMetadata(clip)
        }
        clip.offload(to: self)
        return clip
      }
    }.sorted { $0.date > $1.date }
  }

  func sync(_ clips: [Clip], replacing old: [Clip]) throws {
    let previous = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
    for clip in clips {
      if let existing = previous[clip.id] {
        if existing.collection != clip.collection || existing.index != clip.index {
          try writeMetadata(clip)
        }
      } else if !manager.fileExists(atPath: url(clip.id, "clip").path) {
        try save(clip)
      }
    }
    let remaining = Set(clips.map(\.id))
    for clip in old where !remaining.contains(clip.id) {
      lock.withLock { cache.removeAll { $0.0 == clip.id } }
      for ext in ["clip", "meta"] {
        let file = url(clip.id, ext)
        let count = size(file)
        if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
        bytes -= count
      }
    }
  }
}

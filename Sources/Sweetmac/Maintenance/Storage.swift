import CryptoKit
import Foundation

struct DiskItem: Identifiable, Hashable, Sendable {
  let url: URL
  let category: String
  let bytes: Int64
  let modified: Date
  let device: Int32
  let inode: UInt64
  var id: URL { url }

  init?(_ url: URL, category: String) {
    var info = stat()
    guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else {
      return nil
    }
    self.url = url
    self.category = category
    bytes = info.st_size
    device = info.st_dev
    inode = info.st_ino
    modified = Date(
      timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec)
        / 1e9)
  }

  func unchanged(at path: URL) -> Bool {
    guard path.resolvingSymlinksInPath().standardizedFileURL.path == path.standardizedFileURL.path,
      let current = DiskItem(path, category: category)
    else { return false }
    return current.inode == inode && current.device == device && current.bytes == bytes
      && current.modified == modified
  }

  func digest() throws -> SHA256.Digest {
    guard unchanged(at: url) else { throw CocoaError(.fileReadUnknown) }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var hash = SHA256()
    while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
      try Task.checkCancellation()
      hash.update(data: data)
    }
    return hash.finalize()
  }
}

struct StorageReport: Sendable {
  var files: [DiskItem] = []
  var buckets: [String: Int64] = [:]
  var skipped = 0
  var total: Int64 { buckets.values.reduce(0, +) }

  static func scan(_ root: URL, category: String? = nil, before cutoff: Date? = nil) throws -> Self
  {
    let fm = FileManager.default
    let base = root.standardizedFileURL
    var result = Self()
    guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
      base.path == base.resolvingSymlinksInPath().path
    else {
      result.skipped = 1
      return result
    }
    let keys: [URLResourceKey] = [
      .isSymbolicLinkKey, .isRegularFileKey, .isUbiquitousItemKey, .isPackageKey, .isDirectoryKey,
    ]
    var errors = 0
    guard
      let walker = fm.enumerator(
        at: base, includingPropertiesForKeys: keys,
        options: [.skipsPackageDescendants, .skipsHiddenFiles],
        errorHandler: { _, _ in
          errors += 1
          return true
        })
    else {
      throw CocoaError(.fileReadNoPermission)
    }
    for case let url as URL in walker {
      try Task.checkCancellation()
      guard let flags = try? url.resourceValues(forKeys: Set(keys)),
        flags.isSymbolicLink != true, flags.isUbiquitousItem != true, flags.isPackage != true
      else {
        if url.hasDirectoryPath { walker.skipDescendants() }
        result.skipped += 1
        continue
      }
      guard flags.isRegularFile == true else { continue }
      let relative = url.standardizedFileURL.pathComponents.dropFirst(base.pathComponents.count)
      let bucket = category ?? (relative.count > 1 ? String(relative.first!) : "Top-level files")
      guard let file = DiskItem(url, category: bucket), file.bytes > 0 else { continue }
      if let cutoff, file.modified >= cutoff { continue }
      result.buckets[bucket, default: 0] += file.bytes
      result.files.append(file)
    }
    result.skipped += errors
    result.files.sort { $0.bytes > $1.bytes }
    return result
  }

  static func cleanup(
    home: URL = FileManager.default.homeDirectoryForCurrentUser, now: Date = Date()
  ) throws -> Self {
    var report = Self()
    for (path, category, days) in [
      ("Library/Caches", "App caches", 30), ("Library/Logs", "Logs", 30),
      ("Library/Developer/Xcode/DerivedData", "Xcode builds", 30),
      (".npm/_cacache", "npm cache", 60),
    ] {
      let root = home.appendingPathComponent(path)
      guard FileManager.default.fileExists(atPath: root.path) else { continue }
      let partial = try scan(
        root, category: category, before: now.addingTimeInterval(-Double(days) * 86400))
      report.files += partial.files
      report.buckets.merge(partial.buckets, uniquingKeysWith: +)
      report.skipped += partial.skipped
    }
    report.files.sort { $0.bytes > $1.bytes }
    return report
  }

  func duplicateGroups() throws -> [[DiskItem]] {
    var groups = [[DiskItem]]()
    for matches in Dictionary(grouping: files, by: \.bytes).values where matches.count > 1 {
      var hashes: [SHA256.Digest: [DiskItem]] = [:]
      for file in matches {
        try Task.checkCancellation()
        if let hash = try? file.digest() { hashes[hash, default: []].append(file) }
      }
      for group in hashes.values where group.count > 1 {
        groups.append(group.sorted { $0.url.path < $1.url.path })
      }
    }
    try Task.checkCancellation()
    return groups.sorted { $0[0].bytes > $1[0].bytes }
  }

  mutating func remove(_ urls: Set<URL>) {
    files.removeAll { urls.contains($0.url) }
    buckets = files.reduce(into: [:]) { $0[$1.category, default: 0] += $1.bytes }
  }
}

struct TrashReceipt: Sendable {
  let original: DiskItem
  let destination: URL

  static func move(_ item: DiskItem) throws -> Self {
    guard item.unchanged(at: item.url) else { throw CocoaError(.fileReadUnknown) }
    var destination: NSURL?
    try FileManager.default.trashItem(at: item.url, resultingItemURL: &destination)
    guard let url = destination as URL? else { throw CocoaError(.fileWriteUnknown) }
    return Self(original: item, destination: url)
  }

  func restore() throws {
    let parent = original.url.deletingLastPathComponent()
    guard parent.resolvingSymlinksInPath().path == parent.path, original.unchanged(at: destination),
      !FileManager.default.fileExists(atPath: original.url.path)
    else { throw CocoaError(.fileWriteFileExists) }
    try FileManager.default.moveItem(at: destination, to: original.url)
  }
}

extension Int64 {
  var fileSize: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

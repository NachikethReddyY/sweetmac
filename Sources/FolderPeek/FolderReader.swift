import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum PeekProblem: Error, Equatable, Sendable {
  case denied, gone, cloudOnly, locked, damaged, notSupported, failed(String)
}

/// Lets the main thread stop work that is running on another one.
final class PeekStop: @unchecked Sendable {
  private let lock = NSLock()
  private var stopped = false
  var isStopped: Bool { lock.withLock { stopped } }
  func stop() { lock.withLock { stopped = true } }
}

/// Reads folders without following links, downloading cloud files or loading everything at once.
enum FolderReader {
  static let itemLimit = 20_000
  static let depthLimit = 100
  static let walkLimit = 2_000_000

  /// Opening a file that is only in the cloud normally downloads it. For this thread, for as long
  /// as `work` runs, macOS returns an error instead.
  static func withoutDownloading<T>(_ work: () throws -> T) rethrows -> T {
    let old = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(old, 0)) }
    return try work()
  }

  static func problem(_ code: Int32) -> PeekProblem {
    switch code {
    case EACCES, EPERM: .denied
    case ENOENT, ENOTDIR: .gone
    case EDEADLK: .cloudOnly
    default: .failed(String(cString: strerror(code)))
    }
  }

  static func isCloudOnly(_ path: String) -> Bool {
    var status = stat()
    return lstat(path, &status) == 0 && status.st_flags & UInt32(SF_DATALESS) != 0
  }

  // MARK: One folder

  private static let keys: Set<URLResourceKey> = [
    .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isRegularFileKey, .isHiddenKey, .fileSizeKey,
    .contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey, .contentTypeKey, .tagNamesKey,
  ]

  /// Hands over the contents in batches, the first one small so something shows at once.
  /// Returns whether there was more than the limit.
  static func list(
    _ folder: URL, limit: Int = itemLimit, stop: PeekStop, emit: ([PeekInfo]) -> Void
  ) throws -> Bool {
    try withoutDownloading {
      let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK)
      guard descriptor >= 0 else { throw problem(errno) }
      close(descriptor)
      var failure: PeekProblem?
      guard let files = FileManager.default.enumerator(
        at: folder, includingPropertiesForKeys: Array(keys), options: .skipsSubdirectoryDescendants,
        errorHandler: { _, error in
          let code = ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.code
          failure = code.map { problem(Int32(truncatingIfNeeded: $0)) } ?? .failed(error.localizedDescription)
          return true
        })
      else { throw PeekProblem.gone }
      var batch: [PeekInfo] = []
      var kinds = PeekKinds()
      var count = 0
      var size = 100
      while !stop.isStopped {
        // Each round's temporary objects go before the next, or a huge folder would pile them up.
        let more = autoreleasepool { () -> Bool in
          guard let url = files.nextObject() as? URL else { return false }
          guard count < limit else {
            count += 1
            return false
          }
          count += 1
          batch.append(info(url, &kinds))
          return true
        }
        guard more else { break }
        if batch.count >= size {
          emit(batch)
          batch = []
          size = 1_000
        }
      }
      if !batch.isEmpty { emit(batch) }
      if count == 0, let failure { throw failure }
      return count > limit
    }
  }

  static func info(_ url: URL, _ kinds: inout PeekKinds) -> PeekInfo {
    var info = PeekInfo(name: url.lastPathComponent)
    guard let values = try? url.resourceValues(forKeys: keys) else {
      info.isRegular = false
      return info
    }
    info.isLink = values.isSymbolicLink ?? false
    info.isFolder = !info.isLink && values.isDirectory ?? false
    info.isPackage = info.isFolder && values.isPackage ?? false
    info.isRegular = values.isRegularFile ?? false
    info.isHidden = values.isHidden ?? info.name.hasPrefix(".")
    info.size = info.isFolder ? nil : values.fileSize.map(Int64.init)
    info.modified = values.contentModificationDate
    info.created = values.creationDate
    info.added = values.addedToDirectoryDate
    info.tags = (values.tagNames ?? []).prefix(20).map { PeekName.clean($0) }
    if info.isLink {
      (info.type, info.kind) = (.symbolicLink, "Alias")
    } else {
      (info.type, info.kind) = kinds.of(info.name, folder: info.isFolder, type: values.contentType)
    }
    let path = url.path
    info.isCloudOnly = isCloudOnly(path)
    info.opened = lastOpened(path)
    info.comment = comment(path)
    return info
  }

  private static func attribute(_ name: String, of path: String, limit: Int) -> Data? {
    let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
    guard size > 0, size <= limit else { return nil }
    var data = Data(count: size)
    let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
    return read == size ? data : nil
  }

  /// The date the Finder shows. A file's access date also changes when something merely reads it.
  static func lastOpened(_ path: String) -> Date? {
    guard let data = attribute("com.apple.lastuseddate#PS", of: path, limit: 16), data.count == 16 else { return nil }
    let seconds = data.withUnsafeBytes { Int64(littleEndian: $0.loadUnaligned(as: Int64.self)) }
    return seconds > 0 && seconds < 32_503_680_000 ? Date(timeIntervalSince1970: Double(seconds)) : nil
  }

  static func comment(_ path: String) -> String {
    guard let data = attribute("com.apple.metadata:kMDItemFinderComment", of: path, limit: 65_536),
      let text = try? PropertyListSerialization.propertyList(from: data, format: nil) as? String
    else { return "" }
    return PeekName.clean(text)
  }

  // MARK: Details a tile asks for

  /// Nil when it can't be read. Never more than 10,000, since only a glance is needed.
  static func count(_ folder: URL, hidden: Bool) -> Int? {
    withoutDownloading {
      guard let directory = opendir(folder.path) else { return nil }
      defer { closedir(directory) }
      var count = 0
      while count < 10_000, let entry = readdir(directory) {
        let first = entry.pointee.d_name.0, second = entry.pointee.d_name.1, third = entry.pointee.d_name.2
        let dot = CChar(UInt8(ascii: "."))
        if first == dot && (second == 0 || (second == dot && third == 0) || !hidden) { continue }
        count += 1
      }
      return count
    }
  }

  /// Reads a picture's header without decoding it.
  static func dimensions(_ file: URL) -> CGSize? {
    withoutDownloading {
      let options = [kCGImageSourceShouldCache: false] as CFDictionary
      guard let source = CGImageSourceCreateWithURL(file as CFURL, options),
        let values = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
        let width = values[kCGImagePropertyPixelWidth] as? Double, let height = values[kCGImagePropertyPixelHeight] as? Double,
        width > 0, height > 0
      else { return nil }
      // 5 to 8 are the turned orientations.
      let turned = (values[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
      return turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }
  }

  // MARK: Total size

  /// Folders macOS asks permission for. Adding up a folder above them, such as the home folder,
  /// must not make a string of prompts appear; opening one of them yourself still works.
  static func guarded(below root: URL, home: String = NSHomeDirectoryForUser(NSUserName()) ?? NSHomeDirectory()) -> Set<String> {
    let base = root.resolvingSymlinksInPath().path
    let start = base == "/" ? "/" : base + "/"
    var paths = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Library", ".Trash"].map { home + "/" + $0 }
    paths += ["/Volumes", "/Network", "/System/Volumes"]
    if base == home + "/Library" {
      paths += [
        "Accounts", "AddressBook", "Calendars", "Containers", "Group Containers", "Mail", "Messages", "Mobile Documents",
        "CloudStorage", "Photos", "Reminders", "Safari", "Cookies", "HomeKit", "Application Support",
      ].map { base + "/" + $0 }
    }
    return Set(paths.filter { $0.hasPrefix(start) }.map { String($0.dropFirst(start.count)) })
  }

  private static let libraries: Set<String> = ["photoslibrary", "musiclibrary", "tvlibrary", "aplibrary"]

  static func isGuardedLibrary(_ name: String) -> Bool {
    libraries.contains((name as NSString).pathExtension.lowercased())
  }

  private final class Walk {
    let stop: PeekStop
    let hidden: Bool
    let skip: Set<String>
    let report: ([String: PeekTotal], PeekTotal) -> Void
    var fresh: [String: PeekTotal] = [:]
    var running = PeekTotal()
    var seen = 0
    var kept = 0
    var linked: Set<UInt64> = []
    var packages: [String: Bool] = [:]
    var last = DispatchTime.now().uptimeNanoseconds
    var device: dev_t = 0

    init(stop: PeekStop, hidden: Bool, skip: Set<String>, report: @escaping ([String: PeekTotal], PeekTotal) -> Void) {
      (self.stop, self.hidden, self.skip, self.report) = (stop, hidden, skip, report)
    }

    func isPackage(_ name: String) -> Bool {
      let ending = (name as NSString).pathExtension.lowercased()
      guard !ending.isEmpty else { return false }
      if let known = packages[ending] { return known }
      let answer = UTType(filenameExtension: ending, conformingTo: .directory)?.conforms(to: .package) ?? false
      if packages.count < 2_000 { packages[ending] = answer }
      return answer
    }

    func tick() {
      let now = DispatchTime.now().uptimeNanoseconds
      guard now - last > 300_000_000 else { return }
      last = now
      report(fresh, running)
      fresh = [:]
    }

    /// Takes over the descriptor. Items inside a package or a hidden folder add size but aren't
    /// counted, as the Finder shows a package as one file.
    func folder(_ descriptor: Int32, _ place: String, depth: Int, counts: Bool) -> PeekTotal {
      var total = PeekTotal()
      guard let directory = fdopendir(descriptor) else {
        close(descriptor)
        total.isPartial = true
        return total
      }
      defer { closedir(directory) }
      while !stop.isStopped {
        errno = 0
        guard let entry = readdir(directory) else {
          if errno != 0 { total.isPartial = true }
          break
        }
        let name = withUnsafePointer(to: &entry.pointee.d_name) {
          $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
        }
        if name == "." || name == ".." { continue }
        seen += 1
        guard seen <= walkLimit else {
          total.isPartial = true
          break
        }
        if seen % 512 == 0 { tick() }
        var status = stat()
        guard fstatat(dirfd(directory), name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
          total.isPartial = true
          continue
        }
        let isHidden = name.hasPrefix(".") || status.st_flags & UInt32(UF_HIDDEN) != 0
        let counted = counts && (hidden || !isHidden)
        if counted {
          total.items += 1
          running.items += 1
        }
        if status.st_mode & S_IFMT == S_IFDIR {
          let below = place.isEmpty ? name : place + "/" + name
          // Other disks, protected folders and folders still in the cloud are left alone.
          guard status.st_dev == device, depth < depthLimit, !skip.contains(below), !isGuardedLibrary(name),
            status.st_flags & UInt32(SF_DATALESS) == 0
          else {
            total.isPartial = true
            continue
          }
          let next = openat(dirfd(directory), name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
          guard next >= 0 else {
            total.isPartial = true
            continue
          }
          let inside = folder(next, below, depth: depth + 1, counts: counted && !isPackage(name))
          if kept < 50_000 {
            fresh[below] = inside
            kept += 1
          }
          total.add(inside)
        } else {
          // A file with several names is stored once.
          if status.st_nlink > 1, linked.count < 200_000, !linked.insert(status.st_ino).inserted { continue }
          let file = PeekTotal(bytes: Int64(status.st_size))
          total.add(file)
          running.add(file)
        }
      }
      return total
    }
  }

  /// Adds up everything inside. One pass gives each folder's own total as well, by its place.
  static func total(
    _ root: URL, hidden: Bool, stop: PeekStop, skip: Set<String>? = nil,
    report: @escaping ([String: PeekTotal], PeekTotal) -> Void
  ) -> PeekTotal {
    withoutDownloading {
      let walk = Walk(stop: stop, hidden: hidden, skip: skip ?? guarded(below: root), report: report)
      let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK)
      var status = stat()
      guard descriptor >= 0, fstat(descriptor, &status) == 0 else {
        if descriptor >= 0 { close(descriptor) }
        return PeekTotal(isPartial: true)
      }
      walk.device = status.st_dev
      let total = walk.folder(descriptor, "", depth: 0, counts: true)
      if !stop.isStopped { report(walk.fresh, total) }
      return total
    }
  }
}

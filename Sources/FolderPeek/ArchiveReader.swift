import Foundation

/// One line of an archive's index. Nothing here has been unpacked.
struct ArchiveEntry: Sendable, Equatable {
  var path: [String]
  var isFolder = false
  var isLink = false
  var isLocked = false
  var size: Int64?
  var modified: Date?
}

struct ArchiveSummary: Sendable, Equatable {
  var hasLocked = false
  /// Entries whose names point outside the folder they would be unpacked into.
  var unsafe = 0
  /// It ended early or stopped making sense. What came before is still shown.
  var isDamaged = false
  /// There was more than the limits allow.
  var isCut = false
}

/// What an archive may cost. A small file can claim, or unpack to, almost anything.
struct ArchiveLimits: Sendable {
  var entries = 100_000
  var depth = 64
  var indexBytes = 32 << 20
  var unpackedBytes: Int64 = 8 << 30
  var seconds = 20.0
}

/// Lists zip and tar archives by reading their indexes. Contents are never written anywhere, and
/// compressed tars are only read through in memory, a block at a time.
enum ArchiveReader {
  static func read(
    _ url: URL, limits: ArchiveLimits = ArchiveLimits(), stop: PeekStop = PeekStop(),
    emit: @escaping ([ArchiveEntry]) -> Void
  ) throws -> ArchiveSummary {
    try FolderReader.withoutDownloading {
      let file = try ArchiveFile(url)
      let sink = ArchiveSink(limits: limits, stop: stop, emit: emit)
      defer { sink.flush() }
      let start = try file.bytes(at: 0, count: 512)
      if start.starts(with: [0x50, 0x4B]) || url.pathExtension.lowercased() == "zip" {
        try ZipReader.read(file, into: sink)
        return sink.summary
      }
      let codec: Decoder? =
        start.starts(with: [0x1F, 0x8B]) ? try GzipDecoder()
        : start.starts(with: Array("BZh".utf8)) ? try BzipDecoder()
        : start.starts(with: [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) ? try XzipDecoder() : nil
      if let codec {
        let stream = UnpackedStream(file, codec, limits: limits, stop: stop)
        if try !TarReader.read(stream, into: sink) {
          // One compressed file rather than an archive.
          sink.add(ArchiveEntry(path: [singleName(url, start)], modified: gzipDate(start)))
        }
      } else if try !TarReader.read(PlainStream(file), into: sink) {
        throw PeekProblem.notSupported
      }
      return sink.summary
    }
  }

  /// gzip can record the file's own name after its ten-byte header.
  private static func singleName(_ url: URL, _ start: [UInt8]) -> String {
    if start.starts(with: [0x1F, 0x8B]), start.count > 10, start[3] & 0x08 != 0, start[3] & 0x04 == 0,
      let end = start[10...].firstIndex(of: 0), end > 10
    {
      let name = String(decoding: start[10..<end], as: UTF8.self)
      return name.split(separator: "/").last.map(String.init) ?? url.deletingPathExtension().lastPathComponent
    }
    return url.deletingPathExtension().lastPathComponent
  }

  private static func gzipDate(_ start: [UInt8]) -> Date? {
    guard start.starts(with: [0x1F, 0x8B]), start.count >= 8 else { return nil }
    let seconds = start.number32(4)
    return seconds > 0 ? Date(timeIntervalSince1970: Double(seconds)) : nil
  }
}

/// Collects entries, applies the limits and passes them on in batches.
final class ArchiveSink {
  let limits: ArchiveLimits
  let stop: PeekStop
  private let emit: ([ArchiveEntry]) -> Void
  private var batch: [ArchiveEntry] = []
  private var size = 200
  private var last = DispatchTime.now().uptimeNanoseconds
  private(set) var count = 0
  var summary = ArchiveSummary()

  init(limits: ArchiveLimits, stop: PeekStop, emit: @escaping ([ArchiveEntry]) -> Void) {
    (self.limits, self.stop, self.emit) = (limits, stop, emit)
  }

  /// False once there is no more room.
  @discardableResult func add(_ entry: ArchiveEntry) -> Bool {
    guard count < limits.entries else {
      summary.isCut = true
      return false
    }
    count += 1
    if entry.isLocked { summary.hasLocked = true }
    if entry.path.isEmpty { return true }
    guard entry.path.count <= limits.depth else {
      summary.isCut = true
      return true
    }
    batch.append(entry)
    let now = DispatchTime.now().uptimeNanoseconds
    if batch.count >= size || now - last > 300_000_000 {
      last = now
      flush()
      size = 2_000
    }
    return true
  }

  func flush() {
    if !batch.isEmpty { emit(batch) }
    batch = []
  }

  /// Splits a stored path. Leading slashes and ".." are dropped and noted, since nothing is unpacked.
  func path(_ name: String) -> [String] {
    var escapes = name.hasPrefix("/")
    let parts = name.split(separator: "/", omittingEmptySubsequences: true).filter {
      if $0 == ".." { escapes = true }
      return $0 != "." && $0 != ".."
    }
    if escapes { summary.unsafe += 1 }
    return parts.map(String.init)
  }
}

/// Reads parts of a file. Only ordinary files are opened, so a pipe can't leave it waiting.
final class ArchiveFile {
  private let descriptor: Int32
  let size: Int64

  init(_ url: URL) throws {
    descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
    guard descriptor >= 0 else { throw FolderReader.problem(errno) }
    var status = stat()
    guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
      close(descriptor)
      throw PeekProblem.notSupported
    }
    size = status.st_size
  }

  deinit { close(descriptor) }

  func read(into buffer: UnsafeMutableRawBufferPointer, at offset: Int64) throws -> Int {
    guard offset >= 0, offset < size, buffer.count > 0 else { return 0 }
    while true {
      let read = pread(descriptor, buffer.baseAddress, buffer.count, offset)
      if read >= 0 { return read }
      if errno != EINTR { throw FolderReader.problem(errno) }
    }
  }

  /// Shorter than asked for at the end of the file.
  func bytes(at offset: Int64, count: Int) throws -> [UInt8] {
    guard offset >= 0, offset < size, count > 0 else { return [] }
    var bytes = [UInt8](repeating: 0, count: Int(min(Int64(count), size - offset)))
    var filled = 0
    while filled < bytes.count {
      let read = try bytes.withUnsafeMutableBytes {
        try self.read(into: UnsafeMutableRawBufferPointer(rebasing: $0[filled...]), at: offset + Int64(filled))
      }
      guard read > 0 else { break }
      filled += read
    }
    return Array(bytes.prefix(filled))
  }
}

/// Little-endian numbers. Reading past the end gives zero, never a crash.
extension Array where Element == UInt8 {
  func number16(_ at: Int) -> UInt16 { at >= 0 && at + 2 <= count ? UInt16(self[at]) | UInt16(self[at + 1]) << 8 : 0 }
  func number32(_ at: Int) -> UInt32 { UInt32(number16(at)) | UInt32(number16(at + 2)) << 16 }
  func number64(_ at: Int) -> UInt64 { UInt64(number32(at)) | UInt64(number32(at + 4)) << 32 }
}

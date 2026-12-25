import Foundation

/// Reads a zip's directory, which sits at its end and holds every name, size and date.
enum ZipReader {
  static func read(_ file: ArchiveFile, into sink: ArchiveSink) throws {
    let tailSize = min(file.size, 22 + 65_535 + 20)
    let tailStart = file.size - tailSize
    let tail = try file.bytes(at: tailStart, count: Int(tailSize))
    guard var end = lastRecord(in: tail) else { throw PeekProblem.damaged }

    var directorySize = UInt64(tail.number32(end + 12))
    var directoryStart = UInt64(tail.number32(end + 16))
    var expected = UInt64(tail.number16(end + 10))
    var recordStart = tailStart + Int64(end)
    guard [0, 0xFFFF].contains(tail.number16(end + 4)) else { throw PeekProblem.notSupported }

    if directorySize == 0xFFFF_FFFF || directoryStart == 0xFFFF_FFFF || expected == 0xFFFF {
      // Large archives keep the real numbers in a second record.
      end -= 20
      if end >= 0, tail.number32(end) == 0x0706_4B50, let at = Int64(exactly: tail.number64(end + 8)) {
        let large = try file.bytes(at: at, count: 56)
        guard large.number32(0) == 0x0606_4B50 else { throw PeekProblem.damaged }
        expected = large.number64(32)
        directorySize = large.number64(40)
        directoryStart = large.number64(48)
        recordStart = at
      }
    }
    if expected == 0 && directorySize == 0 { return }
    guard directorySize > 0, let length = Int64(exactly: directorySize), length <= recordStart else { throw PeekProblem.damaged }
    var start = Int64(exactly: directoryStart) ?? -1
    // Something put before the archive, as in self-extracting ones, shifts every position.
    if try file.bytes(at: start, count: 4).number32(0) != 0x0201_4B50 { start = recordStart - length }
    let read = Int(min(length, Int64(sink.limits.indexBytes)))
    let bytes = try file.bytes(at: start, count: read)
    guard bytes.number32(0) == 0x0201_4B50 else {
      throw try file.bytes(at: 0, count: 8).number16(6) & 0x2000 != 0 ? PeekProblem.locked : .damaged
    }

    var at = 0
    var found: UInt64 = 0
    while at + 46 <= bytes.count, bytes.number32(at) == 0x0201_4B50, !sink.stop.isStopped {
      let nameEnd = at + 46 + Int(bytes.number16(at + 28))
      let extraEnd = nameEnd + Int(bytes.number16(at + 30))
      let next = extraEnd + Int(bytes.number16(at + 32))
      guard next <= bytes.count else { break }
      found += 1
      guard sink.add(entry(bytes, at, nameEnd, extraEnd, sink)) else { return }
      at = next
    }
    if length > read { sink.summary.isCut = true } else if found < expected && !sink.stop.isStopped { sink.summary.isDamaged = true }
    if found == 0 { throw PeekProblem.damaged }
  }

  /// The end record can be followed by a comment, which could itself contain the signature.
  private static func lastRecord(in tail: [UInt8]) -> Int? {
    guard tail.count >= 22 else { return nil }
    var spare: Int?
    for at in stride(from: tail.count - 22, through: 0, by: -1) where tail[at] == 0x50 && tail.number32(at) == 0x0605_4B50 {
      let end = at + 22 + Int(tail.number16(at + 20))
      if end == tail.count { return at }
      if end < tail.count { spare = spare ?? at }
    }
    return spare
  }

  private static func entry(_ bytes: [UInt8], _ at: Int, _ nameEnd: Int, _ extraEnd: Int, _ sink: ArchiveSink) -> ArchiveEntry {
    let flags = bytes.number16(at + 8)
    let host = bytes[at + 5]
    let attributes = bytes.number32(at + 38)
    let raw = Array(bytes[(at + 46)..<nameEnd])
    var name = text(raw, unicode: flags & 0x0800 != 0)
    var size = UInt64(bytes.number32(at + 24))
    var modified = date(bytes.number16(at + 14), bytes.number16(at + 12))

    var field = nameEnd
    while field + 4 <= extraEnd {
      let start = field + 4
      let length = Int(bytes.number16(field + 2))
      guard start + length <= extraEnd else { break }
      switch bytes.number16(field) {
      case 0x0001 where size == 0xFFFF_FFFF && length >= 8: size = bytes.number64(start)
      case 0x5455 where length >= 5 && bytes[start] & 1 != 0:
        modified = Date(timeIntervalSince1970: Double(Int32(bitPattern: bytes.number32(start + 1))))
      case 0x7075 where length > 5: name = text(Array(bytes[(start + 5)..<(start + length)]), unicode: true)
      default: break
      }
      field = start + length
    }

    // Some Windows tools separate folders with backslashes, against the format's rules.
    if host == 0 && !name.contains("/") { name = name.replacingOccurrences(of: "\\", with: "/") }
    let mode = host == 3 || host == 19 ? (attributes >> 16) & 0xF000 : 0
    return ArchiveEntry(
      path: sink.path(name), isFolder: name.hasSuffix("/") || mode == 0x4000, isLink: mode == 0xA000,
      isLocked: flags & 1 != 0, size: Int64(exactly: size), modified: modified)
  }

  /// Names without the Unicode flag are often UTF-8 anyway, and otherwise the old DOS set.
  private static func text(_ bytes: [UInt8], unicode: Bool) -> String {
    if let text = String(validatingUTF8: bytes.map { CChar(bitPattern: $0) } + [0]), !bytes.contains(0) { return text }
    let dos = String.Encoding(
      rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))
    return (unicode ? nil : String(bytes: bytes, encoding: dos)) ?? String(decoding: bytes, as: UTF8.self)
  }

  private static let calendar = Calendar(identifier: .gregorian)

  private static func date(_ day: UInt16, _ time: UInt16) -> Date? {
    guard day != 0 else { return nil }
    let (month, date) = (Int(day >> 5 & 15), Int(day & 31))
    guard (1...12).contains(month), (1...31).contains(date) else { return nil }
    return calendar.date(
      from: DateComponents(
        year: 1980 + Int(day >> 9), month: month, day: date, hour: min(Int(time >> 11), 23), minute: min(Int(time >> 5 & 63), 59),
        second: min(Int(time & 31) * 2, 59)))
  }
}

import Foundation

/// Bytes in order, from a plain file or as they are decompressed.
protocol ByteStream: AnyObject {
  /// Fewer bytes than asked for only at the end.
  func read(_ count: Int) throws -> [UInt8]
  /// False if it ended first.
  func skip(_ count: Int64) throws -> Bool
}

final class PlainStream: ByteStream {
  private let file: ArchiveFile
  private var offset: Int64 = 0
  init(_ file: ArchiveFile) { self.file = file }

  func read(_ count: Int) throws -> [UInt8] {
    let bytes = try file.bytes(at: offset, count: count)
    offset += Int64(bytes.count)
    return bytes
  }

  func skip(_ count: Int64) -> Bool {
    let (end, overflow) = offset.addingReportingOverflow(count)
    guard !overflow, end <= file.size else { return false }
    offset = end
    return true
  }
}

enum TarReader {
  private static let block = 512
  private static let longest = 1 << 20

  /// False if this isn't a tar at all.
  static func read(_ stream: ByteStream, into sink: ArchiveSink) throws -> Bool {
    var longName: String?
    var pax: [String: String] = [:]
    var isFirst = true
    do {
      while !sink.stop.isStopped {
        let header = try stream.read(block)
        if header.count < block {
          if isFirst { return false }
          // A proper one ends with empty blocks, but many tools leave them out.
          sink.summary.isDamaged = sink.summary.isDamaged || !header.isEmpty
          return true
        }
        if header.allSatisfy({ $0 == 0 }) { return true }
        guard isValid(header), let stored = number(header[124..<136]) else {
          if isFirst { return false }
          sink.summary.isDamaged = true
          return true
        }
        isFirst = false
        let type = header[156]
        let (_, tooLong) = stored.addingReportingOverflow(511)
        guard !tooLong else {
          sink.summary.isDamaged = true
          return true
        }

        switch type {
        case UInt8(ascii: "L"), UInt8(ascii: "x"):
          guard stored <= longest, let data = try body(stream, Int(stored)) else {
            sink.summary.isDamaged = true
            return true
          }
          if type == UInt8(ascii: "L") { longName = string(data[...]) } else { pax = records(data) }
          continue
        case UInt8(ascii: "K"), UInt8(ascii: "g"), UInt8(ascii: "V"):
          guard try stream.skip(padded(stored)) else {
            sink.summary.isDamaged = true
            return true
          }
          continue
        default: break
        }

        var size = stored
        if let real = pax["size"].flatMap({ Int64($0) }), real >= 0 { size = real }
        var shown = size
        if type == UInt8(ascii: "S") {
          // A file with holes: more header blocks may follow, and the true size is kept apart.
          shown = number(header[483..<495]) ?? size
          var more = header[482] != 0
          while more {
            let next = try stream.read(block)
            guard next.count == block, !sink.stop.isStopped else {
              sink.summary.isDamaged = true
              return true
            }
            more = next[504] != 0
          }
        }
        if let real = pax["GNU.sparse.realsize"].flatMap({ Int64($0) }), real >= 0 { shown = real }

        let isUstar = header[257..<262].elementsEqual("ustar".utf8)
        var name = string(header[0..<100])
        // GNU tar uses the prefix field for other things.
        if isUstar, header[262] == 0, header[345] != 0 { name = string(header[345..<500]) + "/" + name }
        name = pax["GNU.sparse.name"] ?? pax["path"] ?? longName ?? name
        let modified = (pax["mtime"].flatMap { Double($0) } ?? number(header[136..<148]).map(Double.init)).flatMap {
          $0.isFinite && $0 > 0 && $0 < 32_503_680_000 ? Date(timeIntervalSince1970: $0) : nil
        }
        (longName, pax) = (nil, [:])

        // Links, devices, folders and pipes have no contents, whatever size they claim.
        let isEmpty = (UInt8(ascii: "1")...UInt8(ascii: "6")).contains(type)
        let isLink = type == UInt8(ascii: "1") || type == UInt8(ascii: "2")
        let isFolder = type == UInt8(ascii: "5") || !isLink && name.hasSuffix("/")
        guard sink.add(ArchiveEntry(
          path: sink.path(name), isFolder: isFolder, isLink: isLink, size: isFolder || isEmpty ? (isFolder ? nil : 0) : shown,
          modified: modified))
        else { return true }
        let (_, over) = size.addingReportingOverflow(511)
        guard isEmpty || !over, try isEmpty || stream.skip(padded(size)) else {
          sink.summary.isDamaged = true
          return true
        }
      }
    } catch UnpackProblem.damaged {
      if isFirst { throw PeekProblem.damaged }
      sink.summary.isDamaged = true
    } catch UnpackProblem.limit {
      if isFirst { throw PeekProblem.notSupported }
      sink.summary.isCut = true
    }
    return true
  }

  private static func padded(_ size: Int64) -> Int64 { (size + 511) / 512 * 512 }

  private static func body(_ stream: ByteStream, _ size: Int) throws -> [UInt8]? {
    let data = try stream.read(Int(padded(Int64(size))))
    return data.count >= size ? Array(data.prefix(size)) : nil
  }

  /// The checksum counts its own field as spaces. Some old tools added signed bytes.
  private static func isValid(_ header: [UInt8]) -> Bool {
    guard let stored = number(header[148..<156]) else { return false }
    var plain: Int64 = 0, signed: Int64 = 0
    for (index, byte) in header.enumerated() {
      let value = (148..<156).contains(index) ? 0x20 : byte
      plain += Int64(value)
      signed += Int64(Int8(bitPattern: value))
    }
    return stored == plain || stored == signed
  }

  /// Octal digits, or a big-endian number when the top bit is set. Nil if negative or too large.
  static func number(_ field: ArraySlice<UInt8>) -> Int64? {
    guard let first = field.first else { return nil }
    if first & 0x80 != 0 {
      guard first == 0x80 else { return nil }
      var value: Int64 = 0
      for byte in field.dropFirst() {
        guard value <= Int64.max >> 8 else { return nil }
        value = value << 8 | Int64(byte)
      }
      return value
    }
    var value: Int64 = 0
    for byte in field.drop(while: { $0 == 0x20 }) {
      if byte == 0 || byte == 0x20 { break }
      guard (0x30...0x37).contains(byte), value <= Int64.max >> 3 else { return nil }
      value = value << 3 | Int64(byte - 0x30)
    }
    return value
  }

  private static func string(_ bytes: ArraySlice<UInt8>) -> String {
    String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
  }

  /// "length key=value" lines.
  static func records(_ data: [UInt8]) -> [String: String] {
    var records: [String: String] = [:]
    var at = 0
    while at < data.count, records.count < 200 {
      guard let space = data[at...].firstIndex(of: 0x20), space - at < 10,
        let length = Int(String(decoding: data[at..<space], as: UTF8.self)), length > space - at + 1, length <= data.count - at
      else { break }
      let line = data[(space + 1)..<(at + length)]
      if let equals = line.firstIndex(of: 0x3D) {
        records[String(decoding: line[..<equals], as: UTF8.self)] =
          String(decoding: line[(equals + 1)...].prefix { $0 != 0x0A && $0 != 0 }, as: UTF8.self)
      }
      at += length
    }
    return records
  }
}

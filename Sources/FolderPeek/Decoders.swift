import CBzip2
import Compression
import Foundation
import zlib

enum UnpackProblem: Error { case damaged, limit }

/// Turns compressed bytes into plain ones, with the libraries that come with macOS.
protocol Decoder: AnyObject {
  /// Returns how much it took and gave, and whether the data ended there.
  func step(_ input: UnsafeRawBufferPointer, _ output: UnsafeMutableRawBufferPointer) throws -> (used: Int, made: Int, ended: Bool)
  /// Another compressed part can follow straight after, as parallel tools write them.
  func restart() throws
}

final class GzipDecoder: Decoder {
  // zlib remembers where this lives, so it must not move.
  private let state = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)

  init() throws {
    state.initialize(to: z_stream())
    // 16 asks for gzip's own wrapper.
    guard inflateInit2_(state, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw UnpackProblem.damaged }
  }
  deinit {
    inflateEnd(state)
    state.deallocate()
  }

  func step(_ input: UnsafeRawBufferPointer, _ output: UnsafeMutableRawBufferPointer) throws -> (used: Int, made: Int, ended: Bool) {
    state.pointee.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
    state.pointee.avail_in = UInt32(input.count)
    state.pointee.next_out = output.bindMemory(to: UInt8.self).baseAddress
    state.pointee.avail_out = UInt32(output.count)
    let result = inflate(state, Z_NO_FLUSH)
    guard [Z_OK, Z_STREAM_END, Z_BUF_ERROR].contains(result) else { throw UnpackProblem.damaged }
    return (input.count - Int(state.pointee.avail_in), output.count - Int(state.pointee.avail_out), result == Z_STREAM_END)
  }

  func restart() throws { if inflateReset(state) != Z_OK { throw UnpackProblem.damaged } }
}

final class BzipDecoder: Decoder {
  private let state = UnsafeMutablePointer<bz_stream>.allocate(capacity: 1)

  init() throws { try begin() }
  deinit {
    BZ2_bzDecompressEnd(state)
    state.deallocate()
  }

  private func begin() throws {
    state.initialize(to: bz_stream())
    guard BZ2_bzDecompressInit(state, 0, 0) == BZ_OK else { throw UnpackProblem.damaged }
  }

  func step(_ input: UnsafeRawBufferPointer, _ output: UnsafeMutableRawBufferPointer) throws -> (used: Int, made: Int, ended: Bool) {
    state.pointee.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: CChar.self).baseAddress)
    state.pointee.avail_in = UInt32(input.count)
    state.pointee.next_out = output.bindMemory(to: CChar.self).baseAddress
    state.pointee.avail_out = UInt32(output.count)
    let result = BZ2_bzDecompress(state)
    guard result == BZ_OK || result == BZ_STREAM_END else { throw UnpackProblem.damaged }
    return (input.count - Int(state.pointee.avail_in), output.count - Int(state.pointee.avail_out), result == BZ_STREAM_END)
  }

  func restart() throws {
    BZ2_bzDecompressEnd(state)
    try begin()
  }
}

final class XzipDecoder: Decoder {
  private let state = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)

  init() throws {
    guard compression_stream_init(state, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA) == COMPRESSION_STATUS_OK else {
      state.deallocate()
      throw UnpackProblem.damaged
    }
  }
  deinit {
    compression_stream_destroy(state)
    state.deallocate()
  }

  func step(_ input: UnsafeRawBufferPointer, _ output: UnsafeMutableRawBufferPointer) throws -> (used: Int, made: Int, ended: Bool) {
    state.pointee.src_ptr = input.bindMemory(to: UInt8.self).baseAddress!
    state.pointee.src_size = input.count
    state.pointee.dst_ptr = output.bindMemory(to: UInt8.self).baseAddress!
    state.pointee.dst_size = output.count
    let result = compression_stream_process(state, 0)
    guard result != COMPRESSION_STATUS_ERROR else { throw UnpackProblem.damaged }
    return (input.count - state.pointee.src_size, output.count - state.pointee.dst_size, result == COMPRESSION_STATUS_END)
  }

  func restart() throws {
    compression_stream_destroy(state)
    guard compression_stream_init(state, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA) == COMPRESSION_STATUS_OK else {
      throw UnpackProblem.damaged
    }
  }
}

/// A compressed file read as plain bytes, 256 KB at a time. It stops at a limit on size and time,
/// because a few kilobytes can unpack to terabytes.
final class UnpackedStream: ByteStream {
  private let file: ArchiveFile
  private let codec: Decoder
  private let stop: PeekStop
  private let limit: Int64
  private let deadline: DispatchTime
  private let input = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 18, alignment: 16)
  private let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 18, alignment: 16)
  private var offset: Int64 = 0
  private var waiting = 0..<0
  private var ready = 0..<0
  private var made: Int64 = 0
  private var ended = false

  init(_ file: ArchiveFile, _ codec: Decoder, limits: ArchiveLimits, stop: PeekStop) {
    (self.file, self.codec, self.stop, limit) = (file, codec, stop, limits.unpackedBytes)
    deadline = .now() + limits.seconds
  }
  deinit {
    input.deallocate()
    output.deallocate()
  }

  /// False at the end.
  private func fill() throws -> Bool {
    guard ready.isEmpty else { return true }
    while true {
      if stop.isStopped { return false }
      if made > limit || DispatchTime.now() > deadline { throw UnpackProblem.limit }
      if waiting.isEmpty {
        let read = try file.read(into: input, at: offset)
        offset += Int64(read)
        waiting = 0..<read
        if read == 0 {
          // The compressed data should have said it was finished.
          if !ended { throw UnpackProblem.damaged }
          return false
        }
      }
      if ended {
        // Zeros after the end are only padding.
        guard input[waiting.lowerBound] != 0 else { return false }
        try codec.restart()
        ended = false
      }
      let result: (used: Int, made: Int, ended: Bool)
      do { result = try codec.step(UnsafeRawBufferPointer(rebasing: input[waiting]), output) } catch {
        // Anything else tacked on after a complete part is ignored, as gzip does.
        throw UnpackProblem.damaged
      }
      waiting = (waiting.lowerBound + result.used)..<waiting.upperBound
      ended = result.ended
      made += Int64(result.made)
      if result.made > 0 {
        ready = 0..<result.made
        return true
      }
      if result.used == 0 && !ended { throw UnpackProblem.damaged }
    }
  }

  func read(_ count: Int) throws -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(count)
    while bytes.count < count, try fill() {
      let part = ready.prefix(count - bytes.count)
      bytes.append(contentsOf: output[part])
      ready = part.upperBound..<ready.upperBound
    }
    return bytes
  }

  func skip(_ count: Int64) throws -> Bool {
    var left = count
    while left > 0 {
      guard try fill() else { return false }
      let part = Int(min(left, Int64(ready.count)))
      ready = (ready.lowerBound + part)..<ready.upperBound
      left -= Int64(part)
    }
    return true
  }
}

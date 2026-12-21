import AVFoundation
import XCTest

@testable import Sweetmac

final class ConverterTests: XCTestCase {
  @MainActor func testPreservesExistingFiles() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("Recording.mp4")
    try Data([1, 2]).write(to: original)
    let alternate = ConverterModel.destination(for: original, in: root)
    XCTAssertEqual(alternate.lastPathComponent, "Recording (converted).mp4")
    try Data([3]).write(to: alternate)
    XCTAssertEqual(
      ConverterModel.destination(for: original, in: root).lastPathComponent,
      "Recording (converted 2).mp4")
    let model = ConverterModel()
    model.start(original)
    while model.busy { try await Task.sleep(for: .milliseconds(50)) }
    XCTAssertNotNil(model.error)
    XCTAssertEqual(try Data(contentsOf: original), Data([1, 2]))
  }

  @MainActor func testVideoExport() async throws {
    guard let path = ProcessInfo.processInfo.environment["SWEETMAC_TEST_MOV"] else {
      throw XCTSkip("Set SWEETMAC_TEST_MOV to a local video fixture.")
    }
    let input = URL(fileURLWithPath: path)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let model = ConverterModel()
    model.folder = root
    model.start(input)
    // Cancel immediately. Short clips can finish before a fixed timeout expires.
    model.cancel()
    while model.busy { try await Task.sleep(for: .milliseconds(50)) }
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), [])
    let start = Date()
    model.start(input)
    while model.busy { try await Task.sleep(for: .milliseconds(100)) }
    let output = try XCTUnwrap(model.output, model.error ?? "No output")
    XCTAssertEqual(output.pathExtension, "mp4")
    let asset = AVURLAsset(url: output)
    let video = try await asset.loadTracks(withMediaType: .video)
    let track = try XCTUnwrap(video.first)
    let dimensions = try await track.load(.naturalSize)
    let formats = try await track.load(.formatDescriptions)
    XCTAssertEqual(formats.first?.mediaSubType, .h264)
    let original = AVURLAsset(url: input)
    let duration = try await original.load(.duration)
    let result = try await asset.load(.duration)
    XCTAssertEqual(duration.seconds, result.seconds, accuracy: 0.2)
    let hadAudio = try await !original.loadTracks(withMediaType: .audio).isEmpty
    let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
    XCTAssertEqual(hadAudio, hasAudio)
    print(
      "Export benchmark", ConverterModel.bytes(input), ConverterModel.bytes(output), dimensions,
      Date().timeIntervalSince(start))
  }
}

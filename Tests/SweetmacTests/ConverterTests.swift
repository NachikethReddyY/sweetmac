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

extension ConverterTests {
  func testWheelHitTesting() {
    XCTAssertEqual(WheelGeometry.preset(at: CGPoint(x: 158, y: 60)), .full)
    XCTAssertEqual(WheelGeometry.preset(at: CGPoint(x: 246, y: 208)), .small)
    XCTAssertEqual(WheelGeometry.preset(at: CGPoint(x: 70, y: 208)), .compact)
    XCTAssertNil(WheelGeometry.preset(at: CGPoint(x: 158, y: 158)))
    XCTAssertNil(WheelGeometry.preset(at: .zero))
    let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
    XCTAssertTrue(screen.contains(WheelGeometry.frame(near: CGPoint(x: -2, y: 898), in: screen)))
  }
  func testShakeNeedsQuickReversals() {
    var tracker = DragGestureTracker()
    for (index, x) in [0, 10, 40, 82, 80, 87, 40].enumerated() {
      XCTAssertFalse(tracker.moved(to: CGFloat(x), at: 0.05 * Double(index)))
    }
    XCTAssertTrue(tracker.moved(to: 90, at: 0.40))
    XCTAssertFalse(tracker.moved(to: 10, at: 1.5))
  }
}

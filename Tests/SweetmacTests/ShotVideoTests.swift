import AVFoundation
import AppKit
import ImageIO
import SwiftUI
import XCTest

@testable import Sweetmac

final class ShotVideoTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDown() { try? FileManager.default.removeItem(at: folder) }

  // MARK: Rules

  func testOnlyShortcutsAreLabelled() {
    func label(_ flags: NSEvent.ModifierFlags, _ code: UInt16, _ text: String?) -> String? {
      ShotVideoKeys.label(flags, keyCode: code, characters: text)
    }
    XCTAssertNil(label([], 3, "f"))
    XCTAssertNil(label(.shift, 3, "F"))
    XCTAssertNil(label(.option, 14, "´"))
    XCTAssertNil(label([.option, .shift], 14, "é"))
    XCTAssertNil(label([], 36, "\r"))
    XCTAssertNil(label(.command, 200, nil))
    XCTAssertEqual(label(.command, 3, "f"), "⌘F")
    XCTAssertEqual(label([.command, .shift, .option, .control], 40, "k"), "⌃⌥⇧⌘K")
    XCTAssertEqual(label(.command, 36, "\r"), "⌘↩")
    XCTAssertEqual(label([.command, .function], 96, "\u{F708}"), "⌘F5")
  }

  func testSmartZoomsGroupClicksAndStayInside() throws {
    let clicks = [
      ShotVideoClick(time: 0.2, x: 0, y: 0), ShotVideoClick(time: 2, x: 1, y: 1),
      ShotVideoClick(time: 8, x: 0.5, y: 0.5), ShotVideoClick(time: 50, x: 0.5, y: 0.5),
    ]
    let zooms = ShotVideoZoom.smart(clicks, duration: 9)
    XCTAssertEqual(zooms.count, 2)
    XCTAssertEqual(zooms[0].start, 0)
    XCTAssertEqual(zooms[0].focus.count, 2)
    XCTAssertEqual(zooms[1].end, 9)
    let edit = ShotVideoEdit(end: 9, zooms: zooms)
    XCTAssertEqual(edit.viewport(at: 5), CGRect(x: 0, y: 0, width: 1, height: 1))
    var previous = edit.viewport(at: 0)
    for time in stride(from: 0, through: 9, by: 1.0 / 60) {
      let view = edit.viewport(at: time)
      XCTAssertTrue(CGRect(x: 0, y: 0, width: 1.0001, height: 1.0001).contains(view))
      XCTAssertLessThan(abs(view.minX - previous.minX), 0.05, "Jump at \(time)")
      previous = view
    }
    XCTAssertGreaterThan(edit.viewport(at: 2.4).minX, 0.4)
  }

  func testSizesAreEvenAndNeverGrow() {
    XCTAssertEqual(
      ShotVideoSource.fit(CGSize(width: 5120, height: 2881), longest: 3840),
      CGSize(width: 3840, height: 2160))
    XCTAssertEqual(
      ShotVideoSource.fit(CGSize(width: 301, height: 1), longest: 3840),
      CGSize(width: 302, height: 2).applying(.identity))
  }

  // MARK: Movies

  private func pixels(_ width: Int, _ height: Int, _ color: NSColor, dot: CGRect? = nil) throws
    -> CVPixelBuffer
  {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(
      nil, width, height, kCVPixelFormatType_32BGRA,
      [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
    let result = try XCTUnwrap(buffer)
    CVPixelBufferLockBaseAddress(result, [])
    defer { CVPixelBufferUnlockBaseAddress(result, []) }
    let context = try XCTUnwrap(
      CGContext(
        data: CVPixelBufferGetBaseAddress(result), width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(result),
        space: CGColorSpace(name: CGColorSpace.itur_709)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue))
    context.setFillColor(color.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if let dot {
      context.setFillColor(NSColor.white.cgColor)
      context.fill(dot)
    }
    return result
  }

  private func sample(_ buffer: CVPixelBuffer, at time: CMTime) throws -> CMSampleBuffer {
    try CMSampleBuffer(
      imageBuffer: buffer, formatDescription: CMVideoFormatDescription(imageBuffer: buffer),
      sampleTiming: CMSampleTimingInfo(
        duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid))
  }

  private func tone(at time: CMTime) throws -> CMSampleBuffer {
    var format = AudioStreamBasicDescription(
      mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
      mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
      mBitsPerChannel: 16, mReserved: 0)
    let description = try CMAudioFormatDescription(audioStreamBasicDescription: format)
    _ = format.mSampleRate
    format.mReserved = 0
    let samples = (0..<4800).map { Int16(9000 * sin(Double($0) * 0.0576)) }
    let block = try CMBlockBuffer(length: 9600)
    try samples.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
    return try CMSampleBuffer(
      dataBuffer: block, formatDescription: description, numSamples: 4800,
      presentationTimeStamp: time, packetDescriptions: [])
  }

  /// Two seconds of red, a five second pause, then two seconds of blue, with camera and sound.
  private func record() async throws -> URL {
    let url = folder.appendingPathComponent("Recording.mov")
    let writer = try ShotVideoWriter(
      url: url, size: CGSize(width: 640, height: 360), frameRate: 30, systemAudio: false,
      microphone: true, camera: true)
    var clock = CMTime(value: 1000, timescale: 1)
    writer.now = { clock }
    let mirror = Mirror(reflecting: writer)
    func input(_ name: String) throws -> AVAssetWriterInput {
      try XCTUnwrap(
        mirror.children.first { $0.label == name }?.value as? AVAssetWriterInput)
    }
    let camera = try input("camera")
    let microphone = try input("microphone")
    let red = try pixels(640, 360, .red, dot: CGRect(x: 0, y: 350, width: 10, height: 10))
    let blue = try pixels(640, 360, .blue)
    let green = try pixels(640, 480, .green)
    XCTAssertNil(writer.movieTime(at: 1000))
    for tick in 0..<90 {
      if tick == 20 {
        writer.pause()
        XCTAssertNil(writer.movieTime(at: clock.seconds))
        XCTAssertEqual(writer.elapsed, 2, accuracy: 0.001)
      }
      if tick == 70 { writer.resume() }
      // The writer works in real time, so give its encoders a moment.
      try await Task.sleep(for: .milliseconds(8))
      try writer.queue.sync {
        writer.addFrame(tick < 20 ? red : blue, at: clock)
        writer.add(try sample(green, at: clock), to: camera, at: clock)
        writer.add(try tone(at: clock), to: microphone, at: clock)
      }
      clock = clock + CMTime(value: 1, timescale: 10)
    }
    XCTAssertEqual(try XCTUnwrap(writer.movieTime(at: clock.seconds)), 4, accuracy: 0.001)
    clock = clock + CMTime(value: 1, timescale: 1)
    try await writer.finish()
    try ShotVideoTimeline(
      clicks: [ShotVideoClick(time: 1, x: 0.5, y: 0.5)],
      shortcuts: [ShotVideoShortcut(time: 3, label: "⌘F")], corner: .topLeft, smartZooms: false
    ).embed(in: url)
    return url
  }

  private func image(_ source: ShotVideoSource, _ edit: ShotVideoEdit, at time: Double) async throws
    -> NSBitmapImageRep
  {
    let generator = AVAssetImageGenerator(asset: source.composition)
    generator.videoComposition = source.videoComposition(edit, longest: 4096)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let result = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600))
    return NSBitmapImageRep(cgImage: result.image)
  }

  private func check(
    _ image: NSBitmapImageRep, _ x: Int, _ y: Int, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat,
    line: UInt = #line
  ) throws {
    let color = try XCTUnwrap(image.colorAt(x: x, y: y))
    XCTAssertEqual(color.redComponent, r, accuracy: 0.15, "red", line: line)
    XCTAssertEqual(color.greenComponent, g, accuracy: 0.15, "green", line: line)
    XCTAssertEqual(color.blueComponent, b, accuracy: 0.15, "blue", line: line)
  }

  func testRecordingRoundTrip() async throws {
    let url = try await record()
    // Moving the file is what the history does.
    let moved = folder.appendingPathComponent("Moved.mov")
    try FileManager.default.moveItem(at: url, to: moved)
    let source = try await ShotVideoSource.load(moved)
    XCTAssertEqual(source.duration, 5, accuracy: 0.1)
    XCTAssertEqual(source.size, CGSize(width: 640, height: 360))
    XCTAssertNotNil(source.camera)
    XCTAssertTrue(source.hasAudio)
    XCTAssertEqual(source.timeline?.shortcuts.first?.label, "⌘F")

    var edit = source.initialEdit()
    XCTAssertEqual(edit.corner, .topLeft)
    XCTAssertEqual(edit.background, "bloom")
    edit.background = nil
    edit.padding = 0
    edit.corners = 0
    // Camera bubble top left, screen elsewhere.
    let first = try await image(source, edit, at: 0.5)
    try check(first, 18 + 47, 18 + 47, 0, 1, 0)
    try check(first, 600, 300, 1, 0, 0)
    let second = try await image(source, edit, at: 2.5)
    try check(second, 600, 300, 0, 0, 1)
    // The still end is held.
    let end = try await image(source, edit, at: 4.8)
    try check(end, 600, 300, 0, 0, 1)

    // Click ring and shortcut change the frame, and both can be hidden.
    let ring = try await image(source, edit, at: 1.2)
    let shortcut = try await image(source, edit, at: 3.3)
    edit.showsClicks = false
    edit.showsShortcuts = false
    edit.showsCamera = false
    let plain = try await image(source, edit, at: 1.2)
    let noShortcut = try await image(source, edit, at: 3.3)
    XCTAssertGreaterThan(ring.colorAt(x: 320, y: 180 - 5)?.blueComponent ?? 0, 0.4)
    try check(plain, 320, 175, 1, 0, 0)
    XCTAssertLessThan(shortcut.colorAt(x: 301, y: 313)?.blueComponent ?? 1, 0.6)
    try check(noShortcut, 301, 313, 0, 0, 1)

    // The white mark in the top left fills more of the picture when zoomed.
    try check(plain, 14, 14, 1, 0, 0)
    try check(plain, 4, 4, 1, 1, 1)
    edit.zooms = [
      ShotVideoZoom(
        start: 0, end: 3, scale: 2, focus: [ShotVideoClick(time: 0, x: 0, y: 0)])
    ]
    try check(try await image(source, edit, at: 1.2), 14, 14, 1, 1, 1)
  }

  func testExports() async throws {
    let source = try await ShotVideoSource.load(try await record())
    var edit = source.initialEdit()
    edit.padding = 0
    edit.start = 1
    edit.end = 3
    let movie = folder.appendingPathComponent("Out.mp4")
    try Data("old".utf8).write(to: movie)
    try await ShotVideoExport.write(source, edit, as: .mp4, longest: 320, to: movie) { _ in }
    let asset = AVURLAsset(url: movie)
    let length = try await asset.load(.duration).seconds
    XCTAssertEqual(length, 2, accuracy: 0.1)
    let videos = try await asset.loadTracks(withMediaType: .video)
    let sounds = try await asset.loadTracks(withMediaType: .audio)
    XCTAssertEqual(videos.count, 1)
    XCTAssertEqual(sounds.count, 1)
    let size = try await videos[0].load(.naturalSize)
    XCTAssertEqual(size, CGSize(width: 320, height: 180))
    let shared = await ShotVideoTimeline.read(from: asset)
    XCTAssertNil(shared, "Exports must not carry the click and shortcut log")

    edit.muted = true
    let silent = folder.appendingPathComponent("Silent.mp4")
    try await ShotVideoExport.write(source, edit, as: .mp4, longest: 320, to: silent) { _ in }
    let none = try await AVURLAsset(url: silent).loadTracks(withMediaType: .audio)
    XCTAssertTrue(none.isEmpty)

    let gif = folder.appendingPathComponent("Out.gif")
    try await ShotVideoExport.write(source, edit, as: .gif, longest: 320, to: gif, frameRate: 13) {
      _ in
    }
    let file = try XCTUnwrap(CGImageSourceCreateWithURL(gif as CFURL, nil))
    XCTAssertEqual(CGImageSourceGetCount(file), 25)
    edit.start = 0
    edit.end = 61
    do {
      try await ShotVideoExport.write(source, edit, as: .gif, longest: 320, to: gif) { _ in }
      XCTFail("Long GIF should fail")
    } catch {}
    XCTAssertTrue(FileManager.default.fileExists(atPath: gif.path))
  }

  func testRotatedImport() async throws {
    let url = folder.appendingPathComponent("Phone.mov")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 160,
      ])
    // A quarter turn clockwise, as phones store portrait video.
    input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 160, ty: 0)
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input)
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    // White mark in the stored top left, which belongs in the shown top right.
    let frame = try pixels(320, 160, .red, dot: CGRect(x: 0, y: 120, width: 40, height: 40))
    for index in 0..<10 {
      while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
      adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 10))
    }
    input.markAsFinished()
    await writer.finishWriting()
    let copy = try await ShotVideoImport.copy(url)
    defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    let source = try await ShotVideoSource.load(copy)
    XCTAssertNil(source.timeline)
    XCTAssertEqual(source.size, CGSize(width: 160, height: 320))
    let shown = try await image(source, source.initialEdit(), at: 0.5)
    try check(shown, 145, 15, 1, 1, 1)
    try check(shown, 15, 15, 1, 0, 0)
    try check(shown, 145, 300, 1, 0, 0)
  }

  func testEmptyRecordingFails() async throws {
    let writer = try ShotVideoWriter(
      url: folder.appendingPathComponent("Empty.mov"), size: CGSize(width: 64, height: 64),
      frameRate: 30, systemAudio: false, microphone: false, camera: false)
    do {
      try await writer.finish()
      XCTFail("Nothing was captured")
    } catch {}
    writer.cancel()
    XCTAssertFalse(FileManager.default.fileExists(atPath: writer.url.path))
  }

  // MARK: Views

  @MainActor func testSensitiveOptionsStartOff() {
    let options = ShotVideoOptions()
    XCTAssertFalse(options.microphone || options.camera || options.shortcuts)
    XCTAssertFalse(ShotRecorder.shared.isActive)
    ShotRecorder.shared.stop()
    XCTAssertEqual(ShotRecorder.shared.phase, .idle)
  }

  @MainActor func testStudioEditing() async throws {
    _ = NSApplication.shared
    let model = ShotStudioModel(url: try await record())
    await model.load()
    XCTAssertNil(model.problem)
    XCTAssertEqual(model.thumbnails.count, 14)
    model.setStart(99)
    XCTAssertEqual(model.edit.start, model.edit.end - 0.2, accuracy: 0.001)
    model.setStart(-1)
    XCTAssertEqual(model.edit.start, 0)
    model.edit.padding = 0
    model.seek(1)
    model.addZoom()
    model.aim(at: CGPoint(x: 0.25, y: 0.75))
    XCTAssertEqual(model.edit.zooms[0].focus[0].x, 0.25, accuracy: 0.001)
    model.moveZoom(model.edit.zooms[0], by: 100)
    XCTAssertEqual(model.edit.zooms[0].end, model.source?.duration ?? 0, accuracy: 0.001)
    model.removeZoom()
    XCTAssertTrue(model.edit.zooms.isEmpty)
    model.smartZooms()
    XCTAssertEqual(model.edit.zooms.count, 1)
    model.close()
    XCTAssertNil(model.player.currentItem)
    XCTAssertNil(model.source)
    XCTAssertNil(model.poster)
    XCTAssertTrue(model.thumbnails.isEmpty)
    XCTAssertTrue(model.waveform.isEmpty)
  }

  func testCutsAndSpeedMapTime() {
    var edit = ShotVideoEdit(end: 10)
    edit.clips = [
      ShotVideoClip(start: 1, end: 3), ShotVideoClip(start: 5, end: 9, speed: 2),
    ]
    XCTAssertEqual(edit.length, 4)
    XCTAssertEqual(edit.outputTime(2), 1)
    XCTAssertEqual(edit.outputTime(4), 2)
    XCTAssertEqual(edit.outputTime(7), 3)
    XCTAssertEqual(edit.sourceTime(1), 2)
    XCTAssertEqual(edit.sourceTime(3), 7)
    XCTAssertEqual(edit.sourceTime(99), 9)
  }

  func testCursorPathSmoothsButLandsOnClicks() throws {
    var timeline = ShotVideoTimeline()
    for tick in 0..<120 {
      // A shaky line across the picture, then a rest.
      let x = tick < 60 ? Double(tick) / 60 + (tick % 2 == 0 ? 0.02 : -0.02) : 1
      timeline.addCursor(time: Double(tick) / 60, x: x, y: 0.5)
    }
    XCTAssertLessThan(try XCTUnwrap(timeline.cursor).count, 70 * 3, "A rest is stored once")
    let click = ShotVideoClick(time: 0.5, x: 0.52, y: 0.5)
    let raw = ShotVideoCursorPath(timeline.cursor!, clicks: [], smoothing: 0)
    let smooth = ShotVideoCursorPath(timeline.cursor!, clicks: [click], smoothing: 1)
    func shake(_ path: ShotVideoCursorPath) -> Double {
      (2..<20).map { tick -> Double in
        let at = { (n: Int) in path.position(at: Double(n) / 60)!.x }
        return abs(at(tick + 1) - 2 * at(tick) + at(tick - 1))
      }.reduce(0, +)
    }
    XCTAssertLessThan(shake(smooth), shake(raw) / 5)
    XCTAssertEqual(try XCTUnwrap(smooth.position(at: 0.5)).x, 0.52, accuracy: 0.001)
    XCTAssertEqual(try XCTUnwrap(raw.position(at: 1.8)).x, 1, accuracy: 0.001)
  }

  /// Recordings made before the pointer was saved separately must still open.
  func testOldTimelinesStillDecode() throws {
    let old = #"{"clicks":[],"shortcuts":[],"corner":"Top Left","showsClicks":true,"smartZooms":true,"frameRate":30}"#
    let timeline = try JSONDecoder().decode(ShotVideoTimeline.self, from: Data(old.utf8))
    XCTAssertNil(timeline.cursor)
  }

  @MainActor func testSplitDeleteSpeedAndUndo() async throws {
    _ = NSApplication.shared
    let model = ShotStudioModel(url: try await record())
    await model.load()
    let duration = try XCTUnwrap(model.source?.duration)
    XCTAssertFalse(model.waveform.isEmpty)
    model.seek(2)
    model.split()
    XCTAssertEqual(model.edit.clips.count, 2)
    model.setSpeed(2)
    XCTAssertEqual(model.edit.length, 2 + (duration - 2) / 2, accuracy: 0.01)
    model.removeSelection()
    XCTAssertEqual(model.edit.clips.count, 1)
    XCTAssertEqual(model.edit.end, 2, accuracy: 0.01)
    model.undo()
    XCTAssertEqual(model.edit.clips.count, 2)
    XCTAssertEqual(model.edit.clips[1].speed, 2)
    model.undo()
    model.undo()
    XCTAssertEqual(model.edit.clips.count, 1)
    XCTAssertFalse(model.canUndo)
    model.redo()
    XCTAssertEqual(model.edit.clips.count, 2)

    // Playing passes over what was cut out. Muted, so the test is silent.
    model.edit.muted = true
    model.edit.clips = [ShotVideoClip(start: 0, end: 0.5), ShotVideoClip(start: 3, end: 4.5)]
    model.seek(0.2)
    model.togglePlay()
    for _ in 0..<40 where model.time < 3 { try await Task.sleep(for: .milliseconds(100)) }
    XCTAssertGreaterThanOrEqual(model.time, 2.9)
    model.close()
  }

  /// The exported movie must look like the preview at the same moment of the recording.
  func testExportedFrameMatchesPreview() async throws {
    let source = try await ShotVideoSource.load(try await record())
    var edit = source.initialEdit()
    edit.ratio = .square
    edit.clips = [ShotVideoClip(start: 0, end: 1), ShotVideoClip(start: 2, end: 5, speed: 2)]
    edit.zooms = [
      ShotVideoZoom(start: 2.2, end: 4.8, focus: [ShotVideoClick(time: 2.2, x: 0.3, y: 0.3)])
    ]
    let movie = folder.appendingPathComponent("Match.mp4")
    try await ShotVideoExport.write(source, edit, as: .mp4, longest: 640, to: movie) { _ in }
    let asset = AVURLAsset(url: movie)
    let length = try await asset.load(.duration).seconds
    XCTAssertEqual(length, edit.length, accuracy: 0.1)

    let preview = AVAssetImageGenerator(asset: source.composition)
    preview.videoComposition = source.videoComposition(edit, longest: 640)
    let exported = AVAssetImageGenerator(asset: asset)
    for generator in [preview, exported] {
      generator.requestedTimeToleranceBefore = .zero
      generator.requestedTimeToleranceAfter = .zero
    }
    let moment = 3.0
    let a = NSBitmapImageRep(
      cgImage: try await preview.image(at: CMTime(seconds: moment, preferredTimescale: 600)).image)
    let b = NSBitmapImageRep(
      cgImage: try await exported.image(
        at: CMTime(seconds: edit.outputTime(moment), preferredTimescale: 600)
      ).image)
    XCTAssertEqual(a.pixelsWide, b.pixelsWide)
    XCTAssertEqual(a.pixelsHigh, b.pixelsHigh)
    var total = 0.0
    var count = 0.0
    for x in stride(from: 4, to: a.pixelsWide, by: 16) {
      for y in stride(from: 4, to: a.pixelsHigh, by: 16) {
        let one = try XCTUnwrap(a.colorAt(x: x, y: y))
        let two = try XCTUnwrap(b.colorAt(x: x, y: y))
        total += abs(one.redComponent - two.redComponent)
          + abs(one.greenComponent - two.greenComponent)
          + abs(one.blueComponent - two.blueComponent)
        count += 3
      }
    }
    XCTAssertLessThan(total / count, 0.03)
    if let output = ProcessInfo.processInfo.environment["SHOT_VIDEO_RENDER"] {
      for (name, image) in [("frame-preview", a), ("frame-export", b)] {
        try image.representation(using: .png, properties: [:])?.write(
          to: URL(fileURLWithPath: output).appendingPathComponent("\(name).png"))
      }
    }
  }

  /// A synthetic desktop with a pointer path, clicks and a voice, for looking at the editor.
  private func demo() async throws -> URL {
    let url = folder.appendingPathComponent("Recording demo.mov")
    let size = CGSize(width: 1280, height: 800)
    let writer = try ShotVideoWriter(
      url: url, size: size, frameRate: 30, systemAudio: false, microphone: true, camera: false)
    var clock = CMTime(value: 1000, timescale: 1)
    writer.now = { clock }
    let microphone = try XCTUnwrap(
      Mirror(reflecting: writer).children.first { $0.label == "microphone" }?.value
        as? AVAssetWriterInput)
    let frame = try pixels(1280, 800, NSColor(white: 0.93, alpha: 1))
    CVPixelBufferLockBaseAddress(frame, [])
    let context = try XCTUnwrap(
      CGContext(
        data: CVPixelBufferGetBaseAddress(frame), width: 1280, height: 800, bitsPerComponent: 8,
        bytesPerRow: CVPixelBufferGetBytesPerRow(frame),
        space: CGColorSpace(name: CGColorSpace.itur_709)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue))
    for (rect, color) in [
      (CGRect(x: 0, y: 740, width: 1280, height: 60), NSColor.darkGray),
      (CGRect(x: 0, y: 0, width: 260, height: 740), NSColor(white: 0.82, alpha: 1)),
      (CGRect(x: 320, y: 420, width: 420, height: 260), NSColor.systemBlue),
      (CGRect(x: 780, y: 420, width: 420, height: 260), NSColor.systemOrange),
      (CGRect(x: 320, y: 120, width: 880, height: 240), NSColor.white),
    ] {
      context.setFillColor(color.cgColor)
      context.fill(rect)
    }
    CVPixelBufferUnlockBaseAddress(frame, [])
    for tick in 0..<120 {
      try await Task.sleep(for: .milliseconds(6))
      try writer.queue.sync {
        writer.addFrame(frame, at: clock)
        if tick % 3 != 0 { writer.add(try tone(at: clock), to: microphone, at: clock) }
      }
      clock = clock + CMTime(value: 1, timescale: 10)
    }
    try await writer.finish()
    var timeline = ShotVideoTimeline(
      clicks: [
        ShotVideoClick(time: 2, x: 0.41, y: 0.31), ShotVideoClick(time: 8, x: 0.7, y: 0.7),
      ], shortcuts: [ShotVideoShortcut(time: 2, label: "⌘S")])
    timeline.pointWidth = 640
    for tick in 0..<720 {
      let time = Double(tick) / 60
      let amount = ShotVideoZoom.ease(time / 2)
      timeline.addCursor(time: time, x: 0.1 + 0.31 * amount, y: 0.8 - 0.49 * amount)
    }
    try timeline.embed(in: url)
    return url
  }

  @MainActor private func render(_ view: AnyView, _ size: NSSize, _ name: String) async throws {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(
      contentRect: host.frame, styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    host.appearance = window.appearance
    window.contentView = host
    try await Task.sleep(for: .seconds(1))
    host.layoutSubtreeIfNeeded()
    let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: image)
    XCTAssertGreaterThan(image.pixelsWide, 0)
    if let output = ProcessInfo.processInfo.environment["SHOT_VIDEO_RENDER"] {
      try image.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: output).appendingPathComponent("\(name).png"))
    }
    window.close()
  }

  /// Set SHOT_VIDEO_RENDER to a folder to look at the screens.
  @MainActor func testScreensRender() async throws {
    _ = NSApplication.shared
    let model = ShotStudioModel(url: try await demo())
    await model.load()
    XCTAssertNil(model.problem)

    // The player itself draws frames, so the preview isn't only the still shown while loading.
    let item = try XCTUnwrap(model.player.currentItem)
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
    item.add(output)
    model.seek(2.2)
    var drawn = false
    for _ in 0..<60 where !drawn {
      try await Task.sleep(for: .milliseconds(100))
      drawn = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) != nil
    }
    XCTAssertTrue(drawn, "The player never produced a composed frame")
    item.remove(output)

    await model.refreshPoster()
    let size = NSSize(width: 1180, height: 800)
    try await render(AnyView(ShotStudio(model: model)), size, "Studio")
    model.seek(5)
    await model.refreshPoster()
    try await render(AnyView(ShotStudio(model: model, tab: .cursor)), size, "Studio-cursor")
    model.edit.ratio = .wide
    model.edit.background = "dusk"
    await model.refreshPoster()
    try await render(AnyView(ShotStudio(model: model)), size, "Studio-wide")
    model.edit.ratio = .auto
    model.seek(6)
    model.split()
    model.setSpeed(2)
    model.seek(2.6)
    model.selection = model.edit.zooms.first?.id
    await model.refreshPoster()
    try await render(AnyView(ShotStudio(model: model)), NSSize(width: 940, height: 620), "Studio-zoom")
    try await render(
      AnyView(
        ShotVideoExportPanel(model: model) {}.background(Color(nsColor: .windowBackgroundColor))),
      NSSize(width: 300, height: 300), "Export")
    try await render(AnyView(ShotVideoPage { _ in }.background(Color(nsColor: .windowBackgroundColor))),
      NSSize(width: 640, height: 900), "Page")
    try await render(
      AnyView(ShotVideoControls(preview: .recording).padding(12)), NSSize(width: 380, height: 70),
      "Controls")
    try await render(
      AnyView(ShotVideoCountdown(preview: 3).padding(10)), NSSize(width: 200, height: 200),
      "Countdown")
    model.close()
  }
}

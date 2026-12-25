import AVFoundation
import SwiftUI
import XCTest

@testable import Sweetmac

/// Converting audio files, and saving the sound of a video.
final class AudioConverterTests: XCTestCase {
  private var folder = URL(fileURLWithPath: "/")

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appending(path: "audio-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() { try? FileManager.default.removeItem(at: folder) }

  /// A steady tone, a different note in each channel.
  private func tone(
    _ name: String, seconds: Double = 1.5, rate: Double = 44_100, channels: Int = 2, bits: Int = 16
  ) throws -> URL {
    let url = folder.appending(path: name)
    var settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
      AVLinearPCMBitDepthKey: bits, AVLinearPCMIsBigEndianKey: name.hasSuffix("aiff"),
    ]
    if channels > 2 {
      let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A))
      settings[AVChannelLayoutKey] = Data(bytes: layout.layout, count: MemoryLayout<AudioChannelLayout>.size)
    }
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true)
    var left = Int(seconds * rate)
    while left > 0 {
      let count = min(left, 1 << 20)
      let buffer = try XCTUnwrap(
        AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)))
      buffer.frameLength = buffer.frameCapacity
      let samples = try XCTUnwrap(buffer.floatChannelData)[0]
      for i in 0..<count * channels {
        samples[i] = 0.4 * sin(Float(i / channels) * 2 * .pi * Float(220 * (i % channels + 1)) / Float(rate))
      }
      try file.write(from: buffer)
      left -= count
    }
    return url
  }

  /// Two seconds of grey, with a tone if one is given.
  private func video(_ name: String, sound: URL?) async throws -> URL {
    let silent = folder.appending(path: "silent-" + name)
    let writer = try AVAssetWriter(outputURL: silent, fileType: .mov)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    var pixels: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixels)
    for frame in 0..<20 {
      while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
      XCTAssertTrue(adaptor.append(try XCTUnwrap(pixels), withPresentationTime: CMTime(value: Int64(frame), timescale: 10)))
    }
    writer.endSession(atSourceTime: CMTime(value: 2, timescale: 1))
    input.markAsFinished()
    await writer.finishWriting()
    guard let sound else { return silent }
    let film = AVMutableComposition()
    for (url, type) in [(silent, AVMediaType.video), (sound, .audio)] {
      let asset = AVURLAsset(url: url)
      let track = try await asset.loadTracks(withMediaType: type)[0]
      let range = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
      try film.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)?
        .insertTimeRange(range, of: track, at: .zero)
    }
    return try await save(film, as: name, .mov)
  }

  private func save(
    _ asset: AVAsset, as name: String, _ type: AVFileType, preset: String = AVAssetExportPresetPassthrough,
    tags: [AVMetadataItem] = []
  ) async throws -> URL {
    let url = folder.appending(path: name)
    let session = try XCTUnwrap(AVAssetExportSession(asset: asset, presetName: preset))
    session.outputURL = url
    session.outputFileType = type
    if !tags.isEmpty { session.metadata = tags }
    await session.export()
    XCTAssertEqual(session.status, .completed, "\(String(describing: session.error))")
    return url
  }

  @MainActor private func convert(_ model: ConverterModel, _ input: URL) async -> (URL?, String?) {
    await withCheckedContinuation { done in model.start(input) { done.resume(returning: ($0, $1)) } }
  }

  private func description(_ file: AVAudioFile) -> AudioStreamBasicDescription {
    let format = file.fileFormat
    return withExtendedLifetime(format) { format.streamDescription.pointee }
  }

  /// Checks that a file really opens, sounds, and is what it should be.
  private func check(
    _ url: URL, _ kind: AudioFormatID, seconds: Double, rate: Double = 44_100, channels: Int = 2, line: UInt = #line
  ) throws {
    let file = try AVAudioFile(forReading: url)
    let sound = description(file)
    XCTAssertEqual(sound.mFormatID, kind, line: line)
    XCTAssertEqual(sound.mSampleRate, rate, line: line)
    XCTAssertEqual(Int(sound.mChannelsPerFrame), channels, line: line)
    XCTAssertEqual(Double(file.length) / rate, seconds, accuracy: 0.001, line: line)
    let buffer = try XCTUnwrap(
      AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: buffer)
    for channel in 0..<channels {
      let samples = try XCTUnwrap(buffer.floatChannelData)[channel]
      let peak = (0..<Int(buffer.frameLength)).map { abs(samples[$0]) }.max() ?? 0
      XCTAssertEqual(peak, 0.4, accuracy: 0.08, "channel \(channel)", line: line)
    }
  }

  private func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

  private let kinds: [AudioFormat: AudioFormatID] = [
    .m4a: kAudioFormatMPEG4AAC, .alac: kAudioFormatAppleLossless, .wav: kAudioFormatLinearPCM,
    .aiff: kAudioFormatLinearPCM, .flac: kAudioFormatFLAC,
  ]

  @MainActor func testEveryFormatKeepsTheLengthRateAndChannels() async throws {
    let source = try tone("tone.wav")
    let mono = try tone("mono.aiff", rate: 22_050, channels: 1)
    let before = try Data(contentsOf: source)
    let model = ConverterModel()
    for format in AudioFormat.allCases {
      model.audioFormat = format
      let (output, error) = await convert(model, source)
      XCTAssertNil(error)
      let url = try XCTUnwrap(output)
      XCTAssertEqual(url.pathExtension, format.ext)
      XCTAssertEqual(model.progress, 1)
      try check(url, kinds[format]!, seconds: 1.5)
      let (small, _) = await convert(model, mono)
      try check(try XCTUnwrap(small), kinds[format]!, seconds: 1.5, rate: 22_050, channels: 1)
    }
    // The original is left alone and nothing is left behind.
    XCTAssertEqual(try Data(contentsOf: source), before)
    XCTAssertTrue(try names().contains("tone (converted).wav"))
    XCTAssertFalse(try names().contains { $0.hasPrefix(".sweetmac") })
  }

  @MainActor func testLosslessFormatsKeepEverySample() async throws {
    let source = try tone("deep.wav", rate: 96_000, bits: 24)
    let plain = try tone("plain.wav")
    func samples(_ url: URL) throws -> [Float] {
      let file = try AVAudioFile(forReading: url)
      let buffer = try XCTUnwrap(
        AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
      try file.read(into: buffer)
      return Array(UnsafeBufferPointer(start: buffer.floatChannelData![1], count: Int(buffer.frameLength)))
    }
    let model = ConverterModel()
    for format in AudioFormat.allCases where format != .m4a {
      model.audioFormat = format
      for (original, bits) in [(source, 24), (plain, 16)] {
        let output = await convert(model, original).0
        let url = try XCTUnwrap(output)
        XCTAssertTrue(try samples(url) == samples(original), "\(format.rawValue) \(bits)")
        let sound = description(try AVAudioFile(forReading: url))
        if format == .wav || format == .aiff {
          XCTAssertEqual(Int(sound.mBitsPerChannel), bits, format.rawValue)
        } else {
          let flag = bits == 24 ? kAppleLosslessFormatFlag_24BitSourceData : kAppleLosslessFormatFlag_16BitSourceData
          XCTAssertEqual(sound.mFormatFlags, flag, format.rawValue)
        }
      }
    }
    // AAC stops at 48 kHz.
    model.audioFormat = .m4a
    let output = await convert(model, source).0
    try check(try XCTUnwrap(output), kAudioFormatMPEG4AAC, seconds: 1.5, rate: 48_000)
  }

  @MainActor func testSurroundIsKeptOrFoldedToStereo() async throws {
    let source = try tone("surround.wav", rate: 48_000, channels: 6)
    let model = ConverterModel()
    for format in AudioFormat.allCases {
      model.audioFormat = format
      let (output, error) = await convert(model, source)
      XCTAssertNil(error, format.rawValue)
      let sound = try AVAudioFile(forReading: try XCTUnwrap(output)).fileFormat
      XCTAssertEqual(sound.channelCount, format == .m4a ? 2 : 6, format.rawValue)
    }
  }

  @MainActor func testTheSoundOfAVideoIsSaved() async throws {
    let film = try await video("film.mov", sound: try tone("track.wav", seconds: 2))
    let model = ConverterModel()
    model.audioOnly = true
    for format in AudioFormat.allCases {
      model.audioFormat = format
      let (output, error) = await convert(model, film)
      XCTAssertNil(error)
      try check(try XCTUnwrap(output), kinds[format]!, seconds: 2)
    }
    // Without it, a video is still a video.
    model.audioOnly = false
    let output = await convert(model, film).0
    XCTAssertEqual(output?.lastPathComponent, "film.mp4")
  }

  @MainActor func testAVideoWithoutSoundSaysSo() async throws {
    let film = try await video("film.mov", sound: nil)
    let model = ConverterModel()
    model.audioOnly = true
    let (output, error) = await convert(model, film)
    XCTAssertNil(output)
    XCTAssertEqual(error, "This file has no sound to save.")
    XCTAssertEqual(try names(), ["silent-film.mov"])
  }

  @MainActor func testABrokenFileFails() async throws {
    let file = folder.appending(path: "broken.mp3")
    try Data("not a song".utf8).write(to: file)
    let (output, error) = await convert(ConverterModel(), file)
    XCTAssertNil(output)
    XCTAssertNotNil(error)
    XCTAssertEqual(try names(), ["broken.mp3"])
  }

  @MainActor func testCancelLeavesNothingBehind() async throws {
    let source = try tone("long.wav", seconds: 1200)
    let model = ConverterModel()
    model.audioFormat = .m4a
    let ended = expectation(description: "ended")
    model.start(source) { output, error in
      XCTAssertNil(output)
      XCTAssertNil(error)
      ended.fulfill()
    }
    for _ in 0..<2000 where model.progress == 0 { try await Task.sleep(for: .milliseconds(2)) }
    XCTAssertGreaterThan(model.progress, 0)
    XCTAssertLessThan(model.progress, 1)
    model.cancel()
    await fulfillment(of: [ended], timeout: 5)
    XCTAssertFalse(model.busy)
    XCTAssertNil(model.source)
    XCTAssertEqual(try names(), ["long.wav"])
  }

  @MainActor func testTitleAndArtistCarryOver() async throws {
    let tags = [(AVMetadataIdentifier.commonIdentifierTitle, "Tone é"), (.commonIdentifierArtist, "Sam")].map {
      let item = AVMutableMetadataItem()
      item.identifier = $0.0
      item.value = $0.1 as NSString
      item.extendedLanguageTag = "und"
      return item
    }
    let source = try await save(
      AVURLAsset(url: try tone("plain.wav")), as: "tagged.m4a", .m4a, preset: AVAssetExportPresetAppleM4A, tags: tags)
    let model = ConverterModel()
    for format in [AudioFormat.m4a, .alac] {
      model.audioFormat = format
      let output = await convert(model, source).0
      let url = try XCTUnwrap(output)
      try check(url, kinds[format]!, seconds: 1.5)
      var found: [String: String] = [:]
      for item in try await AVURLAsset(url: url).load(.commonMetadata) {
        found[item.commonKey?.rawValue ?? ""] = try await item.load(.stringValue)
      }
      XCTAssertEqual(found["title"], "Tone é")
      XCTAssertEqual(found["artist"], "Sam")
    }
  }

  func testOnlyAudioIsRecognized() {
    for name in ["a.mp3", "a.M4A", "a.wav", "a.aif", "a.flac", "a.caf"] {
      XCTAssertTrue(AudioConverter.recognizes(URL(fileURLWithPath: "/" + name)), name)
      XCTAssertFalse(WatchedFolder.converts(URL(fileURLWithPath: "/" + name), to: .jpg), name)
    }
    for name in ["a.mp4", "a.mov", "a.png", "a.txt", "a"] {
      XCTAssertFalse(AudioConverter.recognizes(URL(fileURLWithPath: "/" + name)), name)
    }
  }

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawConverter`
  @MainActor func testDrawConverter() async throws {
    guard let shots = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw Converter.")
    }
    _ = NSApplication.shared
    func draw(_ model: ConverterModel, _ name: String) async throws {
      // The width of the page in the smallest window.
      let size = CGSize(width: 600, height: 700)
      let host = NSHostingView(rootView: ConverterView(model: model).background(Color(nsColor: .windowBackgroundColor)))
      let window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.orderFrontRegardless()
      try await Task.sleep(for: .seconds(0.6))
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: shots).appending(path: "\(name).png"))
      window.orderOut(nil)
    }
    let model = ConverterModel()
    try await draw(model, "converter")
    model.audioOnly = true
    model.audioFormat = .flac
    _ = await convert(model, try tone("Morning song.wav"))
    try await draw(model, "converter-audio-done")
    _ = await convert(model, try await video("film.mov", sound: nil))
    try await draw(model, "converter-no-sound")
  }
}

import AVFoundation
import UniformTypeIdentifiers

/// What macOS can write by itself. It has no MP3 encoder.
enum AudioFormat: String, CaseIterable, Identifiable {
  case m4a = "M4A"
  case alac = "ALAC"
  case wav = "WAV"
  case aiff = "AIFF"
  case flac = "FLAC"

  var id: Self { self }
  /// ALAC is kept in an M4A file.
  var ext: String { self == .alac ? "m4a" : rawValue.lowercased() }

  /// For a file with the same rate and channels as the sound given.
  func settings(for sound: AVAudioFormat, deep: Bool) -> [String: Any] {
    var settings: [String: Any] = [
      AVSampleRateKey: sound.sampleRate, AVNumberOfChannelsKey: Int(sound.channelCount),
    ]
    if sound.channelCount > 2, let layout = sound.settings[AVChannelLayoutKey] { settings[AVChannelLayoutKey] = layout }
    switch self {
    case .m4a:
      settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
      // Lower rates have lower limits, so those are left to the encoder.
      if sound.sampleRate >= 44_100 { settings[AVEncoderBitRateKey] = 96_000 * Int(sound.channelCount) }
    case .alac, .flac:
      settings[AVFormatIDKey] = self == .alac ? kAudioFormatAppleLossless : kAudioFormatFLAC
      settings[AVEncoderBitDepthHintKey] = deep ? 24 : 16
    case .wav, .aiff:
      settings[AVFormatIDKey] = kAudioFormatLinearPCM
      settings[AVLinearPCMBitDepthKey] = deep ? 24 : 16
      settings[AVLinearPCMIsFloatKey] = false
      settings[AVLinearPCMIsBigEndianKey] = self == .aiff
    }
    return settings
  }
}

enum AudioConverter {
  enum Failure: LocalizedError {
    case noSound, protected, encoding

    var errorDescription: String? {
      switch self {
      case .noSound: return "This file has no sound to save."
      case .protected: return "This file is protected, so it can’t be converted."
      case .encoding: return "Couldn’t save the audio. Try another format or destination."
      }
    }
  }

  /// The rates AAC can hold.
  private static let rates: [Double] = [8000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000]

  static func recognizes(_ url: URL) -> Bool {
    UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) == true
  }

  /// Reads the sound of an audio or video file and writes it in another format.
  static func export(
    _ input: URL, as format: AudioFormat, to temp: URL, progress: @escaping @Sendable (Float) -> Void = { _ in }
  ) async throws {
    let asset = AVURLAsset(url: input, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    guard try await !asset.load(.hasProtectedContent) else { throw Failure.protected }
    // A film can hold several languages, with only one of them on.
    let all = try await asset.loadTracks(withMediaType: .audio)
    var tracks: [AVAssetTrack] = []
    for track in all where try await track.load(.isEnabled) { tracks.append(track) }
    if tracks.isEmpty { tracks = Array(all.prefix(1)) }
    var sources: [AudioStreamBasicDescription] = []
    for track in tracks {
      sources += try await track.load(.formatDescriptions).compactMap { $0.audioStreamBasicDescription }
    }
    guard !sources.isEmpty else { throw Failure.noSound }

    // The FLAC encoder goes by the depth it is given, so 16 bits stay 16.
    let deep = sources.contains(where: isDeep)
    var reading: [String: Any] = [
      AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: deep ? 32 : 16, AVLinearPCMIsFloatKey: deep,
      AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
    ]
    if format == .m4a {
      let rate = sources.map(\.mSampleRate).max() ?? 48_000
      reading[AVSampleRateKey] = rates.first { $0 >= rate } ?? 48_000
      reading[AVNumberOfChannelsKey] = sources.contains { $0.mChannelsPerFrame > 1 } ? 2 : 1
    }
    let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: reading)
    output.alwaysCopiesSampleData = false
    let reader = try AVAssetReader(asset: asset)
    guard reader.canAdd(output) else { throw Failure.encoding }
    reader.add(output)
    let length = try await asset.load(.duration).seconds
    try write(reader, output, as: format, deep: deep, to: temp) { progress(Float($0 / length)) }
    if format.ext == "m4a" { try await tag(temp, like: asset) }
  }

  /// Whether the original holds more than 16 bits a sample.
  private static func isDeep(_ sound: AudioStreamBasicDescription) -> Bool {
    switch sound.mFormatID {
    case kAudioFormatLinearPCM: return sound.mBitsPerChannel > 16
    case kAudioFormatAppleLossless, kAudioFormatFLAC: return sound.mFormatFlags > kAppleLosslessFormatFlag_16BitSourceData
    default: return false
    }
  }

  /// The file is only complete once this returns and lets go of it.
  private static func write(
    _ reader: AVAssetReader, _ output: AVAssetReaderOutput, as format: AudioFormat, deep: Bool, to temp: URL,
    progress: (Double) -> Void
  ) throws {
    guard reader.startReading() else { throw reader.error ?? Failure.encoding }
    defer { reader.cancelReading() }
    var file: AVAudioFile?
    var shown = 0.0
    while try autoreleasepool(invoking: {
      try Task.checkCancellation()
      guard let sample = output.copyNextSampleBuffer() else { return false }
      let count = CMSampleBufferGetNumSamples(sample)
      guard count > 0, let description = CMSampleBufferGetFormatDescription(sample) else { return true }
      do {
        let target = try file ?? AVAudioFile(
          forWriting: temp, settings: format.settings(for: AVAudioFormat(cmAudioFormatDescription: description), deep: deep),
          commonFormat: deep ? .pcmFormatFloat32 : .pcmFormatInt16, interleaved: true)
        file = target
        guard let buffer = AVAudioPCMBuffer(pcmFormat: target.processingFormat, frameCapacity: AVAudioFrameCount(count))
        else { throw Failure.encoding }
        buffer.frameLength = buffer.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
          sample, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList) == noErr
        else { throw Failure.encoding }
        try target.write(from: buffer)
      } catch { throw Failure.encoding }
      let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
      if time - shown >= 0.5 {
        shown = time
        progress(time)
      }
      return true
    }) {}
    if reader.status == .failed { throw reader.error ?? Failure.encoding }
    guard file != nil else { throw Failure.noSound }
  }

  /// Carries over the title, artist, album and cover. macOS can only write these to M4A files.
  private static func tag(_ file: URL, like asset: AVAsset) async throws {
    let kept: [AVMetadataKey: AVMetadataIdentifier] = [
      .commonKeyTitle: .commonIdentifierTitle, .commonKeyArtist: .commonIdentifierArtist,
      .commonKeyAlbumName: .commonIdentifierAlbumName, .commonKeyArtwork: .commonIdentifierArtwork,
    ]
    var tags: [AVMetadataItem] = []
    for item in (try? await asset.load(.commonMetadata)) ?? [] {
      guard let key = item.commonKey, let identifier = kept[key], !tags.contains(where: { $0.identifier == identifier }),
        let value = try? await item.load(.value)
      else { continue }
      let tag = AVMutableMetadataItem()
      tag.identifier = identifier
      tag.value = value
      tag.dataType = item.dataType
      tag.extendedLanguageTag = "und"
      tags.append(tag)
    }
    try Task.checkCancellation()
    guard !tags.isEmpty,
      let session = AVAssetExportSession(asset: AVURLAsset(url: file), presetName: AVAssetExportPresetPassthrough)
    else { return }
    let tagged = file.deletingLastPathComponent().appendingPathComponent("tagged.m4a")
    session.metadata = tags
    session.outputURL = tagged
    session.outputFileType = .m4a
    await session.export()
    try Task.checkCancellation()
    // The sound matters more than its tags.
    guard session.status == .completed else { return }
    _ = try FileManager.default.replaceItemAt(file, withItemAt: tagged)
  }
}

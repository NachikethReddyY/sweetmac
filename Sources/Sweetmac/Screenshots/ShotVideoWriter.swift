import AVFoundation
import ScreenCaptureKit
import VideoToolbox

/// Puts screen, camera and audio samples on one clock and leaves out paused time.
/// All mutable state belongs to `queue`, which also delivers every sample.
final class ShotVideoWriter: NSObject, @unchecked Sendable {
  let queue = DispatchQueue(label: "com.nachikethreddyy.sweetmac.recording", qos: .userInitiated)
  let url: URL
  let size: CGSize
  /// Called once on `queue`.
  var onFailure: ((Error) -> Void)?
  var now: () -> CMTime = { CMClockGetTime(CMClockGetHostTimeClock()) }
  /// AVCapture stamps its samples with its own clock.
  var captureClock: CMClock?

  private let writer: AVAssetWriter
  private let screen: AVAssetWriterInput
  private let pixels: AVAssetWriterInputPixelBufferAdaptor
  private let systemAudio: AVAssetWriterInput?
  private let microphone: AVAssetWriterInput?
  private let camera: AVAssetWriterInput?
  private var start: CMTime?
  private var pausedAt: CMTime?
  private var resumedAt = CMTime.negativeInfinity
  private var paused = CMTime.zero
  private var ends: [ObjectIdentifier: CMTime] = [:]
  private var lastFrame: CVPixelBuffer?
  private var closed = false

  init(
    url: URL, size: CGSize, frameRate: Int, systemAudio: Bool, microphone: Bool, camera: Bool,
    codec: AVVideoCodecType = .h264
  ) throws {
    self.url = url
    self.size = size
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    self.writer = writer
    func add(_ type: AVMediaType, _ settings: [String: Any]) throws -> AVAssetWriterInput {
      let input = AVAssetWriterInput(mediaType: type, outputSettings: settings)
      input.expectsMediaDataInRealTime = true
      guard writer.canAdd(input) else {
        throw ShotVideoError.message("This Mac can’t encode the recording.")
      }
      writer.add(input)
      return input
    }
    func video(_ size: CGSize, _ bitRate: Double, codec: AVVideoCodecType = .h264) -> [String: Any] {
      [
        AVVideoCodecKey: codec, AVVideoWidthKey: Int(size.width),
        AVVideoHeightKey: Int(size.height),
        AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
        AVVideoColorPropertiesKey: [
          AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
          AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
          AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
        AVVideoCompressionPropertiesKey: [
          AVVideoAverageBitRateKey: Int(bitRate),
          // Frequent key frames keep scrubbing quick in the editor.
          AVVideoMaxKeyFrameIntervalDurationKey: 1,
          AVVideoProfileLevelKey: codec == .h264 ? AVVideoProfileLevelH264HighAutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel as String,
        ] as [String: Any],
      ]
    }
    func audio(_ channels: Int) -> [String: Any] {
      [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
        AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 96_000 * channels,
      ]
    }
    screen = try add(
      .video,
      video(
        size, min(60_000_000, max(2_000_000, size.width * size.height * Double(frameRate) * 0.12)),
        codec: codec))
    pixels = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: screen, sourcePixelBufferAttributes: nil)
    self.systemAudio = systemAudio ? try add(.audio, audio(2)) : nil
    self.microphone = microphone ? try add(.audio, audio(1)) : nil
    self.camera = camera ? try add(.video, video(CGSize(width: 720, height: 720), 5_000_000)) : nil
    // Ordinary players show only the screen. The editor draws the camera on top.
    self.camera?.marksOutputTrackAsEnabled = false
    super.init()
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)
  }

  // MARK: Clock

  private func position(_ time: CMTime) -> CMTime? { start.map { time - $0 - paused } }

  /// Converts host time to movie time, or returns nil before the first frame and while paused.
  func movieTime(at seconds: Double) -> Double? {
    queue.sync {
      guard !closed, pausedAt == nil, seconds >= resumedAt.seconds,
        let time = position(CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)),
        time >= .zero
      else { return nil }
      return time.seconds
    }
  }

  var elapsed: Double {
    queue.sync { max(0, position(pausedAt ?? now())?.seconds ?? 0) }
  }

  func pause() {
    queue.sync { if pausedAt == nil { pausedAt = now() } }
  }

  func resume() {
    queue.sync {
      guard let pausedAt else { return }
      resumedAt = now()
      if start != nil { paused = paused + (resumedAt - pausedAt) }
      self.pausedAt = nil
    }
  }

  // MARK: Samples, on `queue`

  func addFrame(_ buffer: CVPixelBuffer, at time: CMTime) {
    guard !closed, pausedAt == nil else { return }
    if start == nil { start = now() }
    lastFrame = buffer
    guard let position = position(time) else { return }
    // The capture can hand over a frame drawn just before the recording or resume moment.
    let earliest = ends[ObjectIdentifier(screen)].map { $0 + CMTime(value: 1, timescale: 600) }
    write(buffer, at: max(position, earliest ?? .zero))
  }

  private func write(_ buffer: CVPixelBuffer, at time: CMTime) {
    guard screen.isReadyForMoreMediaData else { return }
    if pixels.append(buffer, withPresentationTime: time) {
      ends[ObjectIdentifier(screen)] = time
    } else {
      fail()
    }
  }

  func add(_ sample: CMSampleBuffer, to input: AVAssetWriterInput?, at time: CMTime) {
    guard !closed, pausedAt == nil, time >= resumedAt, let input, input.isReadyForMoreMediaData,
      let position = position(time), position >= .zero
    else { return }
    // Drop a buffer that would overlap the one written just before a pause.
    let end = ends[ObjectIdentifier(input)] ?? .zero
    guard position >= end - CMTime(value: 5, timescale: 1000),
      var timings = try? sample.sampleTimingInfos()
    else { return }
    let offset = position - CMSampleBufferGetPresentationTimeStamp(sample)
    for index in timings.indices {
      timings[index].presentationTimeStamp = timings[index].presentationTimeStamp + offset
      timings[index].decodeTimeStamp = .invalid
    }
    guard let copy = try? CMSampleBuffer(copying: sample, withNewTiming: timings) else { return }
    if input.append(copy) {
      let duration = CMSampleBufferGetDuration(sample)
      ends[ObjectIdentifier(input)] = duration.isNumeric ? position + duration : position
    } else {
      fail()
    }
  }

  private func fail() {
    guard !closed else { return }
    closed = true
    onFailure?(writer.error ?? CocoaError(.fileWriteUnknown))
  }

  // MARK: Ending

  func finish() async throws {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, Error>) in
      queue.async { [self] in
        guard !closed, writer.status == .writing, let lastFrame,
          let end = position(pausedAt ?? now()), ends[ObjectIdentifier(screen)] != nil
        else {
          let error =
            writer.error ?? ShotVideoError.message("Nothing was captured. Try recording again.")
          closed = true
          writer.cancelWriting()
          continuation.resume(throwing: error)
          return
        }
        // A still screen sends no frames, so hold the last one until the end.
        let last = ends[ObjectIdentifier(screen)] ?? .zero
        let tick = CMTime(value: 1, timescale: 60)
        let final = max(end, last + tick)
        write(lastFrame, at: final)
        guard !closed else {
          continuation.resume(throwing: writer.error ?? CocoaError(.fileWriteUnknown))
          return
        }
        closed = true
        writer.endSession(atSourceTime: final + tick)
        for input in writer.inputs { input.markAsFinished() }
        writer.finishWriting { [writer] in
          if writer.status == .completed {
            continuation.resume()
          } else {
            continuation.resume(throwing: writer.error ?? CocoaError(.fileWriteUnknown))
          }
        }
      }
    }
  }

  func cancel() {
    queue.sync {
      closed = true
      if writer.status == .writing { writer.cancelWriting() }
      try? FileManager.default.removeItem(at: url)
    }
  }
}

extension ShotVideoWriter: SCStreamOutput {
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard sample.isValid else { return }
    let time = CMSampleBufferGetPresentationTimeStamp(sample)
    switch type {
    case .screen:
      guard let buffer = sample.imageBuffer,
        let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
          as? [[SCStreamFrameInfo: Any]],
        let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue
      else { return }
      addFrame(buffer, at: time)
    case .audio: add(sample, to: systemAudio, at: time)
    default: break
    }
  }
}

extension ShotVideoWriter: AVCaptureVideoDataOutputSampleBufferDelegate,
  AVCaptureAudioDataOutputSampleBufferDelegate
{
  func captureOutput(
    _ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection
  ) {
    var time = CMSampleBufferGetPresentationTimeStamp(sample)
    if let captureClock {
      time = CMSyncConvertTime(time, from: captureClock, to: CMClockGetHostTimeClock())
    }
    add(sample, to: output is AVCaptureAudioDataOutput ? microphone : camera, at: time)
  }
}

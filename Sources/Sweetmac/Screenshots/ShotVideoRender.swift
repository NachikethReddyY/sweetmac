import AVFoundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers

// MARK: - Source

/// Overlay pictures drawn once, then only moved and faded for each frame.
final class ShotVideoArtwork: @unchecked Sendable {
  let ring: CIImage
  let labels: [String: CIImage]

  init(labels names: Set<String>) {
    ring = Self.draw(CGSize(width: 256, height: 256)) { bounds in
      NSColor(srgbRed: 0.45, green: 0.68, blue: 1, alpha: 0.9).setStroke()
      let outer = NSBezierPath(ovalIn: bounds.insetBy(dx: 10, dy: 10))
      outer.lineWidth = 10
      outer.stroke()
      NSColor(srgbRed: 0.1, green: 0.42, blue: 1, alpha: 1).setStroke()
      let inner = NSBezierPath(ovalIn: bounds.insetBy(dx: 90, dy: 90))
      inner.lineWidth = 18
      inner.stroke()
    }
    var labels: [String: CIImage] = [:]
    for name in names {
      let text = NSAttributedString(
        string: name,
        attributes: [
          .font: NSFont.systemFont(ofSize: 80, weight: .semibold), .foregroundColor: NSColor.white,
        ])
      let size = text.size()
      labels[name] = Self.draw(CGSize(width: ceil(max(size.width + 80, 150)), height: 150)) {
        NSColor(srgbRed: 0.16, green: 0.19, blue: 0.27, alpha: 0.82).setFill()
        NSBezierPath(roundedRect: $0, xRadius: 40, yRadius: 40).fill()
        text.draw(at: CGPoint(x: $0.midX - size.width / 2, y: $0.midY - size.height / 2))
      }
    }
    self.labels = labels
  }

  private static func draw(_ size: CGSize, _ body: (CGRect) -> Void) -> CIImage {
    guard
      let context = CGContext(
        data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return .empty() }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    body(CGRect(origin: .zero, size: size))
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage().map { CIImage(cgImage: $0) } ?? .empty()
  }
}

struct ShotVideoSource {
  let composition: AVMutableComposition
  let screen: CMPersistentTrackID
  let camera: CMPersistentTrackID?
  let transform: CGAffineTransform
  let size: CGSize
  let duration: Double
  let frameRate: Int
  let hasAudio: Bool
  /// Nil for movies that Sweetmac didn't record.
  let timeline: ShotVideoTimeline?
  let artwork: ShotVideoArtwork

  static func load(_ url: URL) async throws -> ShotVideoSource {
    let asset = AVURLAsset(url: url)
    let timeline = await ShotVideoTimeline.read(from: asset)
    var screen: AVAssetTrack?
    var camera: AVAssetTrack?
    for track in try await asset.loadTracks(withMediaType: .video) {
      if try await track.load(.isEnabled) {
        screen = screen ?? track
      } else if timeline != nil {
        camera = camera ?? track
      }
    }
    guard let screen else { throw ShotVideoError.message("This file has no video macOS can open.") }
    let composition = AVMutableComposition()
    let (range, natural, transform, rate) = try await screen.load(
      .timeRange, .naturalSize, .preferredTransform, .nominalFrameRate)
    let full = CMTimeRange(start: .zero, end: range.end)
    guard range.duration.seconds > 0, natural.width > 0, natural.height > 0,
      let picture = composition.addMutableTrack(
        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw ShotVideoError.message("This video is empty.") }
    try picture.insertTimeRange(range, of: screen, at: range.start)
    var cameraID: CMPersistentTrackID?
    if let camera,
      let track = composition.addMutableTrack(
        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
    {
      let part = try await camera.load(.timeRange).intersection(full)
      if part.duration > .zero {
        try track.insertTimeRange(part, of: camera, at: part.start)
        cameraID = track.trackID
      } else {
        composition.removeTrack(track)
      }
    }
    var hasAudio = false
    for audio in try await asset.loadTracks(withMediaType: .audio) {
      let part = try await audio.load(.timeRange).intersection(full)
      guard part.duration > .zero,
        let track = composition.addMutableTrack(
          withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { continue }
      try track.insertTimeRange(part, of: audio, at: part.start)
      hasAudio = true
    }
    let shown = CGRect(origin: .zero, size: natural).applying(transform)
    return ShotVideoSource(
      composition: composition, screen: picture.trackID, camera: cameraID, transform: transform,
      size: CGSize(width: abs(shown.width), height: abs(shown.height)),
      duration: range.end.seconds,
      frameRate: timeline?.frameRate ?? (rate > 45 ? 60 : 30), hasAudio: hasAudio,
      timeline: timeline,
      artwork: ShotVideoArtwork(labels: Set(timeline?.shortcuts.map(\.label) ?? [])))
  }

  func initialEdit() -> ShotVideoEdit {
    var edit = ShotVideoEdit(end: duration)
    if let timeline {
      edit.corner = timeline.corner
      edit.showsClicks = timeline.showsClicks
      if timeline.smartZooms { edit.zooms = ShotVideoZoom.smart(timeline.clicks, duration: duration) }
    }
    return edit
  }

  /// Fits within the limit without enlarging. Video encoders need even sides.
  func fitted(longest: CGFloat) -> CGSize {
    Self.fit(size, longest: longest)
  }

  static func fit(_ size: CGSize, longest: CGFloat) -> CGSize {
    let scale = min(1, longest / max(size.width, size.height))
    func even(_ side: CGFloat) -> CGFloat { max(2, (side * scale / 2).rounded() * 2) }
    return CGSize(width: even(size.width), height: even(size.height))
  }

  func videoComposition(_ edit: ShotVideoEdit, longest: CGFloat) -> AVMutableVideoComposition {
    let result = AVMutableVideoComposition()
    result.customVideoCompositorClass = ShotVideoCompositor.self
    result.renderSize = fitted(longest: longest)
    result.frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate))
    result.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    result.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    result.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
    result.instructions = [ShotVideoInstruction(source: self, edit: edit)]
    return result
  }
}

// MARK: - Compositor

final class ShotVideoInstruction: NSObject, AVVideoCompositionInstructionProtocol,
  @unchecked Sendable
{
  let timeRange: CMTimeRange
  let enablePostProcessing = false
  let containsTweening = true
  let requiredSourceTrackIDs: [NSValue]?
  let passthroughTrackID = kCMPersistentTrackID_Invalid
  let source: ShotVideoSource
  let edit: ShotVideoEdit

  init(source: ShotVideoSource, edit: ShotVideoEdit) {
    self.source = source
    self.edit = edit
    timeRange = CMTimeRange(start: .zero, duration: source.composition.duration)
    var tracks = [source.screen]
    if edit.showsCamera, let camera = source.camera { tracks.append(camera) }
    requiredSourceTrackIDs = tracks.map { NSNumber(value: $0) }
  }

  func render(screen: CIImage, camera: CIImage?, time: Double, size: CGSize) -> CIImage {
    let bounds = CGRect(origin: .zero, size: size)
    let view = edit.viewport(at: time)
    let zoom = 1 / view.width
    let base = min(size.width, size.height)

    // Track transforms use a top left origin and Core Image a bottom left one.
    var picture = screen
    if !source.transform.isIdentity {
      let flip = CGAffineTransform(scaleX: 1, y: -1)
      picture = picture.transformed(by: flip.concatenating(source.transform).concatenating(flip))
    }
    let extent = picture.extent
    picture = picture.transformed(
      by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        .concatenating(
          CGAffineTransform(
            scaleX: size.width / extent.width * zoom, y: size.height / extent.height * zoom))
        .concatenating(
          CGAffineTransform(
            translationX: -view.minX * size.width * zoom,
            y: -(1 - view.maxY) * size.height * zoom)),
      highQualityDownsample: true
    ).cropped(to: bounds).composited(over: CIImage(color: .black).cropped(to: bounds))

    if edit.showsClicks {
      for click in source.timeline?.clicks ?? [] where (0..<0.6).contains(time - click.time) {
        let progress = (time - click.time) / 0.6
        let radius = base * 0.045 * zoom * (0.55 + 0.45 * ShotVideoZoom.ease(progress * 2))
        picture = place(
          source.artwork.ring,
          center: CGPoint(
            x: (click.x - view.minX) * zoom * size.width,
            y: (1 - (click.y - view.minY) * zoom) * size.height),
          height: radius * 2, opacity: 1 - ShotVideoZoom.ease(progress * 2 - 1)
        ).composited(over: picture)
      }
    }
    if edit.showsCamera, let camera {
      picture = bubble(camera, in: size, base: base).composited(over: picture)
    }
    if edit.showsShortcuts,
      let shortcut = source.timeline?.shortcuts.last(where: { (0..<1.4).contains(time - $0.time) }),
      let label = source.artwork.labels[shortcut.label]
    {
      let age = time - shortcut.time
      picture = place(
        label, center: CGPoint(x: size.width / 2, y: base * 0.13), height: base * 0.1,
        opacity: min(1, (1.4 - age) / 0.25)
      ).composited(over: picture)
    }
    return picture.cropped(to: bounds)
  }

  private func place(_ image: CIImage, center: CGPoint, height: CGFloat, opacity: Double)
    -> CIImage
  {
    let scale = height / image.extent.height
    return image.transformed(
      by: CGAffineTransform(scaleX: scale, y: scale).concatenating(
        CGAffineTransform(
          translationX: center.x - image.extent.width * scale / 2, y: center.y - height / 2)),
      highQualityDownsample: true
    ).applyingFilter(
      "CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: opacity)])
  }

  private func bubble(_ camera: CIImage, in size: CGSize, base: CGFloat) -> CIImage {
    let radius = base * edit.cameraSize / 2
    let margin = base * 0.05 + radius
    let center = CGPoint(
      x: edit.corner.isLeft ? margin : size.width - margin,
      y: edit.corner.isTop ? size.height - margin : margin)
    let border = max(1, base * 0.004)
    let extent = camera.extent
    let scale = radius * 2 / min(extent.width, extent.height)
    let face = camera.transformed(
      by: CGAffineTransform(translationX: -extent.midX, y: -extent.midY)
        .concatenating(CGAffineTransform(scaleX: edit.mirrorsCamera ? -scale : scale, y: scale))
        .concatenating(CGAffineTransform(translationX: center.x, y: center.y)),
      highQualityDownsample: true)
    let blend = CIFilter.blendWithAlphaMask()
    blend.inputImage = face
    blend.backgroundImage = CIImage.empty()
    blend.maskImage = disc(center, radius)
    return (blend.outputImage ?? face).composited(over: disc(center, radius + border))
  }

  private func disc(_ center: CGPoint, _ radius: CGFloat) -> CIImage {
    let gradient = CIFilter.radialGradient()
    gradient.center = center
    gradient.radius0 = Float(radius - 1)
    gradient.radius1 = Float(radius)
    gradient.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
    gradient.color1 = CIColor(red: 1, green: 1, blue: 1, alpha: 0)
    let bounds = CGRect(
      x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    return gradient.outputImage?.cropped(to: bounds) ?? .empty()
  }
}

final class ShotVideoCompositor: NSObject, AVVideoCompositing {
  private static let context = CIContext(options: [.cacheIntermediates: false])
  private static let space = CGColorSpace(name: CGColorSpace.itur_709)!
  let sourcePixelBufferAttributes: [String: any Sendable]? = [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferMetalCompatibilityKey as String: true,
  ]
  let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferMetalCompatibilityKey as String: true,
  ]

  func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

  func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
    autoreleasepool {
      guard let instruction = request.videoCompositionInstruction as? ShotVideoInstruction,
        let buffer = request.renderContext.newPixelBuffer()
      else {
        request.finish(with: ShotVideoError.message("Couldn’t draw a video frame."))
        return
      }
      let size = CGSize(
        width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
      let bounds = CGRect(origin: .zero, size: size)
      func image(_ track: CMPersistentTrackID?) -> CIImage? {
        track.flatMap { request.sourceFrame(byTrackID: $0) }.map {
          CIImage(cvPixelBuffer: $0, options: [.colorSpace: Self.space])
        }
      }
      let screen =
        image(instruction.source.screen) ?? CIImage(color: .black).cropped(to: bounds)
      let camera = instruction.edit.showsCamera ? image(instruction.source.camera) : nil
      Self.context.render(
        instruction.render(
          screen: screen, camera: camera, time: request.compositionTime.seconds, size: size),
        to: buffer, bounds: bounds, colorSpace: Self.space)
      request.finish(withComposedVideoFrame: buffer)
    }
  }
}

// MARK: - Export

enum ShotVideoFormat: String, CaseIterable, Identifiable {
  case mp4 = "MP4"
  case gif = "GIF"
  var id: Self { self }
  var type: UTType { self == .mp4 ? .mpeg4Movie : .gif }
}

enum ShotVideoExport {
  static let longestGIF = 60.0

  /// Writes beside the destination first, so a failed or cancelled export leaves nothing behind.
  static func write(
    _ source: ShotVideoSource, _ edit: ShotVideoEdit, as format: ShotVideoFormat, longest: CGFloat,
    to destination: URL, progress: @escaping @MainActor (Double) -> Void
  ) async throws {
    let files = FileManager.default
    let folder = try files.url(
      for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true
    )
    defer { try? files.removeItem(at: folder) }
    let temp = folder.appendingPathComponent("Export." + format.rawValue.lowercased())
    switch format {
    case .mp4: try await mp4(source, edit, longest: longest, to: temp, progress: progress)
    case .gif: try await gif(source, edit, longest: longest, to: temp, progress: progress)
    }
    try Task.checkCancellation()
    if files.fileExists(atPath: destination.path) {
      _ = try files.replaceItemAt(destination, withItemAt: temp)
    } else {
      try files.moveItem(at: temp, to: destination)
    }
  }

  private static func mp4(
    _ source: ShotVideoSource, _ edit: ShotVideoEdit, longest: CGFloat, to url: URL,
    progress: @escaping @MainActor (Double) -> Void
  ) async throws {
    guard let asset = source.composition.mutableCopy() as? AVMutableComposition else {
      throw CocoaError(.fileWriteUnknown)
    }
    if edit.muted {
      for track in asset.tracks where track.mediaType == .audio { asset.removeTrack(track) }
    }
    guard
      let session = AVAssetExportSession(
        asset: asset, presetName: AVAssetExportPresetHighestQuality)
    else { throw ShotVideoError.message("This video can’t be exported on this Mac.") }
    session.outputURL = url
    session.outputFileType = .mp4
    session.shouldOptimizeForNetworkUse = true
    session.videoComposition = source.videoComposition(edit, longest: longest)
    session.timeRange = CMTimeRange(
      start: CMTime(seconds: edit.start, preferredTimescale: 600),
      end: CMTime(seconds: edit.end, preferredTimescale: 600))
    let monitor = Task {
      while !Task.isCancelled {
        await progress(Double(session.progress))
        try? await Task.sleep(for: .milliseconds(150))
      }
    }
    defer { monitor.cancel() }
    await withTaskCancellationHandler {
      await session.export()
    } onCancel: {
      session.cancelExport()
    }
    try Task.checkCancellation()
    guard session.status == .completed else {
      throw session.error ?? ShotVideoError.message("Export failed. Try another location.")
    }
  }

  private static func gif(
    _ source: ShotVideoSource, _ edit: ShotVideoEdit, longest: CGFloat, to url: URL,
    progress: @escaping @MainActor (Double) -> Void
  ) async throws {
    let length = edit.end - edit.start
    guard length <= longestGIF else {
      throw ShotVideoError.message("Trim the video to one minute or less to export a GIF.")
    }
    // GIF delays are whole hundredths of a second. Frames stay in memory until the file is written.
    let delay = length > 15 ? 0.1 : 0.08
    let count = max(1, Int(length / delay))
    let generator = AVAssetImageGenerator(asset: source.composition)
    generator.videoComposition = source.videoComposition(
      edit, longest: min(longest, length > 15 ? 640 : 800))
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    guard
      let file = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.gif.identifier as CFString, count, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationSetProperties(
      file,
      [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    let frame =
      [
        kCGImagePropertyGIFDictionary: [
          kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay,
        ]
      ] as CFDictionary
    let times = (0..<count).map {
      CMTime(seconds: edit.start + Double($0) * delay, preferredTimescale: 600)
    }
    var done = 0
    for await result in generator.images(for: times) {
      try Task.checkCancellation()
      CGImageDestinationAddImage(file, try result.image, frame)
      done += 1
      await progress(Double(done) / Double(count))
    }
    guard done == count, CGImageDestinationFinalize(file) else {
      try Task.checkCancellation()
      throw CocoaError(.fileWriteUnknown)
    }
  }
}

import AVFoundation
import SwiftUI

/// The state of one editing window. Times are in the recording's own clock, which keeps zooms,
/// clicks and the pointer attached to their moments however the video is cut.
@MainActor final class ShotStudioModel: ObservableObject {
  let url: URL
  let player = AVPlayer()
  @Published private(set) var source: ShotVideoSource?
  @Published private(set) var problem: String?
  @Published private(set) var time = 0.0
  @Published private(set) var playing = false
  @Published private(set) var thumbnails: [NSImage] = []
  /// Loudness from 0 to 1, evenly spread over the recording. Empty without sound.
  @Published private(set) var waveform: [Float] = []
  /// The first frame, shown until the player has drawn one.
  @Published private(set) var poster: NSImage?
  @Published private(set) var progress: Double?
  @Published private(set) var exported: URL?
  @Published var exportProblem: String?
  /// The selected zoom. A zoom and a clip are never both selected.
  @Published var selection: ShotVideoZoom.ID? { didSet { if selection != nil { clipSelection = nil } } }
  @Published var clipSelection: ShotVideoClip.ID? {
    didSet { if clipSelection != nil { selection = nil } }
  }
  @Published var edit = ShotVideoEdit(end: 0) {
    didSet {
      guard edit != oldValue else { return }
      remember(oldValue)
      apply(oldValue)
    }
  }
  @Published private(set) var canUndo = false
  @Published private(set) var canRedo = false
  private var undos: [ShotVideoEdit] = []
  private var redos: [ShotVideoEdit] = []
  private var changed = Date.distantPast
  private var restoring = false
  private var observer: Any?
  private var job: Task<Void, Never>?
  private var closed = false

  init(url: URL) { self.url = url }

  func load() async {
    guard !closed, source == nil, problem == nil else { return }
    do {
      let source = try await ShotVideoSource.load(url)
      guard !closed, self.source == nil, !Task.isCancelled else { return }
      let item = AVPlayerItem(asset: source.composition)
      item.audioTimePitchAlgorithm = .spectral
      self.source = source
      player.actionAtItemEnd = .pause
      player.replaceCurrentItem(with: item)
      restoring = true
      edit = source.initialEdit()
      restoring = false
      observer = player.addPeriodicTimeObserver(
        forInterval: CMTime(value: 1, timescale: 60), queue: .main
      ) { [weak self] time in
        MainActor.assumeIsolated { self?.tick(time) }
      }
      await refreshPoster()
      await loadThumbnails(source)
      if source.hasAudio, !Task.isCancelled {
        let peaks = await Self.peaks(source.composition, count: 600)
        if !closed, !Task.isCancelled { waveform = peaks }
      }
    } catch { problem = error.localizedDescription }
  }

  /// Export continues after the window closes.
  func close() {
    guard !closed else { return }
    closed = true
    player.pause()
    if let observer {
      player.removeTimeObserver(observer)
      self.observer = nil
    }
    player.replaceCurrentItem(with: nil)
    playing = false
    poster = nil
    thumbnails.removeAll()
    waveform.removeAll()
    source = nil
    ShotVideoCompositor.clearCaches()
  }

  deinit {
    if let observer { player.removeTimeObserver(observer) }
  }

  private func apply(_ old: ShotVideoEdit) {
    guard let source, let item = player.currentItem else { return }
    var before = old
    // Cutting, speed and muting don't change how a frame looks.
    before.clips = edit.clips
    before.muted = edit.muted
    if before != edit || item.videoComposition == nil {
      item.videoComposition = source.videoComposition(edit, longest: 1600)
    }
    item.forwardPlaybackEndTime = CMTime(seconds: edit.end, preferredTimescale: 600)
    player.isMuted = edit.muted
  }

  private func tick(_ now: CMTime) {
    if now.isNumeric { time = now.seconds }
    if player.rate != 0 {
      // Skip what was cut out and follow each clip's speed.
      if let clip = edit.clips.first(where: { time < $0.end - 0.001 }) {
        if time < clip.start - 0.05 { seek(clip.start) }
        if player.rate != Float(clip.speed) { player.rate = Float(clip.speed) }
      } else {
        player.pause()
      }
    }
    playing = player.rate != 0
  }

  func refreshPoster() async {
    guard let source else { return }
    let generator = AVAssetImageGenerator(asset: source.composition)
    generator.videoComposition = source.videoComposition(edit, longest: 1600)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    if let image = try? await generator.image(
      at: CMTime(seconds: time, preferredTimescale: 600)).image,
      !Task.isCancelled, self.source != nil
    {
      poster = NSImage(cgImage: image, size: .zero)
    }
  }

  private func loadThumbnails(_ source: ShotVideoSource) async {
    guard !Task.isCancelled, self.source != nil else { return }
    let generator = AVAssetImageGenerator(asset: source.composition)
    var plain = ShotVideoEdit(end: source.duration)
    plain.showsCamera = false
    plain.showsClicks = false
    plain.showsShortcuts = false
    plain.showsCursor = false
    generator.videoComposition = source.videoComposition(plain, longest: 240)
    generator.requestedTimeToleranceBefore = .positiveInfinity
    generator.requestedTimeToleranceAfter = .positiveInfinity
    let times = (0..<14).map {
      CMTime(seconds: source.duration * (Double($0) + 0.5) / 14, preferredTimescale: 600)
    }
    for await result in generator.images(for: times) {
      if Task.isCancelled || self.source == nil { break }
      if let image = try? result.image { thumbnails.append(NSImage(cgImage: image, size: .zero)) }
    }
  }

  nonisolated private static func peaks(_ asset: AVAsset, count: Int) async -> [Float] {
    guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
      let duration = try? await asset.load(.duration).seconds, duration > 0,
      let reader = try? AVAssetReader(asset: asset)
    else { return [] }
    let rate = 8000.0
    let output = AVAssetReaderAudioMixOutput(
      audioTracks: tracks,
      audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
      ])
    reader.add(output)
    guard reader.startReading() else { return [] }
    var peaks = [Float](repeating: 0, count: count)
    let total = duration * rate
    while let buffer = output.copyNextSampleBuffer(), let block = buffer.dataBuffer {
      guard let data = try? block.dataBytes() else { continue }
      // The reader leaves silences out, so each buffer says where it belongs.
      var position = Int(max(0, buffer.presentationTimeStamp.seconds) * rate)
      data.withUnsafeBytes { raw in
        for sample in raw.bindMemory(to: Int16.self) {
          let bucket = min(count - 1, Int(Double(position) / total * Double(count)))
          peaks[bucket] = max(peaks[bucket], Float(sample.magnitude) / 32768)
          position += 1
        }
      }
    }
    let loudest = max(peaks.max() ?? 0, 0.05)
    return peaks.map { $0 / loudest }
  }

  // MARK: Playback

  func seek(_ seconds: Double) {
    guard let source else { return }
    let last = max(0, source.duration - 1 / Double(source.frameRate))
    time = min(last, max(0, seconds))
    player.seek(
      to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero,
      toleranceAfter: .zero)
  }

  /// Moves through the finished video, passing over cuts.
  func step(_ seconds: Double) {
    seek(edit.sourceTime(edit.outputTime(time) + seconds))
  }

  func togglePlay() {
    if player.rate != 0 {
      player.pause()
    } else {
      if time < edit.start || time >= edit.end - 0.05 { seek(edit.start) }
      player.rate = Float(edit.clips.first { time < $0.end }?.speed ?? 1)
    }
    playing = player.rate != 0
  }

  // MARK: Undo

  /// Changes that follow one another closely, as while dragging, are undone together.
  private func remember(_ old: ShotVideoEdit) {
    guard !restoring else { return }
    let now = Date()
    if now.timeIntervalSince(changed) > 0.5 {
      undos.append(old)
      if undos.count > 100 { undos.removeFirst() }
      redos = []
      canUndo = true
      canRedo = false
    }
    changed = now
  }

  /// Makes a change that is always one undo step of its own.
  private func commit(_ change: () -> Void) {
    changed = .distantPast
    change()
    changed = .distantPast
  }

  /// Marks the start of a drag.
  func checkpoint() { changed = .distantPast }

  func undo() {
    guard let previous = undos.popLast() else { return }
    redos.append(edit)
    restore(previous)
  }

  func redo() {
    guard let next = redos.popLast() else { return }
    undos.append(edit)
    restore(next)
  }

  private func restore(_ value: ShotVideoEdit) {
    restoring = true
    edit = value
    restoring = false
    changed = .distantPast
    canUndo = !undos.isEmpty
    canRedo = !redos.isEmpty
  }

  // MARK: Clips

  func setStart(_ value: Double) {
    let value = min(edit.end - ShotVideoClip.shortest, max(0, value))
    var clips = edit.clips
    while clips.count > 1, clips[0].end - ShotVideoClip.shortest < value { clips.removeFirst() }
    clips[0].start = min(value, clips[0].end - ShotVideoClip.shortest)
    edit.clips = clips
  }

  func setEnd(_ value: Double) {
    let value = max(edit.start + ShotVideoClip.shortest, min(source?.duration ?? 0, value))
    var clips = edit.clips
    while clips.count > 1, clips[clips.count - 1].start + ShotVideoClip.shortest > value {
      clips.removeLast()
    }
    clips[clips.count - 1].end = max(value, clips[clips.count - 1].start + ShotVideoClip.shortest)
    edit.clips = clips
  }

  /// Drags one edge of a clip, never past its neighbours.
  func trim(_ id: ShotVideoClip.ID, start: Double? = nil, end: Double? = nil) {
    guard let source, let index = edit.clips.firstIndex(where: { $0.id == id }) else { return }
    var clip = edit.clips[index]
    if let start {
      let low = index > 0 ? edit.clips[index - 1].end : 0
      clip.start = min(clip.end - ShotVideoClip.shortest, max(low, start))
    }
    if let end {
      let high = index < edit.clips.count - 1 ? edit.clips[index + 1].start : source.duration
      clip.end = max(clip.start + ShotVideoClip.shortest, min(high, end))
    }
    edit.clips[index] = clip
  }

  func split() {
    guard
      let index = edit.clips.firstIndex(where: {
        time - $0.start >= ShotVideoClip.shortest && $0.end - time >= ShotVideoClip.shortest
      })
    else { return NSSound.beep() }
    var second = edit.clips[index]
    second.id = UUID()
    second.start = time
    commit {
      var clips = edit.clips
      clips[index].end = time
      clips.insert(second, at: index + 1)
      edit.clips = clips
    }
    clipSelection = second.id
  }

  var selectedClip: ShotVideoClip? { edit.clips.first { $0.id == clipSelection } }

  func setSpeed(_ speed: Double) {
    guard let index = edit.clips.firstIndex(where: { $0.id == clipSelection }) else { return }
    commit { edit.clips[index].speed = speed }
  }

  /// Deletes the selected zoom or clip. The last clip stays.
  func removeSelection() {
    if selection != nil { return removeZoom() }
    guard edit.clips.count > 1, let index = edit.clips.firstIndex(where: { $0.id == clipSelection })
    else { return }
    commit { _ = edit.clips.remove(at: index) }
    clipSelection = nil
    seek(edit.clips[min(index, edit.clips.count - 1)].start)
  }

  // MARK: Zooms

  func addZoom(at moment: Double? = nil) {
    guard let source else { return }
    let start = max(0, min(moment ?? time, source.duration - 1))
    // Aim at where the pointer was, when that is known.
    let spot = source.timeline.flatMap {
      source.hasCursor
        ? source.cache.cursorPath($0, smoothing: edit.cursorSmoothing).position(at: start + 0.5)
        : nil
    } ?? CGPoint(x: 0.5, y: 0.5)
    let zoom = ShotVideoZoom(
      start: start, end: min(source.duration, start + 3),
      focus: [ShotVideoClick(time: start, x: spot.x, y: spot.y)])
    commit { edit.zooms.append(zoom) }
    selection = zoom.id
  }

  func smartZooms() {
    guard let source, let timeline = source.timeline else { return }
    commit { edit.zooms = ShotVideoZoom.smart(timeline.clicks, duration: source.duration) }
    selection = nil
  }

  func removeZoom() {
    commit { edit.zooms.removeAll { $0.id == selection } }
    selection = nil
  }

  func removeAllZooms() {
    commit { edit.zooms = [] }
    selection = nil
  }

  func updateZoom(_ change: (inout ShotVideoZoom) -> Void) {
    guard let index = edit.zooms.firstIndex(where: { $0.id == selection }) else { return }
    change(&edit.zooms[index])
  }

  func moveZoom(_ original: ShotVideoZoom, by offset: Double) {
    guard let source else { return }
    let shift = min(source.duration - original.end, max(-original.start, offset))
    updateZoom {
      $0.start = original.start + shift
      $0.end = original.end + shift
      $0.focus = original.focus.map {
        ShotVideoClick(time: $0.time + shift, x: $0.x, y: $0.y)
      }
    }
  }

  func resizeZoom(start: Double? = nil, end: Double? = nil) {
    guard let source else { return }
    updateZoom {
      if let start { $0.start = min($0.end - 0.4, max(0, start)) }
      if let end { $0.end = max($0.start + 0.4, min(source.duration, end)) }
    }
  }

  /// Points the selected zoom at a spot the person clicked in the preview.
  func aim(at point: CGPoint) {
    guard let source else { return }
    let layout = edit.layout(source.size)
    let card = CGRect(
      x: layout.card.minX / layout.canvas.width, y: layout.card.minY / layout.canvas.height,
      width: layout.card.width / layout.canvas.width,
      height: layout.card.height / layout.canvas.height)
    let view = edit.viewport(at: time, card: card)
    let x = (view.minX + point.x * view.width - card.minX) / card.width
    let y = (view.minY + point.y * view.height - card.minY) / card.height
    commit {
      updateZoom {
        $0.focus = [ShotVideoClick(time: $0.start, x: min(1, max(0, x)), y: min(1, max(0, y)))]
      }
    }
  }

  func chooseBackgroundImage() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.prompt = "Use as Background"
    if panel.runModal() == .OK, let url = panel.url { edit.background = url.path }
  }

  // MARK: Export

  func export(_ format: ShotVideoFormat, longest: CGFloat, frameRate: Int) {
    guard let source, job == nil else { return }
    player.pause()
    let panel = NSSavePanel()
    panel.allowedContentTypes = [format.type]
    panel.nameFieldStringValue =
      url.deletingPathExtension().lastPathComponent + "." + format.rawValue.lowercased()
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    guard destination.standardizedFileURL != url.standardizedFileURL else {
      exportProblem = "Choose another name to keep the original recording."
      return
    }
    exportProblem = nil
    exported = nil
    progress = 0
    let edit = edit
    job = Task {
      do {
        try await ShotVideoExport.write(
          source, edit, as: format, longest: longest, to: destination, frameRate: frameRate
        ) { self.progress = $0 }
        exported = destination
        if format == .mp4 { ShotOptimizer.shared.replace(destination) }
      } catch {
        if !Task.isCancelled { exportProblem = error.localizedDescription }
      }
      progress = nil
      job = nil
      if self.source == nil { ShotVideoCompositor.clearCaches() }
    }
  }

  func cancelExport() { job?.cancel() }
}

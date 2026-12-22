import AVFoundation
import SwiftUI

@MainActor final class ShotStudioModel: ObservableObject {
  let url: URL
  let player = AVPlayer()
  @Published private(set) var source: ShotVideoSource?
  @Published private(set) var problem: String?
  @Published private(set) var time = 0.0
  @Published private(set) var playing = false
  @Published private(set) var thumbnails: [NSImage] = []
  @Published private(set) var progress: Double?
  @Published private(set) var exported: URL?
  @Published var exportProblem: String?
  @Published var selection: ShotVideoZoom.ID?
  @Published var edit = ShotVideoEdit(end: 0) {
    didSet { if edit != oldValue { apply(oldValue) } }
  }
  private var observer: Any?
  private var job: Task<Void, Never>?

  init(url: URL) { self.url = url }

  func load() async {
    guard source == nil, problem == nil else { return }
    do {
      let source = try await ShotVideoSource.load(url)
      guard self.source == nil else { return }
      let item = AVPlayerItem(asset: source.composition)
      self.source = source
      player.actionAtItemEnd = .pause
      player.replaceCurrentItem(with: item)
      edit = source.initialEdit()
      observer = player.addPeriodicTimeObserver(
        forInterval: CMTime(value: 1, timescale: 30), queue: .main
      ) { [weak self] time in
        MainActor.assumeIsolated {
          guard let self else { return }
          if time.isNumeric { self.time = time.seconds }
          self.playing = self.player.rate != 0
        }
      }
      await loadThumbnails(source)
    } catch { problem = error.localizedDescription }
  }

  /// Export continues after the window closes.
  func close() {
    player.pause()
    playing = false
  }

  deinit {
    if let observer { player.removeTimeObserver(observer) }
  }

  private func apply(_ old: ShotVideoEdit) {
    guard let source, let item = player.currentItem else { return }
    var before = old
    // Trimming and muting don't change how a frame looks.
    before.start = edit.start
    before.end = edit.end
    before.muted = edit.muted
    if before != edit || item.videoComposition == nil {
      item.videoComposition = source.videoComposition(edit, longest: 1600)
    }
    item.forwardPlaybackEndTime = CMTime(seconds: edit.end, preferredTimescale: 600)
    player.isMuted = edit.muted
  }

  private func loadThumbnails(_ source: ShotVideoSource) async {
    let generator = AVAssetImageGenerator(asset: source.composition)
    var plain = ShotVideoEdit(end: source.duration)
    plain.showsCamera = false
    plain.showsClicks = false
    plain.showsShortcuts = false
    generator.videoComposition = source.videoComposition(plain, longest: 200)
    generator.requestedTimeToleranceBefore = .positiveInfinity
    generator.requestedTimeToleranceAfter = .positiveInfinity
    let times = (0..<10).map {
      CMTime(seconds: source.duration * (Double($0) + 0.5) / 10, preferredTimescale: 600)
    }
    for await result in generator.images(for: times) {
      if let image = try? result.image { thumbnails.append(NSImage(cgImage: image, size: .zero)) }
    }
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

  func togglePlay() {
    if player.rate != 0 {
      player.pause()
    } else {
      if time < edit.start || time >= edit.end - 0.05 { seek(edit.start) }
      player.play()
    }
    playing = player.rate != 0
  }

  // MARK: Editing

  func setStart(_ value: Double) { edit.start = min(edit.end - 0.2, max(0, value)) }
  func setEnd(_ value: Double) {
    edit.end = max(edit.start + 0.2, min(source?.duration ?? 0, value))
  }

  func addZoom() {
    guard let source else { return }
    let start = max(0, min(time, source.duration - 1))
    let zoom = ShotVideoZoom(
      start: start, end: min(source.duration, start + 3),
      focus: [ShotVideoClick(time: start, x: 0.5, y: 0.5)])
    edit.zooms.append(zoom)
    selection = zoom.id
  }

  func smartZooms() {
    guard let source, let timeline = source.timeline else { return }
    edit.zooms = ShotVideoZoom.smart(timeline.clicks, duration: source.duration)
    selection = nil
  }

  func removeZoom() {
    edit.zooms.removeAll { $0.id == selection }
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

  /// Points the selected zoom at a spot the person clicked in the preview.
  func aim(at point: CGPoint) {
    let view = edit.viewport(at: time)
    updateZoom {
      $0.focus = [
        ShotVideoClick(
          time: $0.start, x: view.minX + point.x * view.width,
          y: view.minY + point.y * view.height)
      ]
    }
  }

  // MARK: Export

  func export(_ format: ShotVideoFormat, longest: CGFloat) {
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
        try await ShotVideoExport.write(source, edit, as: format, longest: longest, to: destination)
        { self.progress = $0 }
        exported = destination
        if format == .mp4 { ShotOptimizer.shared.replace(destination) }
      } catch {
        if !Task.isCancelled { exportProblem = error.localizedDescription }
      }
      progress = nil
      job = nil
    }
  }

  func cancelExport() { job?.cancel() }
}

// MARK: - Studio

struct ShotStudio: View {
  @StateObject private var model: ShotStudioModel
  @State private var format = ShotVideoFormat.mp4
  @State private var longest = 1920.0

  init(url: URL) { _model = StateObject(wrappedValue: ShotStudioModel(url: url)) }

  var body: some View {
    Group {
      if let source = model.source {
        HStack(spacing: 0) {
          VStack(spacing: 14) {
            preview(source)
            transport(source)
            ShotVideoTrack(model: model, duration: source.duration)
          }.padding(18)
          Divider()
          inspector(source).frame(width: 288)
        }
      } else if let problem = model.problem {
        ContentUnavailableView(
          "Couldn’t open video", systemImage: "film", description: Text(problem))
      } else {
        ProgressView("Opening video…")
      }
    }
    .frame(minWidth: 780, maxWidth: .infinity, minHeight: 500, maxHeight: .infinity)
    .task { await model.load() }
    .onDisappear { model.close() }
  }

  private func preview(_ source: ShotVideoSource) -> some View {
    ShotVideoPlayer(player: model.player)
      .overlay {
        GeometryReader { frame in
          Color.clear.contentShape(Rectangle()).onTapGesture { point in
            if model.selection == nil {
              model.togglePlay()
            } else {
              model.aim(
                at: CGPoint(x: point.x / frame.size.width, y: point.y / frame.size.height))
            }
          }
        }
      }
      .aspectRatio(source.size, contentMode: .fit)
      .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .accessibilityElement().accessibilityLabel("Video preview")
  }

  private func transport(_ source: ShotVideoSource) -> some View {
    HStack(spacing: 12) {
      Button {
        model.togglePlay()
      } label: {
        Image(systemName: model.playing ? "pause.fill" : "play.fill").frame(width: 18, height: 18)
      }.keyboardShortcut(.space, modifiers: []).help(model.playing ? "Pause" : "Play")
        .accessibilityLabel(model.playing ? "Pause" : "Play")
      Text("\(Self.clock(model.time)) / \(Self.clock(source.duration))").monospacedDigit()
        .foregroundStyle(.secondary)
      Spacer()
      Button("Set Start") { model.setStart(model.time) }.help("Trim everything before the playhead")
      Button("Set End") { model.setEnd(model.time) }.help("Trim everything after the playhead")
      Button("Add Zoom", systemImage: "plus.magnifyingglass") { model.addZoom() }
    }
  }

  static func clock(_ seconds: Double) -> String {
    let tenths = Int((seconds * 10).rounded(.down))
    return String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
  }

  private func inspector(_ source: ShotVideoSource) -> some View {
    VStack(spacing: 0) {
      Form {
        if let zoom = model.edit.zooms.first(where: { $0.id == model.selection }) {
          Section {
            LabeledContent("Amount") {
              Slider(
                value: Binding(
                  get: { zoom.scale }, set: { value in model.updateZoom { $0.scale = value } }),
                in: 1.2...4)
            }
            LabeledContent("Starts") {
              Slider(
                value: Binding(
                  get: { zoom.start },
                  set: { value in model.updateZoom { $0.start = min(value, $0.end - 0.4) } }),
                in: 0...source.duration)
            }
            LabeledContent("Ends") {
              Slider(
                value: Binding(
                  get: { zoom.end },
                  set: { value in model.updateZoom { $0.end = max(value, $0.start + 0.4) } }),
                in: 0...source.duration)
            }
            HStack {
              Button("Delete Zoom", role: .destructive) { model.removeZoom() }
              Spacer()
              Button("Done") { model.selection = nil }
            }
          } header: {
            Text("Zoom")
          } footer: {
            Text("Click the video to choose where to zoom.")
          }
        } else if let timeline = source.timeline, !timeline.clicks.isEmpty {
          Section("Zoom") {
            Button("Create Smart Zooms", systemImage: "sparkles") { model.smartZooms() }
              .help("Replace all zooms with ones that follow your clicks")
            Button("Remove All Zooms") { model.edit.zooms = [] }
              .disabled(model.edit.zooms.isEmpty)
          }
        }
        if source.camera != nil {
          Section("Camera") {
            Toggle("Show camera", isOn: $model.edit.showsCamera)
            Group {
              Toggle("Mirror", isOn: $model.edit.mirrorsCamera)
              Picker("Position", selection: $model.edit.corner) {
                ForEach(ShotVideoCorner.allCases) { Text($0.rawValue).tag($0) }
              }
              LabeledContent("Size") { Slider(value: $model.edit.cameraSize, in: 0.14...0.5) }
            }.disabled(!model.edit.showsCamera)
          }
        }
        if let timeline = source.timeline, !timeline.clicks.isEmpty || !timeline.shortcuts.isEmpty {
          Section("Effects") {
            if !timeline.clicks.isEmpty {
              Toggle("Highlight clicks", isOn: $model.edit.showsClicks)
            }
            if !timeline.shortcuts.isEmpty {
              Toggle("Show shortcuts", isOn: $model.edit.showsShortcuts)
            }
          }
        }
        Section("Export") {
          Picker("Format", selection: $format) {
            ForEach(ShotVideoFormat.allCases) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.segmented)
          if format == .mp4 {
            Picker("Size", selection: $longest) {
              Text("Original").tag(4096.0)
              Text("1080p").tag(1920.0)
              Text("720p").tag(1280.0)
            }
            if source.hasAudio { Toggle("Mute audio", isOn: $model.edit.muted) }
          } else {
            Text(
              model.edit.end - model.edit.start > ShotVideoExport.longestGIF
                ? "Trim to one minute or less to export a GIF." : "GIFs have no sound."
            ).foregroundStyle(.secondary)
          }
        }
      }.formStyle(.grouped)
      Divider()
      VStack(spacing: 10) {
        if let progress = model.progress {
          ProgressView(value: progress) { Text("Exporting… \(Int(progress * 100))%") }
          Button("Cancel") { model.cancelExport() }.secondaryAction()
        } else {
          if let problem = model.exportProblem {
            Text(problem).font(.callout).foregroundStyle(.red)
              .fixedSize(horizontal: false, vertical: true)
          } else if let file = model.exported {
            Button("Show in Finder", systemImage: "checkmark.circle.fill") {
              NSWorkspace.shared.activateFileViewerSelecting([file])
            }.secondaryAction()
          }
          Button {
            model.export(format, longest: longest)
          } label: {
            Text("Export \(format.rawValue)…").frame(maxWidth: .infinity)
          }.primaryAction().controlSize(.large).disabled(
            format == .gif && model.edit.end - model.edit.start > ShotVideoExport.longestGIF)
        }
      }.padding(14)
    }
  }
}

// MARK: - Timeline

private struct ShotVideoTrack: View {
  @ObservedObject var model: ShotStudioModel
  let duration: Double
  @State private var grabbed: ShotVideoZoom?
  @State private var trim: Double?

  var body: some View {
    GeometryReader { frame in
      let width = frame.size.width
      let point = width / max(duration, 0.01)
      ZStack(alignment: .topLeading) {
        strip(width: width)
          .overlay(alignment: .leading) {
            shade.frame(width: model.edit.start * point)
          }
          .overlay(alignment: .trailing) {
            shade.frame(width: max(0, (duration - model.edit.end) * point))
          }
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
          .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .strokeBorder(.yellow, lineWidth: 2)
              .frame(width: max(4, (model.edit.end - model.edit.start) * point))
              .offset(x: model.edit.start * point).allowsHitTesting(false)
          }
          .contentShape(Rectangle())
          .gesture(DragGesture(minimumDistance: 0).onChanged { model.seek($0.location.x / point) })
        handle("Trim start", at: model.edit.start, point: point, set: model.setStart)
        handle("Trim end", at: model.edit.end, point: point, set: model.setEnd)
        Capsule().fill(.primary).frame(width: 2, height: 62)
          .offset(x: min(width - 2, model.time * point), y: -4).allowsHitTesting(false)
        ForEach(model.edit.zooms) { zoom in block(zoom, point: point) }
      }.coordinateSpace(name: "track")
    }.frame(height: 88)
  }

  private var shade: some View { Color.black.opacity(0.6).allowsHitTesting(false) }

  private func strip(width: CGFloat) -> some View {
    HStack(spacing: 0) {
      ForEach(Array(model.thumbnails.enumerated()), id: \.offset) { item in
        Image(nsImage: item.element).resizable().scaledToFill()
          .frame(width: width / 10, height: 54).clipped()
      }
    }.frame(width: width, height: 54, alignment: .leading).background(.quaternary)
      .accessibilityElement().accessibilityLabel("Playhead")
      .accessibilityValue(ShotStudio.clock(model.time))
      .accessibilityAdjustableAction { model.seek(model.time + ($0 == .increment ? 1 : -1)) }
  }

  private func handle(
    _ name: String, at time: Double, point: CGFloat, set: @escaping (Double) -> Void
  ) -> some View {
    RoundedRectangle(cornerRadius: 3).fill(.yellow).frame(width: 9, height: 54)
      .overlay(Capsule().fill(.black.opacity(0.5)).frame(width: 2, height: 18))
      .contentShape(Rectangle().inset(by: -5))
      .offset(x: min(duration * point - 9, max(0, time * point - (name == "Trim end" ? 9 : 0))))
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .named("track")).onChanged { drag in
          let original = trim ?? time
          trim = original
          set(original + drag.translation.width / point)
          model.seek(original + drag.translation.width / point)
        }.onEnded { _ in trim = nil }
      )
      .help(name).accessibilityElement().accessibilityLabel(name)
      .accessibilityValue(ShotStudio.clock(time))
      .accessibilityAdjustableAction { set(time + ($0 == .increment ? 0.5 : -0.5)) }
  }

  private func block(_ zoom: ShotVideoZoom, point: CGFloat) -> some View {
    let selected = zoom.id == model.selection
    return Label(String(format: "%.1f×", zoom.scale), systemImage: "plus.magnifyingglass")
      .font(.caption.weight(.medium)).foregroundStyle(.white).lineLimit(1)
      .frame(width: max(14, (zoom.end - zoom.start) * point), height: 24)
      .background(
        Color.blue.opacity(selected ? 1 : 0.7), in: RoundedRectangle(cornerRadius: 6)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 6).strokeBorder(.primary, lineWidth: selected ? 2 : 0)
      )
      .contentShape(Rectangle())
      .offset(x: zoom.start * point, y: 62)
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .named("track")).onChanged { drag in
          let original = grabbed ?? zoom
          if grabbed == nil {
            grabbed = zoom
            model.selection = zoom.id
          }
          if abs(drag.translation.width) > 2 {
            model.moveZoom(original, by: drag.translation.width / point)
          }
        }.onEnded { drag in
          if abs(drag.translation.width) <= 2 {
            // Show the zoom at full size so its position is easy to adjust.
            model.seek((zoom.start + zoom.end) / 2)
          }
          grabbed = nil
        }
      )
      .accessibilityElement().accessibilityLabel("Zoom at \(ShotStudio.clock(zoom.start))")
      .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
      .accessibilityAction { model.selection = zoom.id }
  }
}

private struct ShotVideoPlayer: NSViewRepresentable {
  let player: AVPlayer

  func makeNSView(context: Context) -> PlayerView {
    let view = PlayerView()
    view.wantsLayer = true
    (view.layer as? AVPlayerLayer)?.player = player
    return view
  }
  func updateNSView(_ view: PlayerView, context: Context) {}

  final class PlayerView: NSView {
    override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
  }
}

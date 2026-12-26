import AVFoundation
import SwiftUI

struct ShotStudio: View {
  @StateObject private var model: ShotStudioModel
  @State private var tab = Tab.background
  @State private var exporting = false

  enum Tab: String, CaseIterable, Identifiable {
    case background = "Background"
    case cursor = "Cursor"
    case camera = "Camera"
    case keys = "Keys"
    case audio = "Audio"
    var id: Self { self }
    var symbol: String {
      switch self {
      case .background: return "photo"
      case .cursor: return "cursorarrow.rays"
      case .camera: return "web.camera"
      case .keys: return "keyboard"
      case .audio: return "speaker.wave.2"
      }
    }
  }

  init(url: URL) { _model = StateObject(wrappedValue: ShotStudioModel(url: url)) }

  init(model: ShotStudioModel, tab: Tab = .background) {
    _model = StateObject(wrappedValue: model)
    _tab = State(initialValue: tab)
  }

  var body: some View {
    Group {
      if let source = model.source {
        VStack(spacing: 0) {
          topBar
          Divider()
          HStack(spacing: 0) {
            preview(source)
            Divider()
            inspector(source).frame(width: 300)
          }
          Divider()
          VStack(spacing: 10) {
            transport
            ShotVideoTrack(model: model, duration: source.duration)
          }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 14)
        }.background(shortcuts)
      } else if let problem = model.problem {
        ContentUnavailableView(
          "Couldn’t open video", systemImage: "film", description: Text(problem))
      } else {
        ProgressView("Opening video…")
      }
    }
    .frame(minWidth: 940, maxWidth: .infinity, minHeight: 620, maxHeight: .infinity)
    .background(Color(nsColor: .windowBackgroundColor))
    .tint(.accentColor)
    .task { await model.load() }
    .onDisappear { model.close() }
  }

  // MARK: Top bar

  private var topBar: some View {
    HStack(spacing: 12) {
      Picker("Aspect ratio", selection: $model.edit.ratio) {
        ForEach(ShotBackdrop.Ratio.allCases) { Text($0.rawValue).tag($0) }
      }.fixedSize()
      Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
        .disabled(!model.canUndo).help("Undo (⌘Z)").accessibilityLabel("Undo")
      Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
        .disabled(!model.canRedo).help("Redo (⇧⌘Z)").accessibilityLabel("Redo")
      Spacer()
      if let progress = model.progress {
        ProgressView(value: progress).frame(width: 140)
        Text("\(Int(progress * 100))%").monospacedDigit().foregroundStyle(.secondary)
        Button("Cancel") { model.cancelExport() }
      } else if let problem = model.exportProblem {
        Text(problem).font(.callout).foregroundStyle(.red).lineLimit(1).help(problem)
      } else if let file = model.exported {
        Button("Show in Finder", systemImage: "checkmark.circle.fill") {
          NSWorkspace.shared.activateFileViewerSelecting([file])
        }
      }
      Button {
        exporting = true
      } label: {
        Label("Export", systemImage: "square.and.arrow.up").fontWeight(.semibold)
          .padding(.horizontal, 10)
      }
      .buttonStyle(.borderedProminent).disabled(model.progress != nil)
      .keyboardShortcut("e", modifiers: .command)
      .popover(isPresented: $exporting, arrowEdge: .bottom) {
        ShotVideoExportPanel(model: model) { exporting = false }
      }
    }
    .controlSize(.large).padding(.horizontal, 16).padding(.vertical, 10)
  }

  // MARK: Preview

  private func preview(_ source: ShotVideoSource) -> some View {
    let size = source.renderSize(model.edit, longest: 1600)
    return ZStack {
      if let poster = model.poster { Image(nsImage: poster).resizable() }
      ShotVideoPlayer(player: model.player)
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
    .aspectRatio(size, contentMode: .fit)
    .shadow(color: .black.opacity(0.25), radius: 14, y: 5)
    .accessibilityElement().accessibilityLabel("Video preview")
    .padding(20)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.primary.opacity(0.05))
    .overlay(alignment: .bottom) {
      if model.selection != nil {
        Text("Click the picture to choose where to zoom").font(.caption).padding(.horizontal, 10)
          .padding(.vertical, 4).background(.regularMaterial, in: Capsule()).padding(6)
      }
    }
  }

  // MARK: Transport

  private var transport: some View {
    HStack(spacing: 10) {
      Button { model.seek(model.edit.start) } label: { Image(systemName: "backward.end.fill") }
        .help("Go to start").accessibilityLabel("Go to start")
      Button { model.togglePlay() } label: {
        Image(systemName: model.playing ? "pause.fill" : "play.fill").frame(width: 28)
      }.help("Play or pause (Space)").accessibilityLabel(model.playing ? "Pause" : "Play")
      Text(
        "\(Self.clock(model.edit.outputTime(model.time))) / \(Self.clock(model.edit.length))"
      ).monospacedDigit().foregroundStyle(.secondary).font(.system(size: 13, weight: .medium))
      Spacer()
      Button("Split", systemImage: "scissors") { model.split() }
        .help("Cut the clip at the playhead (S)")
      Button("Add Zoom", systemImage: "plus.magnifyingglass") { model.addZoom() }
        .help("Zoom in from the playhead (Z)")
      Button("Delete", systemImage: "trash") { model.removeSelection() }
        .disabled(model.selection == nil && (model.clipSelection == nil || model.edit.clips.count < 2))
        .help("Delete the selected zoom or clip (⌫)")
    }.controlSize(.large)
  }

  /// Keys that work anywhere in the window.
  private var shortcuts: some View {
    ZStack {
      key(.space) { model.togglePlay() }
      key(.leftArrow) { model.step(-1 / Double(model.source?.frameRate ?? 30)) }
      key(.rightArrow) { model.step(1 / Double(model.source?.frameRate ?? 30)) }
      key(.leftArrow, .shift) { model.step(-1) }
      key(.rightArrow, .shift) { model.step(1) }
      key(.delete) { model.removeSelection() }
      key(.deleteForward) { model.removeSelection() }
      key("z", .command) { model.undo() }
      key("z", [.command, .shift]) { model.redo() }
      key("s") { model.split() }
      key("z") { model.addZoom() }
      key(.escape) {
        model.selection = nil
        model.clipSelection = nil
      }
    }.opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
  }

  private func key(
    _ key: KeyEquivalent, _ modifiers: EventModifiers = [], _ run: @escaping () -> Void
  ) -> some View {
    Button("", action: run).keyboardShortcut(key, modifiers: modifiers)
  }

  static func clock(_ seconds: Double) -> String {
    let tenths = Int((seconds * 10).rounded(.down))
    return String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
  }

  // MARK: Inspector

  private func inspector(_ source: ShotVideoSource) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 2) {
        ForEach(Tab.allCases) { item in
          let active = item == tab && model.selection == nil && model.clipSelection == nil
          Button {
            tab = item
            model.selection = nil
            model.clipSelection = nil
          } label: {
            VStack(spacing: 3) {
              Image(systemName: item.symbol).font(.system(size: 16)).frame(height: 20)
              Text(item.rawValue).font(.system(size: 9.5))
            }.frame(maxWidth: .infinity).padding(.vertical, 6)
              .foregroundStyle(active ? Color.accentColor : .secondary)
              .background(
                Color.accentColor.opacity(active ? 0.14 : 0),
                in: RoundedRectangle(cornerRadius: 7))
              .contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
        }
      }.padding(8)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if let zoom = model.edit.zooms.first(where: { $0.id == model.selection }) {
            zoomPanel(zoom)
          } else if let clip = model.selectedClip {
            clipPanel(clip)
          } else {
            switch tab {
            case .background: backgroundPanel(source)
            case .cursor: cursorPanel(source)
            case .camera: cameraPanel(source)
            case .keys: keysPanel(source)
            case .audio: audioPanel(source)
            }
          }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private func heading(_ text: String) -> some View { Text(text).font(.headline) }

  private func note(_ text: String) -> some View {
    Text(text).font(.callout).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func slider(
    _ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ shown: String
  ) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack {
        Text(title)
        Spacer()
        Text(shown).foregroundStyle(.secondary).monospacedDigit()
      }
      Slider(value: value, in: range) { editing in if editing { model.checkpoint() } }
        .accessibilityLabel(title)
    }
  }

  private func toggle(_ title: String, _ value: Binding<Bool>) -> some View {
    Toggle(isOn: value) { Text(title).frame(maxWidth: .infinity, alignment: .leading) }
      .toggleStyle(.switch)
  }

  private func percent(_ value: Double, of whole: Double) -> String {
    "\(Int((value / whole * 100).rounded()))%"
  }

  @ViewBuilder private func backgroundPanel(_ source: ShotVideoSource) -> some View {
    heading("Background")
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
      swatch(nil, "Black") { Color.black }
      ForEach(ShotBackground.gradients) { gradient in
        swatch(gradient.id, gradient.name) {
          if let texture = gradient.texture(side: 48) {
            Image(decorative: texture, scale: 1).resizable()
          }
        }
      }
      ForEach(["#FFFFFF", "#F2F2F7", "#1C1C1E", "#2E8BFF"], id: \.self) { hex in
        swatch(hex, hex) {
          if let color = ShotBackground.color(hex) { Color(cgColor: color) }
        }
      }
    }
    Button("Choose Image…", systemImage: "photo.on.rectangle") { model.chooseBackgroundImage() }
    slider("Padding", $model.edit.padding, 0...0.25, percent(model.edit.padding, of: 0.25))
    slider("Rounded corners", $model.edit.corners, 0...0.1, percent(model.edit.corners, of: 0.1))
    slider("Shadow", $model.edit.shadow, 0...1, percent(model.edit.shadow, of: 1))
    if let timeline = source.timeline, !timeline.clicks.isEmpty {
      Divider()
      heading("Automatic zoom")
      Button("Zoom on Clicks", systemImage: "sparkles") { model.smartZooms() }
        .help("Replace all zooms with ones that follow your clicks")
      Button("Remove All Zooms") { model.removeAllZooms() }.disabled(model.edit.zooms.isEmpty)
    }
  }

  private func swatch<Fill: View>(
    _ id: String?, _ name: String, @ViewBuilder fill: () -> Fill
  ) -> some View {
    let selected = model.edit.background == id
    return Button { model.edit.background = id } label: {
      fill().frame(height: 36).frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
          RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.15)))
        .padding(2)
        .overlay(
          RoundedRectangle(cornerRadius: 10)
            .strokeBorder(Color.accentColor, lineWidth: selected ? 2.5 : 0))
    }.buttonStyle(.plain).help(name).accessibilityLabel(name)
      .accessibilityAddTraits(selected ? .isSelected : [])
  }

  @ViewBuilder private func cursorPanel(_ source: ShotVideoSource) -> some View {
    heading("Cursor")
    if source.hasCursor {
      toggle("Show cursor", $model.edit.showsCursor)
      slider(
        "Size", $model.edit.cursorSize, 0.75...4, String(format: "%.1f×", model.edit.cursorSize))
      slider(
        "Smoothing", $model.edit.cursorSmoothing, 0...1,
        percent(model.edit.cursorSmoothing, of: 1))
    } else {
      note(
        "This video has its pointer in the picture. New recordings with Smooth cursor on can resize and smooth it."
      )
    }
    if source.timeline?.clicks.isEmpty == false {
      toggle("Click effects", $model.edit.showsClicks)
    }
  }

  @ViewBuilder private func cameraPanel(_ source: ShotVideoSource) -> some View {
    heading("Camera")
    if source.camera != nil {
      toggle("Show camera", $model.edit.showsCamera)
      Group {
        toggle("Mirror", $model.edit.mirrorsCamera)
        Picker("Position", selection: $model.edit.corner) {
          ForEach(ShotVideoCorner.allCases) { Text($0.rawValue).tag($0) }
        }
        slider("Size", $model.edit.cameraSize, 0.14...0.5, percent(model.edit.cameraSize, of: 1))
      }.disabled(!model.edit.showsCamera)
    } else {
      note("Turn on Camera bubble before recording to add your face.")
    }
  }

  @ViewBuilder private func keysPanel(_ source: ShotVideoSource) -> some View {
    heading("Keyboard shortcuts")
    if source.timeline?.shortcuts.isEmpty == false {
      toggle("Show shortcuts", $model.edit.showsShortcuts)
    } else {
      note("No shortcuts were recorded. Turn on Keyboard shortcuts before recording.")
    }
  }

  @ViewBuilder private func audioPanel(_ source: ShotVideoSource) -> some View {
    heading("Audio")
    if source.hasAudio {
      toggle("Mute audio", $model.edit.muted)
    } else {
      note("This recording has no sound.")
    }
  }

  @ViewBuilder private func zoomPanel(_ zoom: ShotVideoZoom) -> some View {
    heading("Zoom")
    slider(
      "Amount",
      Binding(get: { zoom.scale }, set: { value in model.updateZoom { $0.scale = value } }),
      1.2...4, String(format: "%.1f×", zoom.scale))
    note(
      "From \(Self.clock(zoom.start)) to \(Self.clock(zoom.end)). Drag the block or its ends on the timeline."
    )
    HStack {
      Button("Delete Zoom", role: .destructive) { model.removeZoom() }
      Spacer()
      Button("Done") { model.selection = nil }
    }
  }

  @ViewBuilder private func clipPanel(_ clip: ShotVideoClip) -> some View {
    heading("Clip")
    Text("Speed")
    Picker("Speed", selection: Binding(get: { clip.speed }, set: { model.setSpeed($0) })) {
      ForEach(ShotVideoClip.speeds, id: \.self) { Text("\($0.formatted())×").tag($0) }
    }.pickerStyle(.segmented).labelsHidden()
    note("Lasts \(Self.clock(clip.length)). Drag its ends on the timeline to trim.")
    HStack {
      Button("Delete Clip", role: .destructive) { model.removeSelection() }
        .disabled(model.edit.clips.count < 2)
      Spacer()
      Button("Done") { model.clipSelection = nil }
    }
  }
}

// MARK: - Export

struct ShotVideoExportPanel: View {
  @ObservedObject var model: ShotStudioModel
  let done: () -> Void
  @State private var format = ShotVideoFormat.mp4
  @State private var longest = Double.infinity
  @State private var rate = 0
  @State private var gifRate = 15

  private var tooLong: Bool {
    format == .gif && model.edit.length > ShotVideoExport.longestGIF
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Export").font(.headline)
      Picker("Format", selection: $format) {
        ForEach(ShotVideoFormat.allCases) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented)
      Picker("Size", selection: $longest) {
        if format == .mp4 {
          Text("Full resolution").tag(Double.infinity)
          Text("4K").tag(3840.0)
        }
        Text("1080p").tag(1920.0)
        Text("720p").tag(1280.0)
        if format == .gif { Text("480p").tag(854.0) }
      }
      if format == .mp4 {
        Picker("Frame rate", selection: $rate) {
          Text("As recorded").tag(0)
          Text("60 fps").tag(60)
          Text("30 fps").tag(30)
          Text("24 fps").tag(24)
        }
      } else {
        Picker("Frame rate", selection: $gifRate) {
          ForEach([10, 15, 20], id: \.self) { Text("\($0) fps").tag($0) }
        }
      }
      if let source = model.source {
        let size = source.renderSize(
          model.edit,
          longest: format == .gif
            ? ShotVideoExport.gifLongest(longest, length: model.edit.length) : longest)
        Text(
          tooLong
            ? "Trim to one minute or less to export a GIF."
            : "\(Int(size.width)) × \(Int(size.height)) · \(ShotStudio.clock(model.edit.length))"
              + (format == .gif ? " · no sound" : "")
        ).font(.callout).foregroundStyle(.secondary)
      }
      Button {
        done()
        model.export(
          format, longest: longest,
          frameRate: format == .gif ? gifRate : rate == 0 ? model.source?.frameRate ?? 30 : rate)
      } label: {
        Text("Export \(format.rawValue)…").frame(maxWidth: .infinity)
      }.buttonStyle(.borderedProminent).controlSize(.large).disabled(tooLong)
        .keyboardShortcut(.defaultAction)
    }
    .padding(18).frame(width: 300).tint(.accentColor)
    .onChange(of: format) { _, new in longest = new == .gif ? 1280 : .infinity }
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

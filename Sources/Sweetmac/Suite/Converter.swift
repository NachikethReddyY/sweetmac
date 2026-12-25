import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum VideoSize: String, CaseIterable, Identifiable {
  case full = "1080p"
  case small = "720p"
  case compact = "540p"
  var id: Self { self }
  var preset: String {
    switch self {
    case .full: return AVAssetExportPreset1920x1080
    case .small: return AVAssetExportPreset1280x720
    case .compact: return AVAssetExportPreset960x540
    }
  }
}

@MainActor final class ConverterModel: ObservableObject {
  var movieType: AVFileType = .mp4
  /// Trades a little image quality for a much smaller file.
  var compact = false
  @Published var size = VideoSize.full
  @Published var imageFormat = ImageFormat.jpg
  @Published var audioFormat = AudioFormat.m4a
  /// Saves the sound of a video, in the audio format, instead of the video.
  @Published var audioOnly = false
  @Published private(set) var source: URL?
  @Published private(set) var output: URL?
  @Published private(set) var busy = false
  @Published private(set) var progress: Float = 0
  @Published private(set) var error: String?
  @Published var folder: URL?
  private var job: Task<Void, Never>?
  private var session: AVAssetExportSession?

  static func bytes(_ url: URL) -> Int64 {
    Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
  }

  /// Beside the original, unless that is in Sweetmac's own hidden folder, where nobody would look.
  static func home(for input: URL) -> URL {
    let beside = input.deletingLastPathComponent()
    let hidden = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".sweet").path + "/"
    guard input.standardizedFileURL.path.hasPrefix(hidden) else { return beside }
    return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? beside
  }

  static func destination(for input: URL, in folder: URL, extension ext: String = "mp4") -> URL {
    let name = input.deletingPathExtension().lastPathComponent
    var i = 0
    while true {
      let suffix = i == 0 ? "" : i == 1 ? " (converted)" : " (converted \(i))"
      let url = folder.appendingPathComponent(name + suffix + "." + ext)
      if !FileManager.default.fileExists(atPath: url.path) { return url }
      i += 1
    }
  }

  func makesAudio(from input: URL) -> Bool {
    AudioConverter.recognizes(input) || (audioOnly && !ImageConverter.recognizes(input))
  }

  func start(_ input: URL, completion: ((URL?, String?) -> Void)? = nil) {
    guard !busy else { return }
    source = input
    output = nil
    error = nil
    progress = 0
    busy = true
    job = Task { [self] in
      defer {
        busy = false
        session = nil
        job = nil
        completion?(output, error)
      }
      do {
        guard input.isFileURL,
          try input.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else {
          error = "Drop an image, video or audio file from Finder."
          return
        }
        let parent = folder ?? Self.home(for: input)
        // AVFoundation can leave auxiliary files behind after cancellation.
        let staging = parent.appendingPathComponent(
          ".sweetmac-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
          at: staging, withIntermediateDirectories: false,
          attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: staging) }
        let image = ImageConverter.recognizes(input)
        let audio = makesAudio(from: input)
        let ext =
          image ? imageFormat.rawValue.lowercased() : audio ? audioFormat.ext : (movieType == .mov ? "mov" : "mp4")
        let temp = staging.appendingPathComponent("export." + ext)
        if image {
          try await ImageConverter.export(input, as: imageFormat, to: temp, compact: compact)
        } else if audio {
          try await AudioConverter.export(input, as: audioFormat, to: temp) { value in
            Task { @MainActor [weak self] in
              // One that arrives late must not move the bar back.
              if let self, self.busy, value > self.progress { self.progress = min(value, 1) }
            }
          }
        } else {
          try await exportVideo(input, to: temp)
          guard error == nil else { return }
        }
        try Task.checkCancellation()
        let result = Self.destination(for: input, in: parent, extension: ext)
        try FileManager.default.moveItem(at: temp, to: result)
        output = result
        progress = 1
      } catch is CancellationError {
        source = nil
      } catch { self.error = error.localizedDescription }
    }
  }

  private func exportVideo(_ input: URL, to temp: URL) async throws {
    let asset = AVURLAsset(url: input)
    guard try await !asset.loadTracks(withMediaType: .video).isEmpty,
      let encoder = AVAssetExportSession(asset: asset, presetName: size.preset),
      encoder.supportedFileTypes.contains(movieType)
    else {
      error = "Choose a file macOS can open."
      return
    }
    try Task.checkCancellation()
    session = encoder
    encoder.outputURL = temp
    encoder.outputFileType = movieType
    encoder.shouldOptimizeForNetworkUse = true
    let monitor = Task { [weak self] in
      while !Task.isCancelled {
        self?.progress = encoder.progress
        try? await Task.sleep(for: .milliseconds(180))
      }
    }
    defer { monitor.cancel() }
    await encoder.export()
    try Task.checkCancellation()
    guard encoder.status == .completed else {
      error =
        encoder.error?.localizedDescription
        ?? "Export failed. Try another video or destination."
      return
    }
  }

  func cancel() {
    job?.cancel()
    session?.cancelExport()
  }

  func reset() {
    guard !busy else { return }
    source = nil
    output = nil
    error = nil
  }

  func choose(folderOnly: Bool) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = folderOnly
    panel.canChooseFiles = !folderOnly
    if !folderOnly { panel.allowedContentTypes = [.image, .movie, .video, .audio] }
    panel.prompt = folderOnly ? "Choose Folder" : "Convert"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    if folderOnly { folder = url } else { start(url) }
  }
}

struct ConverterArtwork: View {
  let active: Bool
  var format: ImageFormat = .jpg
  var body: some View {
    ZStack {
      ForEach(0..<2) { i in
        let side: CGFloat = i == 0 ? -1 : 1
        VStack(spacing: 7) {
          Image(systemName: i == 0 ? "photo" : "photo.fill").font(.system(size: 30))
          Text(i == 0 ? (format == .heic ? "JPG" : "HEIC") : format.rawValue).font(
            .system(.caption, design: .rounded, weight: .bold))
        }.foregroundStyle(i == 0 ? Color.indigo : .white)
          .frame(width: 67, height: 82)
          .background(
            (i == 0 ? Color.white : .teal).gradient, in: RoundedRectangle(cornerRadius: 15)
          )
          .shadow(color: .indigo.opacity(0.2), radius: 7, y: 5)
          .rotationEffect(.degrees(side * (active ? 12 : 7)))
          .offset(x: side * (active ? 51 : 40))
      }
      Image(systemName: "arrow.right").font(.headline).foregroundStyle(.white)
        .frame(width: 29, height: 29).background(.blue.gradient, in: Circle())
    }.frame(width: 185, height: 106).accessibilityHidden(true)
  }
}

struct ConverterView: View {
  @ObservedObject var model: ConverterModel
  @AppStorage("disableConverterWheel") private var wheelDisabled = false
  @State private var hovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// A size, or none for only the sound.
  private var preset: Binding<VideoSize?> {
    Binding {
      model.audioOnly ? nil : model.size
    } set: { size in
      model.audioOnly = size == nil
      if let size { model.size = size }
    }
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 18) {
        HStack {
          Label("Image", systemImage: "photo").font(.headline)
          Spacer()
          Picker("Format", selection: $model.imageFormat) {
            ForEach(ImageFormat.allCases) { format in Text(format.rawValue).tag(format) }
          }.pickerStyle(.segmented).frame(maxWidth: 380, alignment: .trailing)
        }.disabled(model.busy)
        HStack {
          Label(model.audioOnly ? "Video" : "MP4 · H.264", systemImage: "film").font(.headline)
          Spacer()
          Picker("Preset", selection: preset) {
            ForEach(VideoSize.allCases) { size in Text(size.rawValue).tag(Optional(size)) }
            Text("Audio only").tag(VideoSize?.none)
          }.pickerStyle(.segmented).frame(maxWidth: 380, alignment: .trailing)
        }.disabled(model.busy)
        HStack {
          Label("Audio", systemImage: "waveform").font(.headline)
          Spacer()
          Picker("Format", selection: $model.audioFormat) {
            ForEach(AudioFormat.allCases) { format in Text(format.rawValue).tag(format) }
          }.pickerStyle(.segmented).frame(maxWidth: 380, alignment: .trailing)
        }.disabled(model.busy)
        VStack(spacing: 12) {
          if let source = model.source {
            let isImage = ImageConverter.recognizes(source)
            let isAudio = model.makesAudio(from: source)
            Image(
              systemName: model.busy
                ? (isImage ? "photo" : isAudio ? "waveform" : "film")
                : model.output == nil ? "exclamationmark.triangle" : "checkmark.circle.fill"
            )
            .font(.system(size: 36)).foregroundStyle(
              model.busy ? Color.blue : model.output == nil ? .orange : .green)
            Text((model.output ?? source).lastPathComponent).font(.headline).lineLimit(1)
              .truncationMode(.middle)
            if model.busy {
              if isImage {
                ProgressView("Converting to \(model.imageFormat.rawValue)…")
              } else {
                ProgressView(value: model.progress).frame(maxWidth: 340)
                Text("Converting to \(isAudio ? model.audioFormat.rawValue : "MP4") · \(Int(model.progress * 100))%")
                  .monospacedDigit()
              }
              Button("Cancel") { model.cancel() }.secondaryAction()
            } else if let output = model.output {
              Text(
                "\(ConverterModel.bytes(source).fileSize) → \(ConverterModel.bytes(output).fileSize)"
              ).foregroundStyle(.secondary)
              HStack {
                Button("Show in Finder") {
                  NSWorkspace.shared.activateFileViewerSelecting([output])
                }.primaryAction()
                SendToMenu(.files([output])).fixedSize()
                Button("Convert Another") { model.reset() }.secondaryAction()
              }
            } else {
              Text(model.error ?? "").foregroundStyle(.secondary).multilineTextAlignment(.center)
              HStack {
                Button("Try Again") { model.start(source) }.primaryAction()
                Button("Choose Another") { model.reset() }.secondaryAction()
              }
            }
          } else {
            ConverterArtwork(active: hovering, format: model.imageFormat)
            Text(hovering ? "Release to convert" : "Drop an image, video or audio file here").font(
              .title2.bold())
            Text("HEIC, JPG, PNG, WebP, MOV, MP4, MP3, WAV and more").foregroundStyle(.secondary)
            Button("Choose File…") { model.choose(folderOnly: false) }.primaryAction().controlSize(
              .large)
          }
        }.padding(20).frame(maxWidth: .infinity, minHeight: 254)
          .background(
            .teal.opacity(hovering ? 0.14 : 0.045), in: RoundedRectangle(cornerRadius: 20)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 20).strokeBorder(
              hovering ? Color.teal : .secondary.opacity(0.35),
              style: StrokeStyle(lineWidth: 1.5, dash: [5, 5])
            ).allowsHitTesting(false)
          )
          .animation(reduceMotion ? nil : .spring(duration: 0.28), value: hovering)
          .dropDestination(for: URL.self) { urls, _ in
            guard !model.busy, urls.count == 1, let url = urls.first, url.isFileURL else {
              return false
            }
            model.start(url)
            return true
          } isTargeted: {
            hovering = $0 && !model.busy
          }
        HStack {
          Label(model.folder?.path ?? "Same folder as original", systemImage: "folder").lineLimit(1)
            .truncationMode(.middle)
          Spacer()
          if model.folder != nil { Button("Reset") { model.folder = nil }.buttonStyle(.borderless) }
          Button("Change…") { model.choose(folderOnly: true) }.secondaryAction()
        }.disabled(model.busy)
        Toggle(isOn: Binding(get: { !wheelDisabled }, set: { wheelDisabled = !$0 })) {
          Text("Quick conversion wheel")
          Text(
            "While dragging an image or video, hold ⌥ or shake left and right. Drop on a preset to convert."
          )
        }.toggleStyle(.switch).frame(maxWidth: .infinity, alignment: .leading)
        WatchedFoldersView()
        Text("Keeps the original. Images retain their dimensions.").font(.callout)
          .foregroundStyle(.secondary)
      }.padding(.horizontal, 28).padding(.vertical, 18)
    }
  }
}

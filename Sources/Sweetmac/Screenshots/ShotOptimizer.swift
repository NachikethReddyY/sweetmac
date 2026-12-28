import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class ShotJob: ObservableObject, Identifiable {
  let id = UUID()
  let source: URL
  let movie: Bool
  let originalBytes: Int64
  let folder: URL
  let converter = ConverterModel()
  @Published var format: String
  @Published var size = VideoSize.full
  @Published var output: URL?
  @Published var status = "Queued"
  @Published var pending = true
  @Published var reverted = false
  var automatic: Bool
  /// Suggested name for an edited image that has no file of its own yet.
  var saveName: String?
  var current: URL { output ?? source }
  var formats: [String] { movie ? ["MP4", "MOV"] : Self.imageFormats }
  /// Screenshots stay in formats every app and site accepts.
  static let imageFormats = [ImageFormat.png.rawValue, ImageFormat.jpg.rawValue]

  init(source: URL, folder: URL, preferred: String) {
    self.source = source
    self.folder = folder
    originalBytes = ConverterModel.bytes(source)
    movie = !ImageConverter.recognizes(source)
    let choices = movie ? ["MP4", "MOV"] : Self.imageFormats
    automatic = !choices.contains(preferred)
    let fallback = movie ? "MP4" : (["jpg","jpeg","heic"].contains(source.pathExtension.lowercased()) ? "JPG" : "PNG")
    format = automatic ? fallback : preferred
  }

  func start(done: @escaping () -> Void) {
    status = "Optimizing…"
    do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]) }
    catch { status = error.localizedDescription; pending = false; done(); return }
    converter.folder = folder
    converter.size = size
    converter.movieType = format == "MOV" ? .mov : .mp4
    converter.imageFormat = ImageFormat(rawValue: format) ?? .png
    converter.compact = !movie
    converter.start(source) { [self] url, error in
      defer { pending = false; done() }
      guard !reverted else {
        if let url { try? FileManager.default.removeItem(at: url) }
        return
      }
      guard let url else { status = error ?? "Original"; return }
      let bytes = ConverterModel.bytes(url)
      // Never swap in a bigger file of the same kind.
      let same = UTType(filenameExtension: url.pathExtension) == UTType(filenameExtension: source.pathExtension)
      if (automatic || same) && bytes >= originalBytes {
        try? FileManager.default.removeItem(at: url)
        status = "Original is smaller"
      } else {
        output = url
        let percent = Int(100 * Double(originalBytes - bytes) / Double(max(1,originalBytes)))
        status = percent > 0 ? "\(bytes.fileSize) · \(percent)% smaller" : bytes.fileSize
      }
    }
  }

  func revert() {
    reverted = true
    converter.cancel()
    pending = false
    status = "Original"
    output = nil
  }

  @discardableResult func save() -> URL? {
    let panel = NSSavePanel()
    let file = current
    panel.nameFieldStringValue = (saveName ?? file.deletingPathExtension().lastPathComponent + " (copy)") + "." + file.pathExtension
    if let type = UTType(filenameExtension: file.pathExtension) { panel.allowedContentTypes = [type] }
    NSApp.activate(ignoringOtherApps: true)
    guard panel.runModal() == .OK, let url = panel.url,
      url.standardizedFileURL != source.standardizedFileURL else { return nil }
    do {
      let temporary = url.deletingLastPathComponent().appendingPathComponent(".sweetmac-" + UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: temporary) }
      try FileManager.default.copyItem(at: file, to: temporary)
      if FileManager.default.fileExists(atPath: url.path) {
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
      } else { try FileManager.default.moveItem(at: temporary, to: url) }
      return url
    } catch { status = error.localizedDescription; return nil }
  }
}

@MainActor final class ShotOptimizer: ObservableObject {
  static let shared = ShotOptimizer()
  @Published private(set) var jobs: [ShotJob] = []
  @Published var error: String?
  private var active: ShotJob?
  private let root = FileManager.default.temporaryDirectory.appendingPathComponent("Sweetmac-Optimize-" + UUID().uuidString)
  private var watcher: DispatchSourceFileSystemObject?
  private var known = Set<URL>()
  private var debounce: Task<Void,Never>?
  private var enabled = false

  func configure(_ enabled: Bool) {
    self.enabled = enabled
    watchDownloads(UserDefaults.standard.bool(forKey: "shotDownloads"))
    if !enabled { clean() }
  }

  func clean() {
    watcher?.cancel()
    watcher = nil
    debounce?.cancel()
    for job in jobs { job.revert() }
    jobs.removeAll()
    try? FileManager.default.removeItem(at: root)
  }

  @discardableResult func add(_ url: URL, manual: Bool = false) -> ShotJob? {
    guard manual || !UserDefaults.standard.bool(forKey: "shotSkipOptimize") else { return nil }
    guard url.isFileURL, let type = UTType(filenameExtension: url.pathExtension),
      type.conforms(to: .image) || type.conforms(to: .movie),
      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
    if let job = jobs.first(where: { $0.source == url }) { return job }
    let key = type.conforms(to: .movie) ? "shotVideoFormat" : "shotImageFormat"
    let job = ShotJob(source: url, folder: root.appendingPathComponent(UUID().uuidString),
      preferred: UserDefaults.standard.string(forKey: key) ?? "Auto")
    jobs.insert(job, at: 0)
    runNext()
    return job
  }

  /// Writes an image that has no file yet. It is removed on quit.
  func stage(_ data: Data, name: String) throws -> URL {
    let folder = root.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let url = folder.appendingPathComponent(name + ".png")
    try data.write(to: url)
    return url
  }

  /// Queues an edited image. Returns nil when auto-optimize is off.
  func add(_ data: Data, name: String) throws -> ShotJob? {
    guard !UserDefaults.standard.bool(forKey: "shotSkipOptimize") else { return nil }
    let job = add(try stage(data, name: name))
    job?.saveName = name
    return job
  }

  func optimize(_ job: ShotJob) {
    guard !job.converter.busy else { return }
    job.automatic = false
    job.output = nil
    job.reverted = false
    job.status = "Queued"
    job.pending = true
    runNext()
  }

  /// Queues a file whose contents changed since it was last added.
  func replace(_ url: URL) {
    if let old = jobs.first(where: { $0.source == url }) { remove(old) }
    add(url)
  }

  func remove(_ job: ShotJob) {
    job.revert()
    jobs.removeAll { $0 === job }
    try? FileManager.default.removeItem(at: job.folder)
  }

  private func runNext() {
    guard active == nil, let next = jobs.last(where: { $0.pending }) else { return }
    active = next
    next.start { [weak self] in
      self?.active = nil
      self?.runNext()
    }
  }

  /// Keeps a file Sweetmac saves into Downloads from being optimized again.
  func ignore(_ url: URL) { known.insert(url) }

  func watchDownloads(_ on: Bool) {
    watcher?.cancel()
    watcher = nil
    debounce?.cancel()
    error = nil
    guard on, enabled, !UserDefaults.standard.bool(forKey: "shotSkipOptimize"),
      let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
    do { known = try contents(folder) } catch { self.error = error.localizedDescription; return }
    let fd = open(folder.path, O_EVTONLY)
    guard fd >= 0 else { error = "Can’t read Downloads."; return }
    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write,.rename], queue: .main)
    source.setCancelHandler { close(fd) }
    source.setEventHandler { [weak self] in
      self?.debounce?.cancel()
      self?.debounce = Task { @MainActor [weak self] in
        do {
          try await Task.sleep(for: .seconds(1))
          guard let self else { return }
          let latest = try contents(folder)
          let added = latest.subtracting(known)
          known = latest
          for url in added where !url.lastPathComponent.contains(" (copy).") {
            let info = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard info?.isSymbolicLink == false else { continue }
            add(url)
          }
        } catch is CancellationError {} catch { self?.error = error.localizedDescription }
      }
    }
    watcher = source
    source.resume()
  }

  private func contents(_ folder: URL) throws -> Set<URL> {
    Set(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles))
  }
}

struct ShotOptimizeView: View {
  @ObservedObject var optimizer = ShotOptimizer.shared
  @AppStorage("shotSkipOptimize") private var skip = false
  @AppStorage("shotDownloads") private var downloads = false
  @AppStorage("shotImageFormat") private var image = "Auto"
  @AppStorage("shotVideoFormat") private var movie = "Auto"
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Toggle("Auto-optimize", isOn: Binding(get: { !skip }, set: { skip = !$0 })).fixedSize()
        Toggle("Watch new Downloads", isOn: $downloads).disabled(skip).fixedSize()
        Spacer(minLength: 8)
        Button("Add Files…") {
          let panel = NSOpenPanel()
          panel.allowedContentTypes = [.image,.movie]
          panel.allowsMultipleSelection = true
          if panel.runModal() == .OK { for url in panel.urls { optimizer.add(url, manual: true) } }
        }
      }
      HStack {
        Picker("Images", selection: $image) {
          ForEach(["Auto"] + ShotJob.imageFormats, id: \.self) { Text($0) }
        }
        Picker("Videos", selection: $movie) {
          ForEach(["Auto","MP4","MOV"], id: \.self) { Text($0) }
        }
      }
      Text("Auto keeps the original format and the smaller file. PNG uses up to 256 colors; photos stay in full color. Optimized copies last until quit. Save or drag one to keep it. Originals stay untouched.")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if let error = optimizer.error { Text(error).foregroundStyle(.red) }
      Divider()
      if optimizer.jobs.isEmpty {
        ContentUnavailableView("Drop images or videos here", systemImage: "arrow.down.doc",
          description: Text("New screenshots and recordings appear here when auto-optimize is on."))
      } else {
        ScrollView {
          LazyVStack(spacing: 12) {
            ForEach(optimizer.jobs) { job in
              ShotJobRow(job: job)
              Divider()
            }
          }
        }
      }
    }.padding(.horizontal, 24).padding(.vertical, 12)
      // An image format that is no longer offered means Auto.
      .onAppear { if !ShotJob.imageFormats.contains(image) { image = "Auto" } }
      .onChange(of: downloads) { _, on in optimizer.watchDownloads(on) }
      .onChange(of: skip) { _, _ in optimizer.watchDownloads(downloads) }
      .dropDestination(for: URL.self) { urls, _ in
        !urls.compactMap { optimizer.add($0, manual: true) }.isEmpty
      }
  }
}

struct ShotJobRow: View {
  @ObservedObject var job: ShotJob
  var body: some View {
    HStack {
      Image(nsImage: NSWorkspace.shared.icon(forFile: job.current.path)).resizable().frame(width: 36,height: 36)
        .onDrag { NSItemProvider(object: job.current as NSURL) }
      VStack(alignment: .leading, spacing: 5) {
        Text(job.source.lastPathComponent).lineLimit(1).truncationMode(.middle)
        Text(job.originalBytes.fileSize + " → " + job.status).font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        HStack {
          Picker("Format", selection: $job.format) {
            ForEach(job.formats, id: \.self) { Text($0) }
          }.labelsHidden().fixedSize()
          if job.movie {
            Picker("Resolution", selection: $job.size) {
              ForEach(VideoSize.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden().fixedSize()
          }
          Button("Optimize") { ShotOptimizer.shared.optimize(job) }
        }.disabled(job.pending)
      }
      Spacer()
      if job.pending || job.output != nil {
        Button(job.pending ? "Cancel" : "Revert to Original") { job.revert() }
      }
      Button("Save…") { job.save() }.disabled(job.pending)
      ShareLink(item: job.current).labelStyle(.iconOnly)
      Button { ShotOptimizer.shared.remove(job) } label: { Image(systemName: "xmark") }
        .buttonStyle(.plain).help("Remove from list")
    }.controlSize(.small)
  }
}

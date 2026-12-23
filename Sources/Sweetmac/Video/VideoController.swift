import AppKit
import Combine

struct VideoDownload: Identifiable, Equatable {
  enum State: Equatable {
    case starting
    case downloading(Double, speed: String)
    case finishing
    case done(URL)
    case failed(String)
    case cancelled
  }

  let id = UUID()
  let link: URL
  let quality: VideoQuality
  var title: String
  var state = State.starting

  var active: Bool {
    switch state {
    case .starting, .downloading, .finishing: true
    case .done, .failed, .cancelled: false
    }
  }
}

/// Splits a stream of bytes into lines, keeping the unfinished one for next time.
struct LineBuffer {
  private var rest = Data()

  mutating func add(_ data: Data) -> [String] {
    rest += data
    var lines: [String] = []
    while let end = rest.firstIndex(where: { $0 == 10 || $0 == 13 }) {
      lines.append(String(decoding: rest[rest.startIndex..<end], as: UTF8.self))
      rest = Data(rest[rest.index(after: end)...])
    }
    return lines.filter { !$0.isEmpty }
  }
}

@MainActor final class VideoController: ObservableObject {
  static let shared = VideoController()

  @Published private(set) var downloads: [VideoDownload] = []
  @Published private(set) var tools = VideoTools.find()
  @Published private(set) var installing = false
  @Published var problem: String?
  @Published private(set) var preview: VideoPreview?
  private var looking: Task<Void, Never>?
  @Published var quality: VideoQuality { didSet { defaults.set(quality.rawValue, forKey: "videoQuality") } }
  @Published var folder: URL { didSet { defaults.set(folder.path, forKey: "videoFolder") } }

  private let defaults = UserDefaults.standard
  private var processes: [UUID: Process] = [:]
  private var observation: AnyCancellable?

  init() {
    quality = defaults.string(forKey: "videoQuality").flatMap(VideoQuality.init(rawValue:)) ?? .full
    folder =
      defaults.string(forKey: "videoFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
      ?? DockFiles.home.appendingPathComponent("Downloads", isDirectory: true)
  }

  func observe() {
    observation = UtilityStore.shared.$installations
      .map { $0["video"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] on in if on { self?.unpack() } else { self?.cancelAll() } }
  }

  func refreshTools() { tools = .find() }

  /// Sets up the yt-dlp that came with the app, away from the main thread.
  func unpack() {
    guard !installing, let archive = VideoInstaller.bundled else { return }
    installing = true
    Task {
      do {
        try await Task.detached { try VideoInstaller.unpackBundled(archive) }.value
      } catch { problem = "Couldn’t set up yt-dlp. \(error.localizedDescription)" }
      installing = false
      refreshTools()
    }
  }

  /// Shows what a link is as soon as it is in the field.
  func look(_ text: String) {
    let link = VideoCommand.link(text)
    guard link != preview?.link else { return }
    looking?.cancel()
    guard let link else {
      preview = nil
      return
    }
    preview = VideoPreview(link: link, thumbnail: VideoPreview.youTubeThumbnail(link))
    looking = Task {
      var found = await VideoPreview.quick(link)
      if found == nil && !Task.isCancelled { found = await VideoPreview.read(link, with: tools) }
      guard !Task.isCancelled, preview?.link == link else { return }
      if let found {
        preview = found
      } else {
        preview?.loading = false
        preview?.failed = true
      }
    }
  }

  func install() {
    guard !installing else { return }
    installing = true
    problem = nil
    Task {
      do { try await VideoInstaller.install() } catch {
        problem = "Couldn’t get yt-dlp. \(error.localizedDescription)"
      }
      installing = false
      refreshTools()
    }
  }

  /// The web address on the clipboard, if that is what is there.
  static func copiedLink() -> URL? {
    NSPasteboard.general.string(forType: .string).flatMap(VideoCommand.link)
  }

  @discardableResult func download(_ text: String) -> Bool {
    guard UtilityStore.shared.isEnabled(.video) else { return false }
    refreshTools()
    guard let link = VideoCommand.link(text) else {
      problem = "That isn’t a web address."
      return false
    }
    guard let downloader = tools.downloader else {
      problem = "Get yt-dlp first."
      return false
    }
    // The same video twice at once would write over itself.
    guard !downloads.contains(where: { $0.active && $0.link == link && $0.quality == quality }) else {
      return false
    }
    problem = nil
    let item = VideoDownload(link: link, quality: quality, title: link.absoluteString)
    downloads.insert(item, at: 0)
    run(item, with: downloader)
    return true
  }

  private func run(_ item: VideoDownload, with downloader: URL) {
    let process = Process()
    let output = Pipe()
    process.executableURL = downloader
    process.arguments = VideoCommand.arguments(for: item.link, quality: item.quality, folder: folder, tools: tools)
    process.standardOutput = output
    process.standardError = output
    process.standardInput = FileHandle.nullDevice
    var environment = ProcessInfo.processInfo.environment
    environment["PYTHONIOENCODING"] = "utf-8"
    process.environment = environment
    do { try process.run() } catch {
      return update(item.id) { $0.state = .failed(error.localizedDescription) }
    }
    processes[item.id] = process
    let id = item.id
    Thread.detachNewThread { [weak self] in
      var buffer = LineBuffer()
      while true {
        let data = output.fileHandleForReading.availableData
        if data.isEmpty { break }
        let lines = buffer.add(data).compactMap(VideoCommand.parse)
        if !lines.isEmpty { DispatchQueue.main.async { MainActor.assumeIsolated { self?.apply(lines, to: id) } } }
      }
      process.waitUntilExit()
      let status = process.terminationStatus
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.finished(id, status: status) } }
    }
  }

  private func update(_ id: UUID, _ change: (inout VideoDownload) -> Void) {
    if let index = downloads.firstIndex(where: { $0.id == id }) { change(&downloads[index]) }
  }

  private func apply(_ lines: [VideoCommand.Line], to id: UUID) {
    update(id) { item in
      guard item.active else { return }
      for line in lines {
        switch line {
        case .title(let title): item.title = title
        case .progress(let share, let speed):
          item.state = share >= 1 ? .finishing : .downloading(share, speed: speed)
        case .file(let path): item.state = .done(URL(fileURLWithPath: path))
        case .problem(let text): item.state = .failed(text)
        }
      }
    }
  }

  private func finished(_ id: UUID, status: Int32) {
    processes[id] = nil
    update(id) { item in
      guard item.active else { return }
      item.state = .failed("The download stopped (\(status)).")
    }
  }

  func cancel(_ id: UUID) {
    update(id) { if $0.active { $0.state = .cancelled } }
    processes[id]?.interrupt()
  }

  func cancelAll() { downloads.map(\.id).forEach(cancel) }

  func clear() { downloads.removeAll { !$0.active } }
}

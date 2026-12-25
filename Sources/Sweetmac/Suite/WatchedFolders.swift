import Combine
import SwiftUI
import UniformTypeIdentifiers

/// A folder whose new pictures are converted as they arrive.
struct WatchedFolder: Codable, Identifiable, Equatable {
  var id = UUID()
  let path: String
  var format: String
  var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
  var output: ImageFormat { ImageFormat(rawValue: format) ?? .jpg }

  /// What a folder holds: each visible file's path and its number on the disk.
  typealias Listing = [String: UInt64]

  static func listing(_ folder: URL) throws -> Listing {
    let files = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    return files.reduce(into: [:]) { found, file in
      let facts = try? FileManager.default.attributesOfItem(atPath: file.path)
      guard facts?[.type] as? FileAttributeType == .typeRegular else { return }
      found[file.path] = (facts?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
    }
  }

  /// Files that are really new. One that was renamed keeps its number, and one that an app saved
  /// again keeps its path, so neither counts.
  static func added(from old: Listing, to new: Listing) -> [URL] {
    let numbers = Set(old.values)
    return new.filter { old[$0.key] == nil && !numbers.contains($0.value) }.keys.sorted()
      .map { URL(fileURLWithPath: $0) }
  }

  /// A picture not already in the format wanted. Copies made here are, so they never go round again.
  static func converts(_ file: URL, to format: ImageFormat) -> Bool {
    guard ImageConverter.recognizes(file), let type = UTType(filenameExtension: file.pathExtension) else { return false }
    return !type.conforms(to: format.type)
  }
}

@MainActor final class WatchedFolders: ObservableObject {
  static let shared = WatchedFolders()
  private static let key = "watchedFolders"

  @Published private(set) var folders: [WatchedFolder]
  /// Folders that can’t be watched just now, such as one on a drive that isn’t connected.
  @Published private(set) var problems: [UUID: String] = [:]

  private struct Watch {
    let source: DispatchSourceFileSystemObject
    var known: WatchedFolder.Listing
    var look: Task<Void, Never>?
  }
  private var watches: [UUID: Watch] = [:]
  private var queue: [(file: URL, folder: UUID)] = []
  private var converting: Task<Void, Never>?
  private let converter = ConverterModel()
  private let defaults: UserDefaults
  private var observation: AnyCancellable?
  private var mounted: NSObjectProtocol?
  private var enabled = false

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    folders = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([WatchedFolder].self, from: $0) } ?? []
  }

  func observe() {
    observation = UtilityStore.shared.$installations
      .map { $0["converter"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] on in self?.setEnabled(on) }
    mounted = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didMountNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.retry() } }
  }

  func setEnabled(_ on: Bool) {
    guard on != enabled else { return }
    enabled = on
    if on {
      folders.forEach(start)
    } else {
      folders.forEach { stop($0.id) }
      queue = []
      converting?.cancel()
      converter.cancel()
      problems = [:]
    }
  }

  func add(_ url: URL, format: ImageFormat = .jpg) {
    let path = url.standardizedFileURL.path
    guard !folders.contains(where: { $0.path == path }) else { return }
    let folder = WatchedFolder(path: path, format: format.rawValue)
    folders.append(folder)
    save()
    if enabled { start(folder) }
  }

  func remove(_ id: UUID) {
    stop(id)
    problems[id] = nil
    queue.removeAll { $0.folder == id }
    folders.removeAll { $0.id == id }
    save()
  }

  func set(_ format: ImageFormat, for id: UUID) {
    guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
    folders[index].format = format.rawValue
    save()
  }

  private func save() { defaults.set(try? JSONEncoder().encode(folders), forKey: Self.key) }

  // MARK: Watching

  private func retry() {
    guard enabled else { return }
    folders.filter { problems[$0.id] != nil }.forEach(start)
  }

  private func start(_ folder: WatchedFolder) {
    stop(folder.id)
    let id = folder.id
    guard let known = try? WatchedFolder.listing(folder.url), case let file = open(folder.path, O_EVTONLY), file >= 0 else {
      problems[id] = "Can’t read this folder."
      return
    }
    problems[id] = nil
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: file, eventMask: [.write, .delete, .rename, .revoke], queue: .main)
    source.setCancelHandler { close(file) }
    source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.changed(id) } }
    watches[id] = Watch(source: source, known: known)
    source.resume()
  }

  private func stop(_ id: UUID) {
    watches[id]?.look?.cancel()
    watches[id]?.source.cancel()
    watches[id] = nil
  }

  /// Several files often land together, so look once things have been quiet for a second.
  private func changed(_ id: UUID) {
    watches[id]?.look?.cancel()
    watches[id]?.look = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled else { return }
      self?.look(id)
    }
  }

  private func look(_ id: UUID) {
    guard let folder = folders.first(where: { $0.id == id }), let known = watches[id]?.known else { return }
    guard let now = try? WatchedFolder.listing(folder.url) else {
      stop(id)
      problems[id] = "This folder was moved or deleted."
      return
    }
    watches[id]?.known = now
    queue += WatchedFolder.added(from: known, to: now)
      .filter { WatchedFolder.converts($0, to: folder.output) }.map { ($0, id) }
    work()
  }

  // MARK: Converting

  private func work() {
    guard converting == nil, !queue.isEmpty else { return }
    converting = Task { [weak self] in
      while let self, !Task.isCancelled, !self.queue.isEmpty {
        let next = self.queue.removeFirst()
        guard let folder = self.folders.first(where: { $0.id == next.folder }), await Self.settled(next.file),
          !Task.isCancelled
        else { continue }
        await self.convert(next.file, to: folder.output)
      }
      guard let self else { return }
      self.converting = nil
      if self.enabled { self.work() }
    }
  }

  private func convert(_ file: URL, to format: ImageFormat) async {
    converter.imageFormat = format
    let (output, problem) = await withCheckedContinuation { done in
      converter.start(file) { done.resume(returning: ($0, $1)) }
    }
    if output != nil {
      ScreenshotController.shared.notify("Converted “\(file.lastPathComponent)” to \(format.rawValue)")
    } else if problem != nil {
      ScreenshotController.shared.notify("Couldn’t convert “\(file.lastPathComponent)”")
    }
  }

  /// Waits for a file that is still being written. Gives up after two minutes, or if it goes away.
  private static func settled(_ file: URL) async -> Bool {
    var last: Int64 = -1
    for _ in 0..<120 {
      guard FileManager.default.fileExists(atPath: file.path), !Task.isCancelled else { return false }
      let facts = try? FileManager.default.attributesOfItem(atPath: file.path)
      let size = (facts?[.size] as? NSNumber)?.int64Value ?? 0
      if size > 0, size == last { return true }
      last = size
      try? await Task.sleep(for: .seconds(1))
    }
    return false
  }
}

/// On the Converter page.
struct WatchedFoldersView: View {
  @ObservedObject var watched = WatchedFolders.shared

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Watched folders")
          Text("New pictures in these folders get a converted copy beside them.")
            .font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Button("Add Folder…", action: choose).secondaryAction()
      }
      ForEach(watched.folders) { folder in
        HStack(spacing: 10) {
          Image(systemName: "folder").foregroundStyle(.secondary)
          VStack(alignment: .leading, spacing: 1) {
            Text((folder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
            if let problem = watched.problems[folder.id] { Text(problem).font(.caption).foregroundStyle(.red) }
          }
          Spacer()
          Picker("Convert to", selection: Binding(get: { folder.output }, set: { watched.set($0, for: folder.id) })) {
            ForEach(ImageFormat.allCases) { Text($0.rawValue).tag($0) }
          }.labelsHidden().fixedSize()
          Button("Stop Watching", systemImage: "minus.circle") { watched.remove(folder.id) }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Stop watching")
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func choose() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.prompt = "Watch"
    if panel.runModal() == .OK, let url = panel.url { watched.add(url) }
  }
}

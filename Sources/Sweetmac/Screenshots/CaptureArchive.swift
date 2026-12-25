import AVFoundation
import Combine
import SwiftUI

struct ShotFile: Identifiable, Equatable {
  let url: URL
  let date: Date
  var id: URL { url }
  var movie: Bool { ["mov", "mp4", "m4v"].contains(url.pathExtension.lowercased()) }
  var name: String { url.deletingPathExtension().lastPathComponent }

  /// The capture type at the start of the file name, before the date.
  var kind: String {
    guard let date = name.range(of: #" \d{4}-\d{2}-\d{2}T"#, options: .regularExpression) else {
      return movie ? "Recording" : "Screenshot"
    }
    return String(name[..<date.lowerBound])
  }

  /// Pixel size of an image, or length of a recording.
  func detail() async -> String {
    if movie {
      guard let time = try? await AVURLAsset(url: url).load(.duration).seconds, time.isFinite
      else { return "" }
      return Duration.seconds(time).formatted(.time(pattern: .minuteSecond))
    }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = info[kCGImagePropertyPixelWidth] as? Int,
      let height = info[kCGImagePropertyPixelHeight] as? Int
    else { return "" }
    return "\(width) × \(height)"
  }

  func thumbnail(size: Int = 440) async -> CGImage? {
    if movie {
      let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: size, height: size)
      return try? await generator.image(at: .zero).image
    }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: size,
    ] as CFDictionary)
  }
}

@MainActor final class CaptureArchive: ObservableObject {
  static let shared = CaptureArchive(folder: FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".sweet/screenshots", isDirectory: true))
  let folder: URL
  @Published private(set) var files: [ShotFile] = []
  @Published var error: String?
  /// Text recognized in each image, by file name, so search can find what a capture shows.
  @Published private(set) var text: [String: String] = [:]
  private var indexing: Task<Void, Never>?
  private var indexFile: URL { folder.appendingPathComponent(".text.json") }
  private let fm = FileManager.default
  init(folder: URL) {
    self.folder = folder
    if let data = try? Data(contentsOf: indexFile) {
      text = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }
    reload()
  }

  /// Reads new images one at a time in the background.
  func index() {
    guard indexing == nil else { return }
    indexing = Task {
      defer { indexing = nil }
      // Captures can arrive or be trashed while this runs.
      while let file = files.first(where: { !$0.movie && text[$0.url.lastPathComponent] == nil }) {
        let url = file.url
        let found = await Task.detached(priority: .utility) {
          (try? await ShotRecognition.readFile(url)) ?? ""
        }.value
        guard fm.fileExists(atPath: url.path) else {
          reload()
          continue
        }
        text[url.lastPathComponent] = found
        saveIndex()
      }
    }
  }

  private func saveIndex() {
    guard fm.fileExists(atPath: folder.path), let data = try? JSONEncoder().encode(text) else { return }
    try? data.write(to: indexFile, options: .atomic)
    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: indexFile.path)
  }

  func reload() {
    guard fm.fileExists(atPath: folder.path) else { files = []; return }
    do {
      let keys: Set<URLResourceKey> = [.creationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
      let contents = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
        options: .skipsHiddenFiles)
      files = contents.compactMap { url -> ShotFile? in
        guard ["png", "mov", "mp4", "m4v"].contains(url.pathExtension.lowercased()),
          let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
          values.isSymbolicLink != true, let date = values.creationDate else { return nil }
        return ShotFile(url: url, date: date)
      }.sorted { $0.date > $1.date }
      // Forget the text of captures that are gone.
      let names = Set(files.map(\.url.lastPathComponent))
      if text.keys.contains(where: { !names.contains($0) }) {
        text = text.filter { names.contains($0.key) }
        saveIndex()
      }
    } catch { self.error = error.localizedDescription }
  }

  private func destination(_ prefix: String, _ ext: String) throws -> URL {
    try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let stamp = Date().formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
    return folder.appendingPathComponent("\(prefix) \(stamp) \(UUID().uuidString.prefix(6)).\(ext)")
  }

  @discardableResult func archive(_ data: Data, kind: String) throws -> URL {
    let url = try destination(kind, "png")
    try data.write(to: url, options: .atomic)
    files.insert(ShotFile(url: url, date: Date()), at: 0)
    return url
  }

  func archiveMovie(_ source: URL) throws -> URL {
    let url = try destination("Recording", source.pathExtension)
    try fm.moveItem(at: source, to: url)
    files.insert(ShotFile(url: url, date: Date()), at: 0)
    return url
  }

  func trash(_ items: [ShotFile]) {
    do {
      for item in items where files.contains(item) {
        try fm.trashItem(at: item.url, resultingItemURL: nil)
      }
    } catch { self.error = error.localizedDescription }
    reload()
  }
}

struct CaptureHistoryView: View {
  @ObservedObject var history = CaptureArchive.shared
  @State private var query = ""
  @State private var filter = 0
  @State private var clearing = false
  private var results: [ShotFile] {
    history.files.filter { file in
      (filter == 0 || file.movie == (filter == 2)) &&
      (query.isEmpty || file.name.localizedStandardContains(query) ||
        file.date.formatted().localizedStandardContains(query))
    }
  }

  var body: some View {
    VStack(spacing: 12) {
      HStack {
        TextField("Search by name or date", text: $query).textFieldStyle(.roundedBorder)
        Picker("Type", selection: $filter) {
          Text("All").tag(0)
          Text("Images").tag(1)
          Text("Recordings").tag(2)
        }.labelsHidden().fixedSize()
        Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.open(history.folder) }
          .labelStyle(.iconOnly).disabled(history.files.isEmpty).help("Show in Finder")
        Button("Clear History…") { clearing = true }.disabled(history.files.isEmpty)
      }
      if let error = history.error { Text(error).foregroundStyle(.red) }
      if results.isEmpty {
        ContentUnavailableView(history.files.isEmpty ? "No captures yet" : "No matches",
          systemImage: "clock.arrow.circlepath",
          description: Text(history.files.isEmpty ? "Your screenshots and recordings appear here." : "Try another name or date."))
      } else {
        ScrollView {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 14)], spacing: 18) {
            ForEach(results) { file in
              ShotTile(file: file) { history.trash([file]) }
            }
          }.padding(.vertical, 4)
        }
      }
    }.padding(.horizontal, 24).padding(.vertical, 12)
      .onAppear { history.reload() }
      .alert("Move all captures to Trash?", isPresented: $clearing) {
        Button("Cancel", role: .cancel) {}
        Button("Move All to Trash", role: .destructive) { history.trash(history.files) }
      } message: { Text("This includes screenshots and recordings hidden by your search or filter.") }
  }
}

struct ShotTile: View {
  let file: ShotFile
  let trash: () -> Void
  @State private var thumbnail: CGImage?
  private let controller = ScreenshotController.shared
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button { controller.restore(file) } label: {
        ZStack {
          RoundedRectangle(cornerRadius: 10).fill(.quaternary)
          if let thumbnail {
            Image(decorative: thumbnail, scale: 1).resizable().scaledToFit().padding(6)
          }
          if file.movie { Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.white).shadow(radius: 4) }
        }.frame(height: 112).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel("Open " + file.name)
        .onDrag { NSItemProvider(contentsOf: file.url) ?? NSItemProvider(object: file.url as NSURL) }
      HStack {
        Text(file.date, format: .dateTime.month().day().hour().minute().second()).font(.caption)
        Spacer()
        if !file.movie {
          Button("Copy", systemImage: "doc.on.doc") { controller.withImage(file.url) { controller.copy($0) } }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Copy")
        }
        Menu { actions } label: { Image(systemName: "ellipsis.circle") }
          .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
          .accessibilityLabel("Capture actions")
      }
    }.help(file.name).contextMenu { actions }
      .task(id: file.id) { thumbnail = await file.thumbnail() }
      .onDisappear { thumbnail = nil }
  }

  @ViewBuilder var actions: some View {
    Button(file.movie ? "Open Studio" : "Edit") { controller.restore(file) }
    if !file.movie {
      Button("Quick Access") { controller.restore(file, quick: true) }
      Button("Copy") { controller.withImage(file.url) { controller.copy($0) } }
      Button("Pin") { controller.withImage(file.url) { controller.pin($0) } }
      Button("Copy Text or QR Code") { controller.readFile(file.url) }
    }
    SendToMenu(.files([file.url]))
    ShareLink(item: file.url)
    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
    Divider()
    Button("Move to Trash", role: .destructive, action: trash)
  }
}

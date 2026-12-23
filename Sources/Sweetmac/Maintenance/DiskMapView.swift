import SwiftUI

@MainActor final class DiskMapModel: ObservableObject {
  static let shared = DiskMapModel()
  @Published private(set) var root: DiskNode?
  @Published private(set) var scanning = false
  @Published var path: [String] = []
  @Published var problem: String?
  private var task: Task<Void, Never>?

  func scan(_ folder: URL) {
    task?.cancel()
    scanning = true
    root = nil
    path = []
    task = Task {
      let work = Task.detached(priority: .userInitiated) { try DiskNode.scan(folder) }
      let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
      guard !Task.isCancelled else { return }
      root = try? result.get()
      scanning = false
    }
  }

  func stop() {
    task?.cancel()
    scanning = false
  }

  /// The folder being shown, following the path down from the scanned one.
  var shown: DiskNode? {
    path.reduce(root) { node, id in node?.children?.first { $0.id == id } ?? node }
  }

  func trash(_ node: DiskNode) {
    do {
      try FileManager.default.trashItem(at: node.url, resultingItemURL: nil)
      _ = root?.remove(node.id)
    } catch { problem = error.localizedDescription }
  }
}

private struct Tile {
  let rect: CGRect
  let node: DiskNode
  /// The item directly inside the shown folder that holds this one.
  let top: DiskNode
  let index: Int
}

struct DiskMapView: View {
  private enum Coloring: String, CaseIterable { case folder = "Folder", kind = "Type", age = "Age" }
  let folder: URL
  @ObservedObject private var model = DiskMapModel.shared
  @State private var coloring = Coloring.folder
  @State private var hovered: DiskNode?
  @State private var selected: DiskNode?
  @State private var trashing: DiskNode?

  private static let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .yellow, .indigo, .red, .mint]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(folder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
        Spacer()
        Picker("Color by", selection: $coloring) {
          ForEach(Coloring.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).fixedSize()
        if model.scanning {
          Button("Stop") { model.stop() }
        } else {
          Button(model.root == nil ? "Map Folder" : "Scan Again") { model.scan(folder) }.primaryAction()
        }
      }
      if let shown = model.shown, let root = model.root {
        HStack(spacing: 4) {
          Button(root.name) { model.path = [] }.buttonStyle(.link)
          ForEach(Array(model.path.enumerated()), id: \.element) { index, id in
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            Button(URL(fileURLWithPath: id).lastPathComponent) { model.path = Array(model.path.prefix(index + 1)) }
              .buttonStyle(.link)
          }
          Spacer()
          Text(shown.bytes.fileSize).monospacedDigit().foregroundStyle(.secondary)
        }.lineLimit(1)
        map(shown)
        footer
      } else {
        VStack(spacing: 10) {
          if model.scanning {
            ProgressView()
            Text("Measuring files…")
          } else {
            Image(systemName: "square.grid.3x3.square").font(.system(size: 48))
            Text("See every file as a tile sized by the space it takes.")
          }
        }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .onChange(of: model.path) { _, _ in
      selected = nil
      hovered = nil
    }
    .confirmationDialog(
      "Move “\(trashing?.name ?? "")” to Trash?",
      isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } }), presenting: trashing
    ) { node in
      Button("Move to Trash", role: .destructive) {
        selected = nil
        hovered = nil
        model.trash(node)
      }
    } message: { node in
      Text(
        "\(node.bytes.fileSize)\(node.children == nil ? "" : ", including everything inside this folder").\n\(node.url.path)")
    }
    .alert(
      "Couldn’t move to Trash",
      isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })
    ) {} message: { Text(model.problem ?? "") }
  }

  private func map(_ shown: DiskNode) -> some View {
    GeometryReader { space in
      let tiles = Self.tiles(shown, in: CGRect(origin: .zero, size: space.size))
      Canvas { context, _ in
        for tile in tiles {
          let shape = Path(tile.rect.insetBy(dx: 0.5, dy: 0.5))
          context.fill(shape, with: .color(color(tile)))
          if tile.rect.width > 60 && tile.rect.height > 22 {
            var clipped = context
            clipped.clip(to: shape)
            clipped.draw(
              Text(tile.node.name).font(.system(size: 10, weight: .medium)).foregroundStyle(.white),
              at: CGPoint(x: tile.rect.minX + 4, y: tile.rect.minY + 3), anchor: .topLeading)
          }
        }
        if let mark = selected ?? hovered, let tile = tiles.first(where: { $0.node.id == mark.id }) {
          context.stroke(Path(tile.rect.insetBy(dx: 1, dy: 1)), with: .color(.white), lineWidth: 2.5)
        }
      }
      .onContinuousHover { phase in
        if case .active(let point) = phase {
          hovered = tiles.first { $0.rect.contains(point) }?.node
        } else {
          hovered = nil
        }
      }
      // A click picks a tile. A double click opens the folder it sits in.
      .onTapGesture(count: 2) { point in
        guard let tile = tiles.first(where: { $0.rect.contains(point) }), tile.top.children != nil else { return }
        model.path.append(tile.top.id)
      }
      .simultaneousGesture(SpatialTapGesture().onEnded { tap in
        selected = tiles.first { $0.rect.contains(tap.location) }?.node
      })
      .accessibilityLabel("Treemap of \(shown.name)")
    }
    .clipShape(RoundedRectangle(cornerRadius: 8))
  }

  @ViewBuilder private var footer: some View {
    let node = selected ?? hovered
    HStack {
      if let node {
        Text(node.isGroup ? "\(node.name) in \(node.url.path)" : node.url.path)
          .lineLimit(1).truncationMode(.middle)
        Text(node.bytes.fileSize).monospacedDigit().foregroundStyle(.secondary)
      } else {
        Text("Click a tile to select it. Double-click to go into its folder.").foregroundStyle(.secondary)
      }
      Spacer()
      if let node = selected, !node.isGroup {
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
        Button("Open") { NSWorkspace.shared.open(node.url) }
        Button("Move to Trash…", role: .destructive) { trashing = node }
      }
    }.font(.callout).frame(height: 24)
  }

  /// Folders are divided further while their tiles are large enough to see.
  private static func tiles(_ shown: DiskNode, in rect: CGRect) -> [Tile] {
    var result: [Tile] = []
    func divide(_ node: DiskNode, _ rect: CGRect, top: DiskNode?, index: Int) {
      let children = node.children ?? []
      for (position, (child, frame)) in zip(children, Treemap.layout(children.map { Double($0.bytes) }, in: rect)).enumerated() {
        guard frame.width >= 1, frame.height >= 1 else { continue }
        if child.children?.isEmpty == false && frame.width > 8 && frame.height > 8 {
          divide(child, frame.insetBy(dx: 1, dy: 1), top: top ?? child, index: top == nil ? position : index)
        } else {
          result.append(Tile(rect: frame, node: child, top: top ?? child, index: top == nil ? position : index))
        }
      }
    }
    divide(shown, rect, top: nil, index: 0)
    return result
  }

  private func color(_ tile: Tile) -> Color {
    if tile.node.isGroup { return .gray.opacity(0.55) }
    switch coloring {
    case .folder: return Self.palette[tile.index % Self.palette.count].opacity(0.78)
    case .kind:
      let kinds: [(Color, Set<String>)] = [
        (.pink, ["jpg", "jpeg", "png", "heic", "gif", "tiff", "webp", "psd", "raw"]),
        (.purple, ["mov", "mp4", "m4v", "mkv", "avi"]),
        (.orange, ["mp3", "m4a", "wav", "aif", "aiff", "flac"]),
        (.yellow, ["zip", "gz", "tar", "dmg", "pkg", "xz", "7z", "rar", "iso"]),
        (.blue, ["pdf", "doc", "docx", "pages", "key", "txt", "md", "xlsx", "numbers"]),
        (.green, ["swift", "js", "ts", "json", "c", "h", "o", "a", "dylib", "py", "rs"]),
      ]
      let ext = tile.node.url.pathExtension.lowercased()
      return (kinds.first { $0.1.contains(ext) }?.0 ?? .gray).opacity(0.8)
    case .age:
      // Warm for recent files, cool for ones untouched for two years.
      let days = max(0, -tile.node.modified.timeIntervalSinceNow / 86_400)
      return Color(hue: 0.02 + 0.58 * min(1, days / 730), saturation: 0.7, brightness: 0.8)
    }
  }
}

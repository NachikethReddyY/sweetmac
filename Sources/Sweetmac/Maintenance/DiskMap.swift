import Foundation

/// A folder or file and the space it takes on disk.
struct DiskNode: Identifiable, Sendable {
  let name: String
  let url: URL
  var bytes: Int64
  var modified: Date
  /// Nil for files. Small files are gathered into one entry to keep large scans light.
  var children: [DiskNode]?
  var isGroup = false
  var id: String { url.path + (isGroup ? "/…" : "") }

  static let smallest: Int64 = 256 * 1024

  static func scan(_ root: URL, smallest: Int64 = DiskNode.smallest) throws -> DiskNode {
    let keys: Set<URLResourceKey> = [
      .isDirectoryKey, .isSymbolicLinkKey, .isVolumeKey, .totalFileAllocatedSizeKey,
      .contentModificationDateKey,
    ]
    func walk(_ url: URL, modified: Date) throws -> DiskNode {
      try Task.checkCancellation()
      var node = DiskNode(name: url.lastPathComponent, url: url, bytes: 0, modified: modified, children: [])
      var rest: Int64 = 0
      var count = 0
      // A folder that can't be read counts as empty.
      let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))) ?? []
      for item in items {
        try autoreleasepool {
          guard let info = try? item.resourceValues(forKeys: keys), info.isSymbolicLink != true,
            info.isVolume != true
          else { return }
          let changed = info.contentModificationDate ?? .distantPast
          if info.isDirectory == true {
            let child = try walk(item, modified: changed)
            node.bytes += child.bytes
            if child.bytes > 0 { node.children?.append(child) }
          } else {
            let size = Int64(info.totalFileAllocatedSize ?? 0)
            node.bytes += size
            if size >= smallest {
              node.children?.append(DiskNode(name: item.lastPathComponent, url: item, bytes: size, modified: changed))
            } else {
              rest += size
              count += 1
            }
          }
        }
      }
      if rest > 0 {
        node.children?.append(
          DiskNode(name: "\(count) small files", url: url, bytes: rest, modified: modified, isGroup: true))
      }
      node.children?.sort { $0.bytes > $1.bytes }
      return node
    }
    return try walk(root.standardizedFileURL, modified: .distantPast)
  }

  /// Takes an item out of the tree and its size off every folder above it.
  mutating func remove(_ id: String) -> Int64 {
    guard var list = children else { return 0 }
    var removed: Int64 = 0
    if let index = list.firstIndex(where: { $0.id == id }) {
      removed = list.remove(at: index).bytes
    } else {
      for index in list.indices where id.hasPrefix(list[index].url.path + "/") {
        removed = list[index].remove(id)
        if removed > 0 { break }
      }
    }
    children = list
    bytes -= removed
    return removed
  }
}

/// Squarified treemap: areas follow the sizes and tiles stay close to square.
enum Treemap {
  /// Sizes must be in descending order. Returns one rectangle per size.
  static func layout(_ sizes: [Double], in rect: CGRect) -> [CGRect] {
    let total = sizes.reduce(0, +)
    guard total > 0, rect.width > 0, rect.height > 0 else { return sizes.map { _ in .zero } }
    let areas = sizes.map { $0 / total * rect.width * rect.height }
    var result: [CGRect] = []
    var free = rect
    var start = 0
    /// The longest side ratio in a row laid along a side of this length.
    func worst(_ row: ArraySlice<Double>, _ side: Double) -> Double {
      let sum = row.reduce(0, +)
      guard sum > 0, let low = row.last, let high = row.first, low > 0 else { return .infinity }
      return max(side * side * high / (sum * sum), sum * sum / (side * side * low))
    }
    while start < areas.count {
      let side = min(free.width, free.height)
      var end = start + 1
      while end < areas.count, worst(areas[start...end], side) <= worst(areas[start..<end], side) { end += 1 }
      let sum = areas[start..<end].reduce(0, +)
      let wide = free.width >= free.height
      let thickness = side > 0 ? sum / side : 0
      var offset = 0.0
      for area in areas[start..<end] {
        let length = sum > 0 ? area / sum * side : 0
        result.append(
          wide
            ? CGRect(x: free.minX, y: free.minY + offset, width: thickness, height: length)
            : CGRect(x: free.minX + offset, y: free.minY, width: length, height: thickness))
        offset += length
      }
      free =
        wide
        ? CGRect(x: free.minX + thickness, y: free.minY, width: max(0, free.width - thickness), height: free.height)
        : CGRect(x: free.minX, y: free.minY + thickness, width: free.width, height: max(0, free.height - thickness))
      start = end
    }
    return result
  }
}

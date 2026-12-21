import SwiftUI

struct StartupReport: Sendable {
  var folders = [String: Int64]()
  var files = 0
  var skipped = 0
  var total: Int64 { folders.values.reduce(0, +) }

  static func scan(root: URL = URL(fileURLWithPath: "/")) throws -> Self {
    let root = root.resolvingSymlinksInPath()
    var report = Self()
    let keys: Set<URLResourceKey> = [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .isVolumeKey,
    ]
    let excluded: Set<String> = [
      "/Volumes", "/System/Volumes", "/dev", "/Network", "/net", "/home", "/cores",
    ]
    guard
      let walker = FileManager.default.enumerator(
        at: root, includingPropertiesForKeys: Array(keys),
        options: [],
        errorHandler: { _, _ in
          report.skipped += 1
          return !Task.isCancelled
        })
    else {
      throw CocoaError(.fileReadNoPermission)
    }
    while let url = walker.nextObject() as? URL {
      try Task.checkCancellation()
      autoreleasepool {
        if excluded.contains(url.path) {
          walker.skipDescendants()
          return
        }
        guard let info = try? url.resourceValues(forKeys: keys) else {
          report.skipped += 1
          return
        }
        if info.isSymbolicLink == true { return }
        if info.isVolume == true {
          walker.skipDescendants()
          return
        }
        guard info.isRegularFile == true, let size = info.fileSize else { return }
        let components = url.pathComponents
        let folder =
          walker.level > 1 ? components[components.count - walker.level] : "Top-level files"
        report.folders[folder, default: 0] += Int64(size)
        report.files += 1
      }
    }
    try Task.checkCancellation()
    return report
  }
}

struct DiskAccessLink: View {
  var body: some View {
    Link(
      "Full Disk Access…",
      destination: URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
  }
}

struct StartupDiskView: View {
  @ObservedObject var model: CareModel
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Startup Disk").font(.headline)
        Spacer()
        DiskAccessLink()
        Button("Scan Startup Disk") { model.scanStartup() }.primaryAction().disabled(model.busy)
      }
      Text(
        "Read-only scan of local files. To include more protected folders, allow Sweetmac in Full Disk Access and reopen it. External volumes and symbolic links are excluded."
      ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if let report = model.startup {
        Text(
          "\(report.total.fileSize) across \(report.files) files · \(report.skipped) inaccessible entries"
        ).monospacedDigit()
        List(report.folders.keys.sorted { report.folders[$0]! > report.folders[$1]! }, id: \.self) {
          name in
          let size = report.folders[name] ?? 0
          HStack {
            Label(name, systemImage: "folder.fill").frame(width: 170, alignment: .leading)
            ProgressView(value: Double(size), total: Double(max(1, report.total)))
            Text(size.fileSize).monospacedDigit().frame(width: 95, alignment: .trailing)
          }
        }
        Text("Logical sizes may include shared data more than once.").foregroundStyle(.secondary)
          .font(.caption)
      }
    }
  }
}

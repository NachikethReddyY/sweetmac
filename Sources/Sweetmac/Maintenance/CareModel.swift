import SwiftUI

enum CarePage: String, CaseIterable, Identifiable {
  case overview = "Overview"
  case cleanup = "Cleanup"
  case storage = "Storage"
  case duplicates = "Duplicates"
  case updates = "Updates"
  case protection = "Protection"
  var id: String { rawValue }
  var symbol: String {
    switch self {
    case .overview: return "sparkles"
    case .cleanup: return "bubbles.and.sparkles"
    case .storage: return "internaldrive"
    case .duplicates: return "square.on.square"
    case .updates: return "arrow.down.circle"
    case .protection: return "checkmark.shield"
    }
  }
  var tint: Color {
    switch self {
    case .overview: return Color(red: 0.63, green: 0.46, blue: 1)
    case .cleanup: return .mint
    case .storage: return .cyan
    case .duplicates: return .orange
    case .updates: return .blue
    case .protection: return .pink
    }
  }
}

@MainActor final class CareModel: ObservableObject {
  @Published var page = CarePage.overview {
    didSet { if oldValue != page { resetSelection() } }
  }
  @Published var junk: StorageReport?
  @Published var startup: StartupReport?
  @Published var storage: StorageReport?
  @Published var duplicates: [[DiskItem]]?
  @Published var updates: UpdateReport?
  @Published var security: SecurityReport?
  @Published var folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    "Downloads")
  @Published var selection = Set<URL>()
  @Published var bucket: String?
  @Published var query = ""
  @Published var completedOverview = false
  @Published var working: CarePage?
  @Published var activity = ""
  @Published var message: String?
  @Published var receipts = [TrashReceipt]()
  @Published var cancellable = false
  private var task: Task<Void, Never>?

  func resetSelection() {
    selection = []
    bucket = nil
    query = ""
  }
  var report: StorageReport? { page == .cleanup ? junk : storage }
  var files: [DiskItem] {
    // Keep one original out of the selectable duplicate results.
    if page == .duplicates { return duplicates?.flatMap { $0.dropFirst() } ?? [] }
    return report?.files ?? []
  }
  var chosen: [DiskItem] { files.filter { selection.contains($0.url) } }
  var busy: Bool { working != nil }
  var used: (Int64, Int64) {
    let fields = try? FileManager.default.homeDirectoryForCurrentUser.resourceValues(forKeys: [
      .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
    ])
    return (Int64(fields?.volumeTotalCapacity ?? 0), Int64(fields?.volumeAvailableCapacity ?? 0))
  }

  func summary(_ item: CarePage) -> String {
    switch item {
    case .overview: return "Mac Care"
    case .cleanup: return junk.map { $0.total.fileSize + " to review" } ?? "Old caches and logs"
    case .storage:
      return storage.map { $0.total.fileSize + " scanned" } ?? "Large files and folders"
    case .duplicates: return duplicates.map { "\($0.count) matching groups" } ?? "Identical files"
    case .updates: return updates.map { "\($0.items.count) available" } ?? "Apps and packages"
    case .protection:
      return security.map { "\($0.findings.count) to review" } ?? "App trust and malware"
    }
  }

  func chooseFolder() -> URL? {
    let picker = NSOpenPanel()
    picker.canChooseDirectories = true
    picker.canChooseFiles = false
    picker.allowsMultipleSelection = false
    picker.prompt = "Scan Folder"
    picker.directoryURL = folder
    return picker.runModal() == .OK ? picker.url?.resolvingSymlinksInPath() : nil
  }

  private func start(_ work: @escaping @MainActor () async throws -> Void, cancel: Bool = true) {
    guard !busy else { return }
    working = page
    cancellable = cancel
    task = Task {
      defer {
        working = nil
        activity = ""
        cancellable = false
        task = nil
      }
      do { try await work() } catch is CancellationError {} catch {
        message = error.localizedDescription
      }
    }
  }

  private func background<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws
    -> T
  {
    let worker = Task.detached(priority: .utility, operation: operation)
    return try await withTaskCancellationHandler(
      operation: { try await worker.value }, onCancel: { worker.cancel() })
  }

  func stop() { if cancellable { task?.cancel() } }

  func scanStartup() {
    start { [self] in
      activity = "Measuring the startup disk"
      startup = try await background { try StartupReport.scan() }
    }
  }

  func scan(_ target: CarePage, at location: URL? = nil) {
    guard !busy else { return }
    if let location, location != folder, target != .protection {
      folder = location
      storage = nil
      duplicates = nil
    }
    resetSelection()
    if target == .overview { completedOverview = false }
    let root = folder
    start { [self] in
      let steps: [CarePage] =
        target == .overview ? [.cleanup, .storage, .duplicates, .protection, .updates] : [target]
      for step in steps {
        try Task.checkCancellation()
        working = step
        switch step {
        case .cleanup:
          activity = "Looking for old caches and logs"
          junk = try await background { try StorageReport.cleanup() }
        case .storage:
          activity = "Measuring \(root.lastPathComponent)"
          storage = try await background { try StorageReport.scan(root) }
          duplicates = nil
        case .duplicates:
          activity = "Comparing files in \(root.lastPathComponent)"
          let current = storage
          let inventory = try await background {
            if target == .overview, let current { return current }
            return try StorageReport.scan(root)
          }
          let groups = try await background { try inventory.duplicateGroups() }
          storage = inventory
          duplicates = groups
        case .protection:
          if let location {
            activity = "Checking files with ClamAV"
            security = try await background { try SecurityReport.malware(location) }
          } else {
            activity = "Checking app trust with Gatekeeper"
            security = try await background {
              try SecurityReport.assess([
                URL(fileURLWithPath: "/Applications"),
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                  "Applications"),
              ])
            }
          }
        case .updates:
          activity = "Checking for available updates"
          updates = try await background { try UpdateReport.check() }
        case .overview: break
        }
      }
      if target == .overview { completedOverview = true }
    }
  }

  func upgrade(_ item: AvailableUpdate) {
    start(
      { [self] in
        activity = "Updating " + item.name
        try await background { try item.install() }
        updates?.items.removeAll { $0.id == item.id }
        updates?.notes = ["Updated \(item.name). Check again to refresh version information."]
      }, cancel: false)
  }

  func trash() {
    let items = chosen
    let groups = page == .duplicates ? duplicates ?? [] : []
    guard !items.isEmpty else { return }
    start(
      { [self] in
        activity = "Moving reviewed files to Trash"
        let moved = await Task.detached(priority: .utility) {
          var results = [TrashReceipt]()
          var originals = [URL: DiskItem]()
          for group in groups {
            for duplicate in group.dropFirst() { originals[duplicate.url] = group.first }
          }
          for item in items {
            if let original = originals[item.url] {
              guard original.unchanged(at: original.url), item.unchanged(at: item.url),
                FileManager.default.contentsEqual(atPath: original.url.path, andPath: item.url.path)
              else { continue }
            }
            if let receipt = try? TrashReceipt.move(item) { results.append(receipt) }
          }
          return results
        }.value
        receipts += moved
        let removed = Set(moved.map { $0.original.url })
        storage?.remove(removed)
        junk?.remove(removed)
        duplicates = duplicates?.map { $0.filter { !removed.contains($0.url) } }.filter {
          $0.count > 1
        }
        resetSelection()
        message =
          "Moved \(moved.count) of \(items.count) files to Trash. "
          + (moved.count == items.count
            ? "Space becomes available after Trash is emptied."
            : "Changed or inaccessible files were skipped.")
      }, cancel: false)
  }

  func undo() {
    let batch = receipts
    start(
      { [self] in
        activity = "Restoring files"
        receipts = await Task.detached {
          batch.reversed().filter { receipt in
            do {
              try receipt.restore()
              return false
            } catch { return true }
          }.reversed()
        }.value
        resetSelection()
        storage = nil
        duplicates = nil
        junk = nil
        completedOverview = false
        message =
          "Restored \(batch.count - receipts.count) of \(batch.count) files. "
          + (receipts.isEmpty
            ? "Scan again to refresh the results."
            : "Check Trash for unavailable files or conflicting names.")
      }, cancel: false)
  }
}

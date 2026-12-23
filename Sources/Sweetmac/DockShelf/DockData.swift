import Foundation

// MARK: - Life stats

struct LifeStat: Identifiable, Equatable {
  let label: String
  let value: String
  let progress: Double
  var id: String { label }

  static func stats(
    birthday: Date?, years: Int, now: Date = Date(), calendar: Calendar = .current
  ) -> [LifeStat] {
    func elapsed(_ unit: Calendar.Component, _ label: String) -> LifeStat? {
      guard let span = calendar.dateInterval(of: unit, for: now) else { return nil }
      let progress = now.timeIntervalSince(span.start) / span.duration
      return LifeStat(label: label, value: "\(Int(progress * 100))%", progress: progress)
    }
    var list: [LifeStat] = []
    if let birthday, birthday < now,
      let end = calendar.date(byAdding: .year, value: max(1, years), to: birthday)
    {
      let age = now.timeIntervalSince(birthday) / (365.2425 * 86_400)
      let lived = min(1, now.timeIntervalSince(birthday) / end.timeIntervalSince(birthday))
      list.append(LifeStat(label: "Age", value: String(format: "%.2f", age), progress: age.truncatingRemainder(dividingBy: 1)))
      list.append(LifeStat(label: "Life", value: String(format: "%.1f%%", lived * 100), progress: lived))
      let days = max(0, calendar.dateComponents([.day], from: now, to: end).day ?? 0)
      list.append(LifeStat(label: "Weeks left", value: "\(days / 7)", progress: 1 - lived))
    }
    return list + [elapsed(.year, "Year"), elapsed(.month, "Month"), elapsed(.weekOfYear, "Week"), elapsed(.day, "Today")]
      .compactMap { $0 }
  }
}

// MARK: - Folders and commands

enum DockFiles {
  static let home = FileManager.default.homeDirectoryForCurrentUser

  /// Where Sweetmac and macOS save captures. Other files in the macOS location are left out.
  static func screenshots(limit: Int) -> [URL] {
    let system = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
      .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
      ?? home.appendingPathComponent("Desktop")
    let taken = contents(system).filter {
      ["Screenshot", "Screen Shot", "Screen Recording"].contains(where: $0.url.lastPathComponent.hasPrefix)
    }
    return newest(contents(home.appendingPathComponent(".sweet/screenshots")) + taken, limit: limit)
  }

  static func recent(in folder: URL, limit: Int) -> [URL] {
    // Unfinished downloads aren't ready to drag anywhere.
    newest(contents(folder).filter { !["download", "crdownload", "part"].contains($0.url.pathExtension) }, limit: limit)
  }

  private static func contents(_ folder: URL) -> [(url: URL, date: Date)] {
    let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .contentModificationDateKey]
    let urls = (try? FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
    return urls.map { url in
      let values = try? url.resourceValues(forKeys: Set(keys))
      return (url, values?.addedToDirectoryDate ?? values?.contentModificationDate ?? .distantPast)
    }
  }

  private static func newest(_ files: [(url: URL, date: Date)], limit: Int) -> [URL] {
    files.sorted { $0.date > $1.date }.prefix(limit).map(\.url)
  }
}

enum DockCommand {
  /// Runs the user's command and returns its first lines. Blocks, so call it off the main thread.
  static func run(_ command: String, timeout: TimeInterval = 10) -> String {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("dock-\(UUID().uuidString)")
    // A file can't fill up and stall the command the way a pipe can.
    guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
      let output = try? FileHandle(forWritingTo: file)
    else { return "Couldn’t run the command" }
    defer {
      try? output.close()
      try? FileManager.default.removeItem(at: file)
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-lc", command]
    process.standardOutput = output
    process.standardError = output
    process.standardInput = FileHandle.nullDevice
    let finished = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in finished.signal() }
    do { try process.run() } catch { return "Couldn’t run the command" }
    if finished.wait(timeout: .now() + timeout) == .timedOut {
      kill(process.processIdentifier, SIGKILL)
      return "Timed out"
    }
    guard let reader = try? FileHandle(forReadingFrom: file), let data = try? reader.read(upToCount: 2048)
    else { return "" }
    return String(decoding: data, as: UTF8.self).split(separator: "\n").prefix(4).joined(separator: "\n")
  }
}

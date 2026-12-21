import Foundation

struct ToolError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
  init(_ message: String) { self.message = message }
}

enum MacTools {
  static func executable(_ command: String) -> String? {
    ["/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + command }.first {
      FileManager.default.isExecutableFile(atPath: $0)
    }
  }

  // Run fixed executables directly, never a shell. Separate diagnostics from JSON.
  static func run(
    _ executable: String, _ args: [String], timeout: Double = 120,
    allowed: Set<Int32> = [0]
  ) throws -> String {
    try Task.checkCancellation()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let out = directory.appendingPathComponent("stdout")
    let err = directory.appendingPathComponent("stderr")
    try Data().write(to: out)
    try Data().write(to: err)
    let stdout = try FileHandle(forWritingTo: out)
    let stderr = try FileHandle(forWritingTo: err)
    defer {
      try? stdout.close()
      try? stderr.close()
    }
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: executable)
    tool.arguments = args
    tool.standardOutput = stdout
    tool.standardError = stderr
    tool.standardInput = FileHandle.nullDevice
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
    env["HOMEBREW_NO_ANALYTICS"] = "1"
    env["LC_ALL"] = "C"
    tool.environment = env
    try tool.run()
    let deadline = Date().addingTimeInterval(timeout)
    while tool.isRunning {
      if Task.isCancelled || Date() > deadline {
        tool.terminate()
        try Task.checkCancellation()
        throw ToolError("The check timed out. Try again later.")
      }
      Thread.sleep(forTimeInterval: 0.06)
    }
    let output = try String(contentsOf: out, encoding: .utf8)
    if !allowed.contains(tool.terminationStatus) {
      let diagnostic = try String(contentsOf: err, encoding: .utf8)
      let message = (diagnostic.isEmpty ? output : diagnostic).trimmingCharacters(
        in: .whitespacesAndNewlines)
      throw ToolError(
        message.isEmpty
          ? "The tool stopped with status \(tool.terminationStatus)." : String(message.suffix(500)))
    }
    return output
  }
}

struct AvailableUpdate: Identifiable, Sendable {
  enum Channel: String, Sendable {
    case formula = "Homebrew"
    case cask = "Homebrew Cask"
    case store = "App Store"
    case system = "Apple"
  }
  let channel: Channel
  let name: String
  let installed: String
  let latest: String
  var storeID: String?
  var id: String { channel.rawValue + ":" + name }
  var versions: String { installed.isEmpty ? latest : installed + " → " + latest }

  static func brew(_ json: String) throws -> [Self] {
    struct Package: Decodable {
      let name: String
      let installed_versions: [String]
      let current_version: String
      let pinned: Bool?
    }
    struct Catalog: Decodable {
      let formulae: [Package]
      let casks: [Package]
    }
    let catalog = try JSONDecoder().decode(Catalog.self, from: Data(json.utf8))
    func items(_ packages: [Package], _ channel: Channel) -> [Self] {
      packages.filter { $0.pinned != true }.map {
        Self(
          channel: channel, name: $0.name, installed: $0.installed_versions.joined(separator: ", "),
          latest: $0.current_version)
      }
    }
    return items(catalog.casks, .cask) + items(catalog.formulae, .formula)
  }

  static func store(_ output: String) -> [Self] {
    output.split(separator: "\n").compactMap { line in
      guard
        let match = String(line).firstMatch(of: #/^\s*([0-9]+)\s+(.+?)\s+\((.+?)\s+->\s+(.+?)\)$/#)
      else { return nil }
      return Self(
        channel: .store, name: String(match.2), installed: String(match.3), latest: String(match.4),
        storeID: String(match.1))
    }
  }

  static func apple(_ output: String) -> [Self] {
    output.components(separatedBy: "* Label: ").dropFirst().compactMap { block in
      guard let label = block.split(separator: "\n").first else { return nil }
      return Self(
        channel: .system, name: String(label), installed: "",
        latest: "Open Software Update to install")
    }
  }

  func arguments() throws -> [String] {
    switch channel {
    case .system: throw ToolError("Install system updates in System Settings.")
    case .store:
      guard let storeID, !storeID.isEmpty, storeID.allSatisfy(\.isNumber) else {
        throw ToolError("Invalid App Store ID.")
      }
      return ["upgrade", storeID]
    case .formula, .cask:
      guard
        name.wholeMatch(of: #/[a-zA-Z0-9][a-zA-Z0-9@+._-]*(\/[a-zA-Z0-9][a-zA-Z0-9@+._-]*){0,2}/#)
          != nil
      else {
        throw ToolError("Invalid package name.")
      }
      return ["upgrade", channel == .cask ? "--cask" : "--formula", name]
    }
  }

  func install() throws {
    guard let path = MacTools.executable(channel == .store ? "mas" : "brew") else {
      throw ToolError("Update tool unavailable.")
    }
    _ = try MacTools.run(path, try arguments(), timeout: 1800)
  }
}

struct UpdateReport: Sendable {
  var items = [AvailableUpdate]()
  var notes = [String]()

  static func check() throws -> Self {
    var report = Self()
    let checks: [(String, String?, [String], (String) throws -> [AvailableUpdate])] = [
      ("Homebrew", MacTools.executable("brew"), ["outdated", "--json=v2"], AvailableUpdate.brew),
      ("App Store", MacTools.executable("mas"), ["outdated"], AvailableUpdate.store),
      ("macOS", "/usr/sbin/softwareupdate", ["--list"], AvailableUpdate.apple),
    ]
    for (label, path, args, parse) in checks {
      try Task.checkCancellation()
      guard let path else {
        report.notes.append(
          label == "App Store"
            ? "Install mas for inline App Store updates, or open the App Store."
            : "Homebrew is unavailable.")
        continue
      }
      do {
        let updates = try parse(MacTools.run(path, args))
        report.items += updates
        report.notes.append("\(label) · \(updates.count) available")
      } catch { report.notes.append("\(label) · \(error.localizedDescription)") }
    }
    try Task.checkCancellation()
    return report
  }
}

struct SecurityFinding: Identifiable, Sendable {
  let url: URL
  let reason: String
  var id: URL { url }
}

struct SecurityReport: Sendable {
  var count = 0
  var findings = [SecurityFinding]()
  var notes = [String]()

  static func assess(_ roots: [URL]) throws -> Self {
    var report = Self()
    for root in roots where FileManager.default.fileExists(atPath: root.path) {
      guard
        let entries = try? FileManager.default.contentsOfDirectory(
          at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])
      else {
        report.notes.append("Couldn’t read \(root.lastPathComponent).")
        continue
      }
      for app in entries where app.pathExtension.lowercased() == "app" {
        try Task.checkCancellation()
        guard (try? app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
        else { continue }
        do {
          _ = try MacTools.run(
            "/usr/sbin/spctl", ["--assess", "--type", "execute", "--verbose=2", app.path],
            timeout: 35)
        } catch {
          report.findings.append(
            .init(
              url: app,
              reason: error.localizedDescription.replacingOccurrences(of: app.path + ": ", with: "")
            ))
        }
        report.count += 1
      }
    }
    try Task.checkCancellation()
    return report
  }

  static func malware(_ directory: URL) throws -> Self {
    guard let tool = MacTools.executable("clamscan") else {
      throw ToolError("ClamAV and its signature database are required.")
    }
    let output = try MacTools.run(
      tool, ["--recursive", "--infected", "--no-summary", "--stdout", directory.path],
      timeout: 3600, allowed: [0, 1])
    var report = Self()
    for line in output.components(separatedBy: "\n") where !line.isEmpty {
      if line.hasSuffix(" FOUND"), let separator = line.range(of: ": ", options: .backwards) {
        report.findings.append(
          .init(
            url: URL(fileURLWithPath: String(line[..<separator.lowerBound])),
            reason: String(line[separator.upperBound...])))
      } else {
        report.notes.append(line)
      }
    }
    report.notes.insert(
      "ClamAV · \(directory.lastPathComponent) · \(report.findings.count) detections", at: 0)
    return report
  }
}

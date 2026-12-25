import AppKit
import CryptoKit

/// `plugin.json`: what a plugin is called and which script makes its card.
struct PluginManifest: Codable, Equatable {
  var name: String
  var summary: String?
  var symbol: String?
  var script: String
  /// Seconds between runs while its card is on screen.
  var every: Double?
}

/// What a script printed, as a card.
struct PluginOutput: Equatable {
  struct Row: Codable, Equatable {
    var label: String
    var value: String?
    var symbol: String?
    var url: String?
  }
  struct Action: Codable, Equatable {
    var title: String
    var arg: String
  }
  var title = ""
  var subtitle: String?
  var rows: [Row] = []
  var actions: [Action] = []

  /// JSON if it parses; otherwise the first line is the title and the rest are rows.
  static func parse(_ text: String) -> PluginOutput {
    struct Card: Decodable {
      var title: String?
      var subtitle: String?
      var rows: [Row]?
      var actions: [Action]?
    }
    if let card = try? JSONDecoder().decode(Card.self, from: Data(text.utf8)) {
      return PluginOutput(
        title: card.title ?? "", subtitle: card.subtitle, rows: Array((card.rows ?? []).prefix(12)),
        actions: Array((card.actions ?? []).prefix(4)))
    }
    let lines = text.split(whereSeparator: \.isNewline).map(String.init)
    return PluginOutput(title: lines.first ?? "", rows: lines.dropFirst().prefix(12).map { Row(label: $0) })
  }
}

struct Plugin: Identifiable, Equatable {
  /// The folder's name.
  let id: String
  let folder: URL
  let manifest: PluginManifest
  /// Every file's name and bytes, so any change is noticed.
  let fingerprint: String
}

/// The plugins on this Mac. A plugin is a folder with a manifest and a script, and it runs only
/// after its code has been read and allowed. Changing a file takes that back.
@MainActor final class PluginStore: ObservableObject {
  static let shared = PluginStore()

  let root: URL
  private let defaults: UserDefaults
  @Published private(set) var plugins: [Plugin] = []
  @Published private(set) var outputs: [String: PluginOutput] = [:]
  @Published private(set) var problems: [String: String] = [:]
  /// Plugin folder name to the fingerprint that was allowed.
  @Published private var allowed: [String: String]
  private var ran: [String: Date] = [:]
  private var running: Set<String> = []

  init(
    root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Sweetmac/Plugins", isDirectory: true),
    defaults: UserDefaults = .standard
  ) {
    self.root = root
    self.defaults = defaults
    allowed = defaults.dictionary(forKey: "studioAllowed") as? [String: String] ?? [:]
    reload()
  }

  func reload() {
    let folders =
      (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
    let found = folders.compactMap(Self.load).sorted {
      $0.manifest.name.localizedCaseInsensitiveCompare($1.manifest.name) == .orderedAscending
    }
    if found != plugins { plugins = found }
  }

  nonisolated static func load(_ folder: URL) -> Plugin? {
    guard let data = try? Data(contentsOf: folder.appendingPathComponent("plugin.json")),
      let manifest = try? JSONDecoder().decode(PluginManifest.self, from: data),
      // A script of its own, not a path to something that was never reviewed.
      !manifest.script.contains("/"), !manifest.script.hasPrefix("."),
      FileManager.default.fileExists(atPath: folder.appendingPathComponent(manifest.script).path),
      let fingerprint = fingerprint(folder)
    else { return nil }
    return Plugin(id: folder.lastPathComponent, folder: folder, manifest: manifest, fingerprint: fingerprint)
  }

  /// The files of a plugin, by path inside it. Nil if it holds a link or too much to read through.
  nonisolated static func files(_ folder: URL) -> [String]? {
    guard let walk = FileManager.default.enumerator(atPath: folder.path) else { return nil }
    var files: [String] = []
    while let path = walk.nextObject() as? String {
      let type = walk.fileAttributes?[.type] as? FileAttributeType
      if type == .typeSymbolicLink { return nil }
      if type == .typeRegular && (path as NSString).lastPathComponent != ".DS_Store" { files.append(path) }
      if files.count > 40 { return nil }
    }
    return files.sorted()
  }

  nonisolated static func fingerprint(_ folder: URL) -> String? {
    guard let files = files(folder) else { return nil }
    var hash = SHA256()
    for path in files {
      guard let data = try? Data(contentsOf: folder.appendingPathComponent(path)), data.count < 1_000_000 else {
        return nil
      }
      hash.update(data: Data("\(path)\u{0}\(data.count)\u{0}".utf8))
      hash.update(data: data)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }

  func isOn(_ plugin: Plugin) -> Bool { allowed[plugin.id] == plugin.fingerprint }
  /// Allowed once, then edited.
  func changed(_ plugin: Plugin) -> Bool { allowed[plugin.id] != nil && !isOn(plugin) }
  var on: [Plugin] { plugins.filter(isOn) }

  /// Allows exactly what was shown.
  func turnOn(_ plugin: Plugin) {
    allowed[plugin.id] = plugin.fingerprint
    defaults.set(allowed, forKey: "studioAllowed")
    ran[plugin.id] = nil
    reload()
    run(plugin)
  }

  func turnOff(_ plugin: Plugin) {
    allowed[plugin.id] = nil
    defaults.set(allowed, forKey: "studioAllowed")
    outputs[plugin.id] = nil
  }

  func delete(_ plugin: Plugin) {
    turnOff(plugin)
    try? FileManager.default.trashItem(at: plugin.folder, resultingItemURL: nil)
    reload()
  }

  /// Runs the cards that are due.
  func refresh() {
    reload()
    for plugin in on where Date().timeIntervalSince(ran[plugin.id] ?? .distantPast) >= max(plugin.manifest.every ?? 30, 2) {
      run(plugin)
    }
  }

  func run(_ plugin: Plugin, argument: String? = nil) {
    // The file may have changed since the list was read.
    guard isOn(plugin), Self.fingerprint(plugin.folder) == plugin.fingerprint, !running.contains(plugin.id) else {
      return
    }
    running.insert(plugin.id)
    ran[plugin.id] = Date()
    let data = root.deletingLastPathComponent().appendingPathComponent("PluginData/\(plugin.id)", isDirectory: true)
    Task {
      let result = await Self.execute(plugin, argument: argument, data: data)
      running.remove(plugin.id)
      guard isOn(plugin) else { return }
      switch result {
      case .success(let text):
        outputs[plugin.id] = .parse(text)
        problems[plugin.id] = nil
      case .failure(let problem):
        problems[plugin.id] = problem.message
      }
    }
  }

  struct Failure: Error { let message: String }

  /// Ten seconds and 64 KB, then it is cut off.
  nonisolated static func execute(_ plugin: Plugin, argument: String?, data: URL) async -> Result<String, Failure> {
    // Waited for on its own thread: Process can stall on the ones Swift's tasks share.
    await withCheckedContinuation { done in
      DispatchQueue.global().async { done.resume(returning: wait(plugin, argument: argument, data: data)) }
    }
  }

  private nonisolated static func wait(_ plugin: Plugin, argument: String?, data: URL) -> Result<String, Failure> {
      try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
      let script = plugin.folder.appendingPathComponent(plugin.manifest.script).path
      let runner =
        switch (script as NSString).pathExtension {
        case "py": "python3"
        case "js": "node"
        case "swift": "swift"
        default: "zsh"
        }
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      // Python would otherwise leave its cache in the folder and look like an edit.
      process.arguments = [runner, script] + (argument.map { [$0] } ?? [])
      process.currentDirectoryURL = plugin.folder
      var environment = Harness.environment
      environment["SWEETMAC_PLUGIN_DATA"] = data.path
      environment["PYTHONDONTWRITEBYTECODE"] = "1"
      process.environment = environment
      let output = data.appendingPathComponent(".output")
      FileManager.default.createFile(atPath: output.path, contents: nil)
      guard let handle = try? FileHandle(forWritingTo: output) else { return .failure(Failure(message: "No space to write.")) }
      process.standardOutput = handle
      process.standardError = handle
      process.standardInput = FileHandle.nullDevice
      let ended = DispatchSemaphore(value: 0)
      process.terminationHandler = { _ in ended.signal() }
      do { try process.run() } catch { return .failure(Failure(message: error.localizedDescription)) }
      let late = ended.wait(timeout: .now() + 10) == .timedOut
      if late {
        kill(process.processIdentifier, SIGKILL)
        ended.wait()
      }
      try? handle.close()
      let reader = try? FileHandle(forReadingFrom: output)
      let text = String(decoding: (try? reader?.read(upToCount: 65_536)) ?? Data(), as: UTF8.self)
      try? reader?.close()
      if late { return .failure(Failure(message: "Took longer than 10 seconds.")) }
      if process.terminationStatus != 0 {
        return .failure(Failure(message: text.isEmpty ? "Stopped with code \(process.terminationStatus)." : String(text.suffix(300))))
      }
      return .success(text)
  }

  /// An unused folder name made from a few words.
  func freeName(_ words: String) -> String {
    let parts = words.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.prefix(4)
    let base = parts.isEmpty ? "plugin" : String(parts.joined(separator: "-").prefix(40))
    var name = base
    var number = 2
    while FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) {
      name = "\(base)-\(number)"
      number += 1
    }
    return name
  }

  // MARK: The library that comes with Sweetmac

  /// Adds a starter's folder. It still has to be read and turned on.
  func add(_ starter: PluginStarter) {
    let folder = root.appendingPathComponent(starter.id, isDirectory: true)
    guard !FileManager.default.fileExists(atPath: folder.path) else { return }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try? encoder.encode(starter.manifest).write(to: folder.appendingPathComponent("plugin.json"))
    try? Data(starter.code.utf8).write(to: folder.appendingPathComponent(starter.manifest.script))
    reload()
  }
}

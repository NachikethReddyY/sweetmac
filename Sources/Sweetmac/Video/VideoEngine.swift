import CryptoKit
import Foundation

enum VideoQuality: String, CaseIterable, Identifiable {
  case best = "Best"
  case full = "1080p"
  case small = "720p"
  case audio = "Audio only"
  var id: Self { self }
}

/// The command line tools a download needs, wherever they are installed.
struct VideoTools: Equatable {
  var downloader: URL?
  var ffmpeg: URL?
  /// YouTube's pages need a JavaScript runtime to be read.
  var runtime: (name: String, url: URL)?

  static func == (a: Self, b: Self) -> Bool {
    a.downloader == b.downloader && a.ffmpeg == b.ffmpeg && a.runtime?.url == b.runtime?.url
  }

  /// Where Sweetmac keeps its own copy of yt-dlp.
  static let folder = DockFiles.home.appendingPathComponent(".sweet/video", isDirectory: true)

  static func find(in folders: [URL]? = nil, own: URL = folder) -> VideoTools {
    let home = DockFiles.home
    let system: [URL] = ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(fileURLWithPath: $0) }
    let personal: [URL] = [".local/bin", ".deno/bin"].map { home.appendingPathComponent($0) }
    let folders: [URL] = folders ?? system + personal
    func first(_ name: String) -> URL? {
      folders.map { $0.appendingPathComponent(name) }
        .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
    let bundled = own.appendingPathComponent("yt-dlp/yt-dlp_macos")
    return VideoTools(
      downloader: FileManager.default.isExecutableFile(atPath: bundled.path) ? bundled : first("yt-dlp"),
      ffmpeg: first("ffmpeg"),
      runtime: ["deno", "node"].lazy.compactMap { name in first(name).map { (name, $0) } }.first)
  }
}

enum VideoCommand {
  /// Only web addresses are passed on.
  static func link(_ text: String) -> URL? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.contains(where: \.isWhitespace), let url = URL(string: text),
      ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.contains(".") == true
    else { return nil }
    return url
  }

  static func isYouTube(_ url: URL) -> Bool {
    let host = url.host?.lowercased() ?? ""
    return host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
  }

  static func arguments(for link: URL, quality: VideoQuality, folder: URL, tools: VideoTools) -> [String] {
    var arguments = [
      "--ignore-config", "--no-playlist", "--newline", "--no-simulate", "--progress",
      "--print", "before_dl:sweet-title|%(title)s", "--print", "after_move:sweet-file|%(filepath)s",
      "--progress-template", "download:sweet-progress|%(progress._percent_str)s|%(progress._speed_str)s",
      "-P", folder.path, "-o", "%(title).150B [%(id)s].%(ext)s",
    ]
    if let runtime = tools.runtime { arguments += ["--js-runtimes", "\(runtime.name):\(runtime.url.path)"] }
    if let ffmpeg = tools.ffmpeg { arguments += ["--ffmpeg-location", ffmpeg.path] }
    if quality == .audio {
      arguments += ["-f", "ba[ext=m4a]/ba/b"]
      if tools.ffmpeg != nil { arguments += ["-x", "--audio-format", "m4a"] }
    } else {
      // Separate picture and sound have to be joined, which takes ffmpeg.
      arguments += ["-f", tools.ffmpeg == nil ? "b" : "bv*+ba/b"]
      // H.264 and AAC play everywhere on a Mac, and are preferred at the chosen size.
      let size = quality == .full ? "res:1080," : quality == .small ? "res:720," : "res,"
      arguments += ["-S", size + "vcodec:h264,acodec:aac"]
      if tools.ffmpeg != nil { arguments += ["--merge-output-format", "mp4/mkv"] }
    }
    return arguments + ["--", link.absoluteString]
  }

  enum Line: Equatable {
    case title(String)
    case progress(Double, speed: String)
    case file(String)
    case problem(String)
  }

  static func parse(_ line: String) -> Line? {
    if line.hasPrefix("sweet-title|") { return .title(String(line.dropFirst(12))) }
    if line.hasPrefix("sweet-file|") { return .file(String(line.dropFirst(11))) }
    if line.hasPrefix("sweet-progress|") {
      let parts = line.split(separator: "|", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
      guard parts.count == 3, let percent = Double(parts[1].replacingOccurrences(of: "%", with: ""))
      else { return nil }
      return .progress(min(1, max(0, percent / 100)), speed: parts[2].hasPrefix("Unknown") ? "" : parts[2])
    }
    if line.hasPrefix("ERROR:") { return .problem(line.dropFirst(6).trimmingCharacters(in: .whitespaces)) }
    return nil
  }
}

/// Fetches yt-dlp from its project's latest release.
enum VideoInstaller {
  static let release = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/")!
  private static let archive = "yt-dlp_macos.zip"

  struct Failure: LocalizedError {
    let errorDescription: String?
  }

  static func checksum(of name: String, in sums: String) -> String? {
    for line in sums.split(separator: "\n") {
      let parts: [Substring] = line.split(separator: " ")
      if parts.count == 2 && parts[1] == name { return String(parts[0]) }
    }
    return nil
  }

  private static func download(_ name: String) async throws -> Data {
    let (data, response) = try await URLSession.shared.data(from: release.appendingPathComponent(name))
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw Failure(errorDescription: "GitHub didn’t send \(name).")
    }
    return data
  }

  static var bundled: URL? { Bundle.main.url(forResource: "yt-dlp_macos", withExtension: "zip") }

  /// Unpacks the copy inside the app, once for each build that brings a different one. An update
  /// fetched since is left in place.
  static func unpackBundled(_ archive: URL, into folder: URL = VideoTools.folder) throws {
    let size = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    let marker = folder.appendingPathComponent("bundled")
    let tool = folder.appendingPathComponent("yt-dlp/yt-dlp_macos")
    if FileManager.default.isExecutableFile(atPath: tool.path),
      (try? String(contentsOf: marker, encoding: .utf8)) == String(size)
    { return }
    try unpack(archive, into: folder)
    try Data(String(size).utf8).write(to: marker, options: .atomic)
  }

  static func install(into folder: URL = VideoTools.folder) async throws {
    let sums = String(decoding: try await download("SHA2-256SUMS"), as: UTF8.self)
    let zip = try await download(archive)
    let digest = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
    guard digest == checksum(of: archive, in: sums) else {
      throw Failure(errorDescription: "The download was damaged. Try again.")
    }
    let files = FileManager.default
    try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let file = folder.appendingPathComponent(".download-\(UUID().uuidString).zip")
    try zip.write(to: file)
    defer { try? files.removeItem(at: file) }
    try unpack(file, into: folder)
  }

  private static func unpack(_ archive: URL, into folder: URL) throws {
    let files = FileManager.default
    let staging = folder.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
    try files.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: staging) }
    let unpacked = staging.appendingPathComponent("yt-dlp", isDirectory: true)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = ["-x", "-k", archive.path, unpacked.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0,
      files.isExecutableFile(atPath: unpacked.appendingPathComponent("yt-dlp_macos").path)
    else { throw Failure(errorDescription: "The download couldn’t be unpacked.") }
    let target = folder.appendingPathComponent("yt-dlp", isDirectory: true)
    try? files.removeItem(at: target)
    try files.moveItem(at: unpacked, to: target)
  }
}

/// What a pasted link points at, shown before anything is downloaded.
struct VideoPreview: Equatable {
  var link: URL
  var title = ""
  var detail = ""
  var thumbnail: URL?
  var loading = true
  var failed = false

  /// The picture YouTube keeps for a video, which can show before anything is asked.
  static func youTubeThumbnail(_ link: URL) -> URL? {
    guard VideoCommand.isYouTube(link) else { return nil }
    let parts = link.pathComponents
    let id =
      link.host?.lowercased() == "youtu.be"
      ? parts.dropFirst().first
      : URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
        ?? (parts.count > 2 && ["shorts", "live", "embed"].contains(parts[1]) ? parts[2] : nil)
    guard let id, !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
      return nil
    }
    return URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg")
  }

  /// YouTube answers this far quicker than yt-dlp can.
  static func quick(_ link: URL) async -> VideoPreview? {
    guard VideoCommand.isYouTube(link), var request = URLComponents(string: "https://www.youtube.com/oembed") else {
      return nil
    }
    request.queryItems = [.init(name: "url", value: link.absoluteString), .init(name: "format", value: "json")]
    struct Answer: Decodable {
      let title: String
      let author_name: String?
      let thumbnail_url: String?
    }
    guard let url = request.url, let (data, _) = try? await URLSession.shared.data(from: url),
      let answer = try? JSONDecoder().decode(Answer.self, from: data)
    else { return nil }
    return VideoPreview(
      link: link, title: answer.title, detail: answer.author_name ?? "",
      thumbnail: youTubeThumbnail(link) ?? answer.thumbnail_url.flatMap { URL(string: $0) }, loading: false)
  }

  /// Any other site is read by yt-dlp. Each value is on its own line.
  static func read(_ link: URL, with tools: VideoTools) async -> VideoPreview? {
    guard let downloader = tools.downloader else { return nil }
    var arguments = ["--ignore-config", "--no-playlist", "--skip-download", "--no-warnings"]
    if let runtime = tools.runtime { arguments += ["--js-runtimes", "\(runtime.name):\(runtime.url.path)"] }
    for field in ["title", "uploader", "duration_string", "thumbnail"] { arguments += ["--print", "%(\(field)|)s"] }
    let all = arguments + ["--", link.absoluteString]
    let lines: [String]? = await Task.detached {
      let process = Process()
      let output = Pipe()
      process.executableURL = downloader
      process.arguments = all
      process.standardOutput = output
      process.standardError = FileHandle.nullDevice
      process.standardInput = FileHandle.nullDevice
      guard (try? process.run()) != nil else { return nil }
      let data = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return process.terminationStatus == 0
        ? String(decoding: data, as: UTF8.self).components(separatedBy: "\n") : nil
    }.value
    guard let lines, lines.count >= 4 else { return nil }
    return VideoPreview(
      link: link, title: lines[0], detail: [lines[1], lines[2]].filter { !$0.isEmpty }.joined(separator: " · "),
      thumbnail: lines[3].hasPrefix("https://") ? URL(string: lines[3]) : nil, loading: false)
  }
}

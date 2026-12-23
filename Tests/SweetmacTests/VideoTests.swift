import XCTest

@testable import Sweetmac

final class VideoTests: XCTestCase {
  private let link = URL(string: "https://www.youtube.com/watch?v=jNQXAC9IVRw")!

  func testOnlyWebAddressesPass() {
    XCTAssertNotNil(VideoCommand.link(" https://youtu.be/jNQXAC9IVRw\n"))
    for text in ["--exec rm", "file:///etc/hosts", "hello", "https://a.com/x y", "https://localhost"] {
      XCTAssertNil(VideoCommand.link(text), text)
    }
    XCTAssertTrue(VideoCommand.isYouTube(link))
    XCTAssertFalse(VideoCommand.isYouTube(URL(string: "https://notyoutube.com/a")!))
  }

  func testArgumentsSuitTheToolsAndEndWithTheLink() {
    let folder = URL(fileURLWithPath: "/tmp/out")
    var tools = VideoTools(ffmpeg: URL(fileURLWithPath: "/bin/ffmpeg"))
    let full = VideoCommand.arguments(for: link, quality: .full, folder: folder, tools: tools)
    XCTAssertEqual(Array(full.suffix(2)), ["--", link.absoluteString])
    XCTAssertTrue(full.contains("bv*+ba/b"))
    XCTAssertTrue(full.contains("res:1080,vcodec:h264,acodec:aac"))
    XCTAssertTrue(VideoCommand.arguments(for: link, quality: .audio, folder: folder, tools: tools).contains("-x"))
    tools.ffmpeg = nil
    let plain = VideoCommand.arguments(for: link, quality: .best, folder: folder, tools: tools)
    XCTAssertFalse(plain.contains("bv*+ba/b"))
    XCTAssertFalse(plain.contains("--merge-output-format"))
  }

  func testOutputIsRead() {
    XCTAssertEqual(VideoCommand.parse("sweet-title|Me | at"), .title("Me | at"))
    XCTAssertEqual(VideoCommand.parse("sweet-progress|  42.0%| 1.2MiB/s"), .progress(0.42, speed: "1.2MiB/s"))
    XCTAssertEqual(VideoCommand.parse("sweet-file|/a/b.mp4"), .file("/a/b.mp4"))
    XCTAssertEqual(VideoCommand.parse("ERROR: Private video"), .problem("Private video"))
    XCTAssertNil(VideoCommand.parse("[youtube] extracting"))
    var buffer = LineBuffer()
    XCTAssertEqual(buffer.add(Data("one\ntw".utf8)), ["one"])
    XCTAssertEqual(buffer.add(Data("o\r\n".utf8)), ["two"])
  }

  func testYouTubeThumbnailNeedsNoLookup() throws {
    for text in ["https://www.youtube.com/watch?v=jNQXAC9IVRw&t=2", "https://youtu.be/jNQXAC9IVRw", "https://youtube.com/shorts/jNQXAC9IVRw"] {
      XCTAssertEqual(
        VideoPreview.youTubeThumbnail(try XCTUnwrap(URL(string: text)))?.absoluteString,
        "https://i.ytimg.com/vi/jNQXAC9IVRw/mqdefault.jpg", text)
    }
    XCTAssertNil(VideoPreview.youTubeThumbnail(URL(string: "https://vimeo.com/1")!))
    XCTAssertNil(VideoPreview.youTubeThumbnail(URL(string: "https://youtube.com/feed")!))
  }

  /// Uses the network. Set VIDEO_LIVE to the folder holding yt-dlp.
  func testReadsAPreviewForReal() async throws {
    guard let path = ProcessInfo.processInfo.environment["VIDEO_LIVE"] else { throw XCTSkip("VIDEO_LIVE is unset") }
    let quick = await VideoPreview.quick(link)
    XCTAssertEqual(quick?.title, "Me at the zoo")
    let slow = await VideoPreview.read(link, with: .find(own: URL(fileURLWithPath: path)))
    XCTAssertEqual(slow?.title, "Me at the zoo")
    XCTAssertNotNil(slow?.thumbnail)
  }

  /// Set VIDEO_ARCHIVE to the yt-dlp zip that build.sh puts in the app.
  func testUnpacksTheBundledCopyOnce() throws {
    guard let path = ProcessInfo.processInfo.environment["VIDEO_ARCHIVE"] else { throw XCTSkip("VIDEO_ARCHIVE is unset") }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try VideoInstaller.unpackBundled(URL(fileURLWithPath: path), into: folder)
    let tool = try XCTUnwrap(VideoTools.find(in: [], own: folder).downloader)
    let first = try tool.resourceValues(forKeys: [.creationDateKey]).creationDate
    try VideoInstaller.unpackBundled(URL(fileURLWithPath: path), into: folder)
    XCTAssertEqual(try URL(fileURLWithPath: tool.path).resourceValues(forKeys: [.creationDateKey]).creationDate, first)
  }

  func testChecksumIsTakenForTheRightFile() {
    let sums = "aaa  yt-dlp\nbbb  yt-dlp_macos.zip\n"
    XCTAssertEqual(VideoInstaller.checksum(of: "yt-dlp_macos.zip", in: sums), "bbb")
    XCTAssertNil(VideoInstaller.checksum(of: "other", in: sums))
  }

  /// Uses the network. Set VIDEO_LIVE to a folder to install into and download to.
  func testDownloadsForReal() async throws {
    guard let path = ProcessInfo.processInfo.environment["VIDEO_LIVE"] else { throw XCTSkip("VIDEO_LIVE is unset") }
    let root = URL(fileURLWithPath: path)
    if VideoTools.find(in: [], own: root).downloader == nil { try await VideoInstaller.install(into: root) }
    let tools = VideoTools.find(own: root)
    for quality in [VideoQuality.full, .audio] {
      let process = Process()
      let output = Pipe()
      process.executableURL = tools.downloader
      process.arguments = VideoCommand.arguments(for: link, quality: quality, folder: root, tools: tools)
      process.standardOutput = output
      process.standardError = output
      try process.run()
      var buffer = LineBuffer()
      let lines = buffer.add(output.fileHandleForReading.readDataToEndOfFile())
      process.waitUntilExit()
      print(lines.joined(separator: "\n"))
      XCTAssertEqual(process.terminationStatus, 0)
      XCTAssertTrue(lines.compactMap(VideoCommand.parse).contains { if case .file = $0 { true } else { false } })
    }
  }
}

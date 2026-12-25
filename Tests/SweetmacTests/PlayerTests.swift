import SwiftUI
import XCTest

@testable import Sweetmac

final class PlayerTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_000_000)

  // MARK: Standing on the Dock

  func testItStandsOnTheDockWhateverItsSize() {
    let screen = CGRect(x: 0, y: 0, width: 1920, height: 1243)
    for height: CGFloat in [28, 46, 64, 120, 180] {
      for span: ClosedRange<CGFloat> in [700...1220, 40...1880, 300...900] {
        let dock = DockPlace(screen: screen, span: span, height: height)
        for size in [DockPlayerGeometry.strip, DockPlayerGeometry.card] {
          let frame = DockPlayerGeometry.frame(size, on: dock)
          XCTAssertEqual(frame.minY, DockGeometry.inset + height)
          XCTAssertEqual(frame.midX, (span.lowerBound + span.upperBound) / 2, accuracy: 1)
          XCTAssertTrue(screen.contains(frame))
        }
      }
    }
    // On a small Dock the strip keeps clear of its rounded corners.
    let small = DockPlace(screen: screen, span: 860...1060, height: 50)
    XCTAssertEqual(DockPlayerGeometry.stripWidth(small), 200 - 2 * DockGeometry.cornerRadius(height: 50))
    XCTAssertEqual(DockPlayerGeometry.stripWidth(DockPlace(screen: screen, span: 950...990, height: 50)), 150)
    XCTAssertEqual(DockPlayerGeometry.stripWidth(DockPlace(screen: screen, span: 200...1700, height: 50)), 230)
  }

  func testItGoesDownWithTheDockAndWorksWithTheDockAtASide() {
    // A second display, below and to the left.
    let screen = CGRect(x: -1440, y: -900, width: 1440, height: 900)
    var dock = DockPlace(screen: screen, span: (-1000)...(-440), height: 60)
    XCTAssertEqual(DockPlayerGeometry.foot(dock), CGPoint(x: -720, y: -835))
    dock.shown = 0.5
    XCTAssertEqual(DockPlayerGeometry.foot(dock).y, -867, accuracy: 1)
    dock.shown = 0
    XCTAssertEqual(DockPlayerGeometry.foot(dock).y, -900)
    dock.shown = 1
    dock.up = false
    XCTAssertEqual(DockPlayerGeometry.foot(dock).y, -900, "An open card stays at the edge when the Dock hides")
    // Left or right: the bottom of the screen.
    let side = DockPlace(screen: screen, span: nil, height: 64)
    XCTAssertEqual(DockPlayerGeometry.frame(DockPlayerGeometry.strip, on: side).minY, -900)
    XCTAssertEqual(DockPlayerGeometry.frame(DockPlayerGeometry.strip, on: side).midX, -720)
    // An off-centre Dock near the edge doesn't push the card off the screen.
    let edge = DockPlace(screen: screen, span: (-1440)...(-1300), height: 60)
    XCTAssertEqual(DockPlayerGeometry.frame(DockPlayerGeometry.card, on: edge).minX, -1440)
  }

  func testAPlayerOnTheShelfMovesToTheDockOnce() throws {
    func store(_ change: (DockShelfStore) -> Void) throws -> DockShelfStore {
      let name = "player-" + UUID().uuidString
      let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
      addTeardownBlock { defaults.removePersistentDomain(forName: name) }
      let store = DockShelfStore(defaults: defaults)
      change(store)
      store.standPlayerOnDock()
      return DockShelfStore(defaults: defaults)
    }
    // The usual layout, with the player in the Smart Card.
    let usual = try store { _ in }
    XCTAssertTrue(usual.config.showsDockPlayer)
    XCTAssertFalse(usual.config.hasPlayer)
    XCTAssertEqual(usual.config.right.map(\.kind), [.stack, .files, .downloads])
    // An older one, with a section of its own. The rest stays where it was.
    let own = try store {
      $0.config.left = [DockWidget(kind: .clock), DockWidget(kind: .music)]
      $0.config.right = [DockWidget(kind: .music), DockWidget(kind: .files)]
      $0.config.cardsOff = [.download]
    }
    XCTAssertEqual(own.config.left.map(\.kind), [.clock])
    XCTAssertEqual(own.config.right.map(\.kind), [.files])
    XCTAssertEqual(own.config.off, [.download, .player])
    XCTAssertTrue(own.config.showsDockPlayer)
    // Switched off before stays off.
    let off = try store { $0.setCard(.player, shown: false) }
    XCTAssertFalse(off.config.showsDockPlayer)
    // Only once: what is chosen afterwards is kept.
    usual.setCard(.player, shown: true)
    usual.config.dockPlayer = false
    usual.standPlayerOnDock()
    XCTAssertTrue(usual.config.hasPlayer)
    XCTAssertFalse(usual.config.showsDockPlayer)
    XCTAssertFalse(DockWidgetKind.offered.contains(.music))
    XCTAssertTrue(DockConfig().showsDockPlayer)
  }

  // MARK: Time

  func testTimeRunsOnBetweenReadings() {
    let clock = PlayClock(position: 60, duration: 100, playing: true, read: now)
    XCTAssertEqual(clock.elapsed(at: now + 5), 65)
    XCTAssertEqual(clock.elapsed(at: now + 500), 100)
    XCTAssertEqual(clock.elapsed(at: now - 5), 60)
    XCTAssertEqual(clock.share(at: now + 15), 0.75)
    let paused = clock.turned(false, at: now + 5)
    XCTAssertEqual(paused.elapsed(at: now + 50), 65)
    XCTAssertEqual(paused.turned(true, at: now + 50).elapsed(at: now + 60), 75)
    XCTAssertEqual(clock.moved(to: 140, at: now).elapsed(at: now), 100)
    // A live stream has no end.
    XCTAssertEqual(PlayClock(position: 10, playing: true, read: now).elapsed(at: now + 9000), 9010)
    XCTAssertEqual(PlayClock(position: 10, playing: true, read: now).share(at: now), 0)
  }

  func testAReadingThatNearlyAgreesChangesNothing() {
    let clock = PlayClock(position: 60, duration: 100, playing: true, read: now)
    let later = now + 6
    XCTAssertEqual(clock.settled(on: PlayClock(position: 66.4, duration: 100, playing: true, read: later), at: later), clock)
    let jumped = PlayClock(position: 20, duration: 100, playing: true, read: later)
    XCTAssertEqual(clock.settled(on: jumped, at: later), jumped)
    let stopped = PlayClock(position: 66, duration: 100, playing: false, read: later)
    XCTAssertEqual(clock.settled(on: stopped, at: later), stopped)
  }

  func testTimesReadAsPeopleWriteThem() {
    XCTAssertEqual(PlayClock.text(0), "0:00")
    XCTAssertEqual(PlayClock.text(65.9), "1:05")
    XCTAssertEqual(PlayClock.text(3725), "1:02:05")
    XCTAssertEqual(PlayClock.text(.nan), "0:00")
  }

  // MARK: What players say

  func testPlayersReportTheirTimeInTheirOwnWay() throws {
    let music = try XCTUnwrap(PlayerScript.detail(.music, from: "Song\nBand\nplaying\n\n12,5\n200.25\ntrue", at: now))
    XCTAssertEqual(music.clock, PlayClock(position: 12.5, duration: 200.25, playing: true, read: now))
    XCTAssertEqual(music.favourite, true)
    let spotify = try XCTUnwrap(
      PlayerScript.detail(.spotify, from: "Song\nBand\npaused\nhttps://a.example/p\n3.0\n191000\n", at: now))
    XCTAssertEqual(spotify.clock, PlayClock(position: 3, duration: 191, playing: false, read: now))
    XCTAssertNil(spotify.favourite)
    XCTAssertNil(PlayerScript.detail(.music, from: "Radio\n\nplaying\n", at: now))
    XCTAssertNil(PlayerScript.detail(.music, from: "Radio\n\nplaying\n\nmissing value\nmissing value", at: now))
    // The older reading of the same lines still works.
    XCTAssertEqual(MediaScript.player(.music, from: "Song\nBand\nplaying\n\n12,5\n200.25\ntrue").title, "Song")

    let line = "1\t2\thttps://www.youtube.com/watch?v=abc\tplaying:61.5:300\ttrue\t(3) A film - YouTube\n"
    XCTAssertEqual(MediaScript.tabs(from: line, browser: "b").first?.playing, true)
    XCTAssertEqual(
      MediaScript.details(from: line, browser: "b", at: now),
      ["b/1/2": PlayDetail(title: "A film", clock: PlayClock(position: 61.5, duration: 300, playing: true, read: now))])
    let reply = #"{"app":"b","title":"Show","playing":true,"rate":1,"duration":60,"elapsed":12.5,"artId":"x","art":null}"#
    XCTAssertEqual(NowPlaying.parse(reply)?.now.elapsed, 12.5)
  }

  @MainActor func testMusicBorrowsItsPictureFromMacOS() {
    let song = MediaSource(place: .player(.music), title: "Song", detail: "Band", playing: true)
    var now = NowPlaying(app: "com.apple.Music", title: "Song", playing: true)
    now.artwork = URL(fileURLWithPath: "/tmp/picture")
    XCTAssertEqual(DockMedia.merge(players: [song], tabs: [], now: now).map(\.artwork), [now.artwork])
    now.title = "Another"
    XCTAssertEqual(DockMedia.merge(players: [song], tabs: [], now: now).map(\.artwork), [nil])
  }

  func testTheQueueIsThePlaylistAndNothingMadeUp() {
    let queue = PlayerScript.queue(from: "Sunday\nAB12\tFirst\tOne\nCD34\tSecond\t\n\nzz\"\tBad id\tX\nshort\tline\n")
    XCTAssertEqual(queue.playlist, "Sunday")
    XCTAssertEqual(queue.items.map(\.title), ["First", "Second"])
    XCTAssertTrue(PlayerScript.queue(from: "").items.isEmpty)
    XCTAssertTrue(PlayerScript.queue(from: "Sunday").items.isEmpty)
    // Nothing but the id's own digits goes back into a script.
    let evil = QueueItem(id: "AB\" & (do shell script \"x\")", title: "", artist: "")
    XCTAssertFalse(PlayerScript.play(evil).contains("shell"))
    XCTAssertTrue(PlayerScript.queue.contains("shuffle enabled"))
  }

  func testSeekingReachesOnlyTheRightPlace() {
    let song = MediaSource(place: .player(.spotify), title: "", detail: "")
    XCTAssertEqual(MediaScript.seek(song, to: 61.6), "tell application id \"com.spotify.client\" to set player position to 62")
    let tab = MediaSource(place: .tab(browser: "com.ardia.browser", window: "1", tab: "2"), title: "", detail: "")
    XCTAssertTrue(MediaScript.seek(tab, to: 5)?.contains("currentTime=5") == true)
  }

  /// The scripts are checked by the system's compiler, which runs none of them.
  func testScriptsCompile() throws {
    let scripts = [
      MediaScript.player(.music), PlayerScript.queue, PlayerScript.lyrics, PlayerScript.favourite(true),
      PlayerScript.pictures(["AB12", "CD34"], in: URL(fileURLWithPath: "/tmp")),
      PlayerScript.play(QueueItem(id: "AB12", title: "", artist: "")), PlayerScript.shuffle(.music),
    ]
    for script in scripts {
      let process = Process()
      let errors = Pipe()
      let output = FileManager.default.temporaryDirectory.appending(path: "player-\(UUID()).scpt")
      defer { try? FileManager.default.removeItem(at: output) }
      process.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
      process.arguments = ["-o", output.path, "-e", script]
      process.standardError = errors
      try process.run()
      let problem = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 0, problem + script)
    }
  }

  // MARK: Lyrics

  func testTimedLyricsFollowTheSong() {
    let lyrics = Lyrics.read("[ar:Nobody]\n[00:10.00] First line\n[00:20.50][01:00.00] Chorus\n[00:30]\n")
    XCTAssertTrue(lyrics.timed)
    XCTAssertEqual(lyrics.lines.map(\.start), [10, 20.5, 30, 60])
    XCTAssertEqual(lyrics.lines.map(\.text), ["First line", "Chorus", "", "Chorus"])
    XCTAssertNil(lyrics.place(at: 3).line)
    XCTAssertEqual(lyrics.place(at: 10).line, 0)
    XCTAssertEqual(lyrics.place(at: 25).line, 1)
    XCTAssertEqual(lyrics.place(at: 900).line, 3)
    XCTAssertEqual(lyrics.next(after: 0), 10)
    XCTAssertEqual(lyrics.next(after: 10), 20.5)
    XCTAssertNil(lyrics.next(after: 60))
  }

  func testWordsWithTimesLightOneByOne() {
    let lyrics = Lyrics.read("[00:10.00] <00:10.00> Row <00:10.80> your <00:11.20> boat\n[00:15.00] Gently")
    XCTAssertEqual(lyrics.lines[0].text, "Row your boat")
    XCTAssertEqual(lyrics.place(at: 10.9), Lyrics.Place(line: 0, words: 2))
    XCTAssertEqual(lyrics.next(after: 10.9), 11.2)
    XCTAssertEqual(lyrics.next(after: 12), 15)
  }

  func testPlainLyricsAreNotGivenTimes() {
    let lyrics = Lyrics.read("\r\n[Chorus]\rRow, row\n\nGently\n\n")
    XCTAssertFalse(lyrics.timed)
    XCTAssertEqual(lyrics.lines.map(\.text), ["[Chorus]", "Row, row", "", "Gently"])
    XCTAssertNil(lyrics.next(after: 0))
    XCTAssertTrue(Lyrics.read("").isEmpty)
  }

  func testOnlineLyricsAreOffAndSendOnlyTheSong() throws {
    XCTAssertEqual(UserDefaults(suiteName: "nothing-" + UUID().uuidString)?.bool(forKey: PlayerModel.onlineLyricsKey), false)
    let url = try XCTUnwrap(LyricsService.address(title: "Me + You & Us", artist: "Nobody", length: 191.4))
    XCTAssertEqual(url.host(), "lrclib.net")
    XCTAssertTrue(url.absoluteString.contains("Me%20%2B%20You%20%26%20Us"))
    XCTAssertEqual(
      URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name), ["track_name", "artist_name", "duration"])
    let reply = Data(#"{"plainLyrics":"Row","syncedLyrics":"[00:01.00] Row"}"#.utf8)
    XCTAssertEqual(LyricsService.parse(reply)?.timed, true)
    XCTAssertEqual(LyricsService.parse(Data(#"{"plainLyrics":"Row","syncedLyrics":null}"#.utf8))?.timed, false)
    XCTAssertNil(LyricsService.parse(Data(#"{"plainLyrics":null}"#.utf8)))
  }

  // MARK: Looks

  func testTheMotionLoopsAndStaysInRange() {
    for step in 0..<SoundShape.steps {
      for bar in 0..<BarsView.count { XCTAssertTrue((0.16...1).contains(SoundShape.bar(bar, of: BarsView.count, step: step))) }
      for x in stride(from: 0.0, through: 1, by: 0.1) { XCTAssertTrue((0...1).contains(SoundShape.hill(x, step: step))) }
    }
    XCTAssertEqual(SoundShape.hill(0.4, step: SoundShape.steps), SoundShape.hill(0.4, step: 0))
  }

  func testTheTintIsTheVividPart() {
    let grey = Array(repeating: (r: 0.3, g: 0.3, b: 0.3), count: 90)
    let red = Array(repeating: (r: 0.8, g: 0.1, b: 0.1), count: 10)
    let tint = PlayerTint.of(grey + red)
    XCTAssertGreaterThan(tint.red, tint.green + 0.3)
    XCTAssertGreaterThan(tint.red, 0.8)
    let plain = PlayerTint.of(grey)
    XCTAssertEqual(plain.red, plain.blue, accuracy: 0.01)
    XCTAssertEqual(PlayerTint.of([]), PlayerTint())
  }

  @MainActor func testNothingMovesWhileItCannotBeSeen() {
    _ = NSApplication.shared
    let bars = BarsView(frame: CGRect(x: 0, y: 0, width: 20, height: 14))
    bars.playing = true
    XCTAssertFalse(bars.moving, "It isn't in a window")
    XCTAssertTrue((bars.layer?.sublayers ?? []).allSatisfy { ($0.animationKeys() ?? []).isEmpty })
  }

  // MARK: Pictures, with made-up songs

  /// A cover drawn here: a sun over hills.
  @MainActor private static func cover(_ hue: Double) throws -> PlayerArt {
    let view = ZStack {
      LinearGradient(
        colors: [Color(hue: hue, saturation: 0.7, brightness: 0.45), Color(hue: hue + 0.12, saturation: 0.65, brightness: 0.95)],
        startPoint: .top, endPoint: .bottom)
      Circle().fill(Color(hue: hue + 0.18, saturation: 0.4, brightness: 1)).frame(width: 220).offset(y: 40)
      Ellipse().fill(Color(hue: hue - 0.06, saturation: 0.7, brightness: 0.3)).frame(width: 760, height: 320).offset(x: -90, y: 290)
      Ellipse().fill(Color(hue: hue - 0.1, saturation: 0.75, brightness: 0.2)).frame(width: 700, height: 260).offset(x: 190, y: 320)
    }.frame(width: 600, height: 600)
    let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
    let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    return try XCTUnwrap(PlayerArt.read(data))
  }

  @MainActor private static func model(playing: Bool = true, folder: URL) throws -> PlayerModel {
    let model = PlayerModel()
    model.source = MediaSource(place: .player(.music), title: "Paper Lanterns", detail: "The Quiet Harbour", playing: playing)
    model.art = try cover(0.78)
    model.clock = PlayClock(position: 117, duration: 191, playing: playing, read: Date())
    model.favourite = true
    let names = [("Slow Ferry Home", "Ada Merrow"), ("Tin Roof Rain", "Northbound Post"), ("A Very Long Walk to the Far End of the Pier", "Low Tide"), ("Marigold", "Ines Vale")]
    model.queue = PlayQueue(
      playlist: "Sunday Evening",
      items: try names.enumerated().map { index, name in
        let file = folder.appending(path: "cover-\(index).png")
        let data = try XCTUnwrap(cover(Double(index) * 0.21 + 0.05).image.tiffRepresentation)
        try data.write(to: file)
        return QueueItem(id: "A\(index)", title: name.0, artist: name.1, artwork: file)
      })
    model.outputs = [
      PlayerOutput(id: 1, name: "MacBook Pro Speakers", symbol: "laptopcomputer", level: 0.32, chosen: true),
      PlayerOutput(id: 2, name: "Kitchen", symbol: "airplay.audio", level: 0.5, chosen: false),
    ]
    model.others = [
      MediaSource(place: .player(.spotify), title: "Small Hours Radio", detail: "Episode 12", playing: false, artwork: model.queue.items[1].artwork)
    ]
    return model
  }

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawPlayer`
  @MainActor func testDrawPlayer() throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw these.")
    }
    _ = NSApplication.shared
    let temporary = FileManager.default.temporaryDirectory.appending(path: "player-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }

    func draw(_ view: some View, _ size: CGSize, _ name: String, wait: Double = 1) throws {
      let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
      let window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -6000, y: -6000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(wait))
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "player-\(name).png"))
    }

    func dock(_ name: String, open: Bool, _ section: PlayerSection? = nil, height: CGFloat = 300, _ change: (PlayerModel) -> Void = { _ in }) throws {
      let model = try Self.model(folder: temporary)
      change(model)
      let controller = DockPlayerController(model: model, open: open, section: section)
      try draw(
        ZStack(alignment: .bottom) {
          LinearGradient(colors: [Color(white: 0.24), Color(red: 0.2, green: 0.26, blue: 0.32), Color(red: 0.1, green: 0.13, blue: 0.17)], startPoint: .top, endPoint: .bottom)
          DockPlayerView(controller: controller, model: model, usesGlass: false).padding(.bottom, 69)
          RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.black.opacity(0.3))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.2)))
            .overlay(HStack(spacing: 10) { ForEach(0..<8) { RoundedRectangle(cornerRadius: 11).fill(Color(hue: Double($0) / 8, saturation: 0.5, brightness: 0.8)).frame(width: 46, height: 46) } })
            .frame(width: 480, height: 64).padding(.bottom, 5)
        }, CGSize(width: 520, height: height), "dock-\(name)")
    }
    try dock("strip", open: false)
    try dock("strip-paused", open: false) {
      $0.source?.playing = false
      $0.clock.playing = false
    }
    try dock("card", open: true)
    try dock("card-paused", open: true) {
      $0.source?.playing = false
      $0.clock.playing = false
    }
    try dock("card-video", open: true) {
      $0.queue = PlayQueue()
      $0.favourite = nil
      $0.source = MediaSource(place: .tab(browser: "com.apple.Safari", window: "1", tab: "1"), title: "How a very long bridge was built, part two of three", detail: "youtube.com", playing: true)
      $0.art = nil
      $0.clock.duration = 0
    }
    try dock("queue", open: true, .queue, height: 520)
    try dock("outputs", open: true, .outputs, height: 520)

    func notch(_ name: String, _ section: PlayerSection? = nil, _ change: (PlayerModel) -> Void = { _ in }) throws {
      let model = try Self.model(folder: temporary)
      change(model)
      var room: CGFloat = 0
      let list: CGFloat = section == nil ? 0 : 210
      let page = MusicPage(model: model, section: section) { room = $0 }
      let body = CGSize(width: 492, height: 32 + 140 + 18 + list)
      let shape = NotchShape(radius: 38, flare: 20)
      try draw(
        ZStack(alignment: .top) {
          LinearGradient(colors: [Color(red: 0.32, green: 0.32, blue: 0.66), Color(red: 0.75, green: 0.58, blue: 0.7)], startPoint: .top, endPoint: .bottom)
          page.padding(.horizontal, 36).padding(.top, 34).padding(.bottom, 16)
            .frame(width: body.width, height: body.height, alignment: .top)
            .clipShape(shape)
            .background(shape.fill(LinearGradient(colors: [.black, .black.opacity(0.84)], startPoint: .top, endPoint: .bottom)))
            .foregroundStyle(.white).environment(\.colorScheme, .dark)
        }, CGSize(width: 560, height: body.height + 40), "notch-\(name)")
      XCTAssertLessThanOrEqual(room, 210)
    }
    try notch("music")
    try notch("outputs", .outputs)
    try notch("queue", .queue)
    try notch("nothing") {
      $0.source = nil
      $0.art = nil
      $0.favourite = nil
      $0.clock = PlayClock()
      $0.queue = PlayQueue()
    }

    // Robert Burns, 1788.
    let words = "[01:40]Should auld acquaintance be forgot,\n[01:46]And never brought to mind?\n[01:55]Should auld acquaintance be forgot,\n[02:02]And auld lang syne!\n[02:09]For auld lang syne, my dear,\n[02:14]For auld lang syne,\n[02:19]We'll tak a cup o' kindness yet,\n[02:26]For auld lang syne."
    let screen = CGSize(width: 1440, height: 900)
    func full(_ name: String, side: NowPlayingView.Side? = .lyrics, _ change: (PlayerModel) -> Void) throws {
      let model = try Self.model(folder: temporary)
      change(model)
      try draw(NowPlayingView(model: model, close: {}, side: side), screen, "screen-\(name)", wait: 1.6)
    }
    try full("lyrics") { $0.lyrics = Lyrics.read(words) }
    try full("words") {
      $0.lyrics = Lyrics.read(words.replacingOccurrences(of: "[01:55]Should auld acquaintance", with: "[01:55]<01:55>Should <01:56>auld <02:00>acquaintance <02:01>"))
    }
    try full("plain") { $0.lyrics = Lyrics.read(words.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)) }
    try full("none") { _ in }
    try full("queue", side: .queue) { _ in }
    let name = "player-shots-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = DockShelfStore(defaults: defaults)
    try draw(Form { PlayerSettings(store: store) }.formStyle(.grouped).background(Color(nsColor: .windowBackgroundColor)), CGSize(width: 560, height: 300), "settings")
  }

  /// Shows the player in a corner of the screen for a while and reports what it costs this process.
  /// `PLAYER_COST=1 swift test --filter testPlayerCost`
  @MainActor func testPlayerCost() throws {
    guard ProcessInfo.processInfo.environment["PLAYER_COST"] != nil else { throw XCTSkip("Set PLAYER_COST to measure.") }
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appending(path: "player-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let screen = try XCTUnwrap(NSScreen.screens.first)
    func spent() -> Double {
      var usage = rusage()
      getrusage(RUSAGE_SELF, &usage)
      return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }
    func measure(_ name: String, playing: Bool, open: Bool, visible: Bool = true) throws {
      let model = try Self.model(playing: playing, folder: folder)
      let controller = DockPlayerController(model: model, open: open)
      let size = open ? DockPlayerGeometry.card : DockPlayerGeometry.strip
      let panel = DockPanel(
        contentRect: CGRect(origin: CGPoint(x: screen.frame.minX + 4, y: screen.frame.minY + (visible ? 90 : -5000)), size: size),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.ignoresMouseEvents = true
      panel.isReleasedWhenClosed = false
      panel.level = .floating
      let host = NSHostingView(rootView: DockPlayerView(controller: controller, model: model))
      host.sizingOptions = []
      panel.contentView = host
      panel.orderFrontRegardless()
      RunLoop.current.run(until: Date().addingTimeInterval(2))
      func moving(_ view: NSView) -> Bool { (view as? MotionView)?.moving == true || view.subviews.contains(where: moving) }
      let before = spent(), start = Date()
      RunLoop.current.run(until: Date().addingTimeInterval(12))
      let share = (spent() - before) / Date().timeIntervalSince(start) * 100
      print(String(format: "COST %@: %.3f%% of one core, moving: %@", name, share, moving(host) ? "yes" : "no"))
      XCTAssertEqual(moving(host), playing && visible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
      panel.orderOut(nil)
    }
    try measure("strip playing", playing: true, open: false)
    try measure("strip paused", playing: false, open: false)
    try measure("strip playing, off screen", playing: true, open: false, visible: false)
    try measure("card playing", playing: true, open: true)
  }
}

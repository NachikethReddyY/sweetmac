import AppKit
import Combine

enum PlayerSection { case queue, outputs }

/// What every player shows: the song, its picture and time, what comes next and where it plays.
/// It asks for nothing until someone looks, beyond what `DockMedia` already reads.
@MainActor final class PlayerModel: ObservableObject {
  static let shared = PlayerModel(live: true)
  /// Off, the lyrics view never contacts anyone.
  static let onlineLyricsKey = "player.onlineLyrics"

  @Published var source: MediaSource?
  @Published var others: [MediaSource] = []
  @Published var art: PlayerArt?
  @Published var clock = PlayClock()
  /// Nil hides the star.
  @Published var favourite: Bool?
  @Published var queue = PlayQueue()
  @Published var outputs: [PlayerOutput] = []
  @Published var lyrics = Lyrics()
  @Published var findingLyrics = false

  private let live: Bool
  private var watching: Set<AnyCancellable> = []
  private var artURL: URL?
  /// A seek is believed for a moment, while the player catches up.
  private var sought = Date.distantPast
  /// How many players are open, so their extras are only read for someone to see.
  private var viewers = 0
  private var asked: (queue: String, lyrics: String) = ("", "")
  private var pictures: [String: URL] = [:]
  private let volume = NotchVolume()
  private var showingLyrics = false
  private var lyricsTask: Task<Void, Never>?

  init(live: Bool = false) {
    self.live = live
    guard live else { return }
    let media = DockMedia.shared
    media.detailed.merge(with: media.$selection.map { _ in }).receive(on: DispatchQueue.main)
      .sink { [weak self] in MainActor.assumeIsolated { self?.update() } }.store(in: &watching)
    for player in NotchPlayer.allCases {
      DistributedNotificationCenter.default().publisher(for: player.notification).receive(on: DispatchQueue.main)
      .sink { _ in
        MainActor.assumeIsolated { if !ScreenLock.shared.locked { DockMedia.shared.look(at: player) } }
      }.store(in: &watching)
    }
    volume.changed = { [weak self] _, _ in self?.readOutputs() }
    update()
  }

  var playing: Bool { source?.playing == true }
  var tint: PlayerTint { art?.tint ?? PlayerTint() }
  var player: NotchPlayer? { if case .player(let player) = source?.place { player } else { nil } }
  /// Names one song, to tell when it has changed.
  var song: String { source.map { "\($0.id)\n\($0.title)\n\($0.detail)" } ?? "" }
  var canSeek: Bool { clock.duration > 0 }

  private func update() {
    let media = DockMedia.shared
    let next = media.current, before = song
    if next != source { source = next }
    let rest = media.sources.filter { $0.id != next?.id }
    if rest != others { others = rest }
    let changed = song != before
    let detail = next.flatMap { media.details[$0.id] }.flatMap { $0.title == next?.title ? $0 : nil }
    let now = Date()
    if changed {
      clock = detail?.clock ?? PlayClock(playing: playing, read: now)
      sought = .distantPast
    } else if let reading = detail?.clock, now.timeIntervalSince(sought) > 2, reading.playing == playing {
      let settled = clock.settled(on: reading, at: now)
      if settled != clock { clock = settled }
    }
    if clock.playing != playing { clock = clock.turned(playing, at: now) }
    if detail?.favourite != favourite { favourite = detail?.favourite }
    if next?.artwork != artURL { loadArt(next?.artwork) }
    if changed && viewers > 0 { look() }
  }

  private func loadArt(_ url: URL?) {
    artURL = url
    guard let url else { return art = nil }
    Task {
      let found = await PlayerArt.load(url)
      if artURL == url { art = found }
    }
  }

  // MARK: While a player is open

  func opened() {
    guard live else { return }
    viewers += 1
    guard viewers == 1 else { return }
    volume.start()
    readOutputs()
    look()
  }

  func closed() {
    guard live, viewers > 0 else { return }
    viewers -= 1
    if viewers == 0 {
      volume.stop()
      asked.queue = ""
    }
  }

  private func look() {
    guard player == .music else {
      asked.queue = ""
      if !queue.items.isEmpty { queue = PlayQueue() }
      return
    }
    guard asked.queue != song else { return }
    readQueue()
  }

  func readQueue() {
    guard live, player == .music, viewers > 0 else { return }
    let song = song
    asked.queue = song
    tell(PlayerScript.queue) { [weak self] output, _ in
      guard let self, self.song == song else { return }
      if output == nil { asked.queue = "" }
      var found = PlayerScript.queue(from: output ?? "")
      for index in found.items.indices { found.items[index].artwork = pictures[found.items[index].id] }
      if found != queue { queue = found }
    }
  }

  /// The pictures of what comes next, asked for once the list is open.
  func readPictures() {
    guard live else { return }
    let missing = queue.items.map(\.id).filter { pictures[$0] == nil }
    guard !missing.isEmpty else { return }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("player-art", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    tell(PlayerScript.pictures(missing, in: folder)) { [weak self] output, _ in
      guard let self, let output else { return }
      for id in output.components(separatedBy: "\n") where missing.contains(id) {
        pictures[id] = folder.appendingPathComponent(id)
      }
      for index in queue.items.indices { queue.items[index].artwork = pictures[queue.items[index].id] }
    }
  }

  private func readOutputs() {
    let found = PlayerOutput.all()
    if found != outputs { outputs = found }
  }

  /// Speaks to the current player. One that has quit would be opened by being spoken to.
  private func tell(_ script: String, _ done: @escaping @MainActor (String?, Bool) -> Void) {
    guard !ScreenLock.shared.locked, player?.running == true else { return done(nil, false) }
    FocusGuard.script(script, done)
  }

  // MARK: Controls. A made-up player, as in the tests, does nothing.

  func toggle() { if live { DockMedia.shared.toggle() } }
  func skip(_ command: MediaCommand) { if live { DockMedia.shared.skip(command) } }

  func seek(to seconds: Double) {
    guard canSeek else { return }
    clock = clock.moved(to: seconds, at: Date())
    sought = Date()
    if live { DockMedia.shared.seek(to: seconds) }
  }

  func star() {
    guard let favourite, live else { return }
    self.favourite = !favourite
    tell(PlayerScript.favourite(!favourite)) { _, _ in DockMedia.shared.look(at: .music) }
  }

  func shuffle() {
    guard live, let player else { return }
    tell(PlayerScript.shuffle(player)) { [weak self] _, _ in
      if self?.player == .music { self?.readQueue() }
    }
  }

  func play(_ item: QueueItem) {
    if live { tell(PlayerScript.play(item)) { _, _ in DockMedia.shared.look(at: .music) } }
  }

  func show() { if live, let source { DockMedia.shared.open(source) } }
  func pick(_ other: MediaSource) { if live { DockMedia.shared.pick(other.id) } }
  func toggle(_ other: MediaSource) {
    guard live else { return }
    DockMedia.shared.select(other.id)
    DockMedia.shared.toggle()
  }

  func use(_ output: PlayerOutput) {
    guard live else { return }
    AudioOutput.use(output.id)
    readOutputs()
  }

  func setVolume(_ level: Double, of output: PlayerOutput) {
    if let index = outputs.firstIndex(where: { $0.id == output.id }) { outputs[index].level = level }
    if live { PlayerOutput.set(level: level, of: output.id) }
  }

  // MARK: Lyrics

  var onlineLyrics: Bool {
    get { UserDefaults.standard.bool(forKey: Self.onlineLyricsKey) }
    set {
      objectWillChange.send()
      UserDefaults.standard.set(newValue, forKey: Self.onlineLyricsKey)
      cancelLyrics()
      asked.lyrics = ""
      lyrics = Lyrics()
      readLyrics()
    }
  }

  func openLyrics() {
    showingLyrics = true
    readLyrics()
  }

  func closeLyrics() {
    showingLyrics = false
    if lyricsTask != nil { asked.lyrics = "" }
    cancelLyrics()
  }

  private func cancelLyrics() {
    lyricsTask?.cancel()
    lyricsTask = nil
    findingLyrics = false
  }

  /// Music's own copy first. The song's name leaves the Mac only when that has been switched on.
  func readLyrics() {
    guard live, showingLyrics, asked.lyrics != song else { return }
    cancelLyrics()
    let song = song
    asked.lyrics = song
    lyrics = Lyrics()
    guard let source else { return }
    let player = player
    findingLyrics = true
    lyricsTask = Task { [weak self] in
      guard let self, !Task.isCancelled else { return }
      var found = Lyrics()
      if player == .music {
        let text = await withCheckedContinuation { reply in
          tell(PlayerScript.lyrics) { output, _ in reply.resume(returning: output) }
        }
        found = Lyrics.read(text ?? "")
      }
      guard !Task.isCancelled, self.song == song else { return }
      if !found.timed, player != nil, onlineLyrics,
        let online = await LyricsService.find(title: source.title, artist: source.detail, length: clock.duration)
      {
        found = online
      }
      guard !Task.isCancelled, self.song == song else { return }
      lyrics = found
      findingLyrics = false
      lyricsTask = nil
    }
  }
}

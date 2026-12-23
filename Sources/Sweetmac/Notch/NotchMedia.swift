import AppKit

struct Track: Equatable {
  var player: NotchPlayer
  var title: String
  var artist: String
  var playing: Bool
}

/// The players that announce what they play and take commands. macOS no longer tells other apps
/// about everything that is playing, so browser video isn't covered.
enum NotchPlayer: String, CaseIterable {
  case music = "com.apple.Music"
  case spotify = "com.spotify.client"

  var notification: Notification.Name {
    .init(self == .music ? "com.apple.Music.playerInfo" : "com.spotify.client.PlaybackStateChanged")
  }
  var running: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: rawValue).isEmpty }

  /// Nil once the player has stopped.
  func track(from info: [AnyHashable: Any]) -> Track? {
    guard let state = info["Player State"] as? String, state != "Stopped",
      let title = info["Name"] as? String
    else { return nil }
    return Track(player: self, title: title, artist: info["Artist"] as? String ?? "", playing: state == "Playing")
  }
}

@MainActor final class NotchMedia: ObservableObject {
  @Published private(set) var track: Track?
  @Published private(set) var artwork: NSImage?

  private var observers: [NSObjectProtocol] = []
  private var artworkKey = ""

  func start() {
    for player in NotchPlayer.allCases {
      observers.append(
        DistributedNotificationCenter.default().addObserver(forName: player.notification, object: nil, queue: .main) {
          [weak self] note in
          let track = player.track(from: note.userInfo ?? [:])
          MainActor.assumeIsolated { self?.update(track, from: player) }
        })
      read(player)
    }
    observers.append(
      NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
      ) { [weak self] note in
        let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
        MainActor.assumeIsolated {
          if let self, id == self.track?.player.rawValue { self.track = nil }
        }
      })
  }

  func stop() {
    for observer in observers {
      DistributedNotificationCenter.default().removeObserver(observer)
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
    observers = []
    track = nil
    artwork = nil
    artworkKey = ""
  }

  func playPause() { send("playpause") }
  func next() { send("next track") }
  func previous() { send("previous track") }

  private func send(_ command: String) {
    // Telling a closed app to play would open it.
    guard let player = track?.player, player.running else { return }
    FocusGuard.script("tell application id \"\(player.rawValue)\" to \(command)") { _, _ in }
  }

  private func update(_ new: Track?, from player: NotchPlayer) {
    // A paused player must not take over from one that is playing.
    if let track, track.player != player, track.playing, new?.playing != true { return }
    if new == nil && track?.player != player { return }
    track = new
    loadArtwork()
  }

  /// What was already playing before Sweetmac started listening.
  private func read(_ player: NotchPlayer) {
    guard player.running else { return }
    let source = """
      tell application id "\(player.rawValue)"
        if player state is stopped then return ""
        return (name of current track) & linefeed & (artist of current track) & linefeed & (player state as text)
      end tell
      """
    FocusGuard.script(source) { [weak self] output, _ in
      let lines = output?.components(separatedBy: "\n") ?? []
      guard lines.count == 3 else { return }
      self?.update(
        Track(player: player, title: lines[0], artist: lines[1], playing: lines[2] == "playing"), from: player)
    }
  }

  private func loadArtwork() {
    guard let track else {
      artwork = nil
      artworkKey = ""
      return
    }
    let key = track.title + "\n" + track.artist
    guard key != artworkKey else { return }
    artworkKey = key
    artwork = nil
    let show: @MainActor (NSImage?) -> Void = { [weak self] image in
      if self?.artworkKey == key { self?.artwork = image }
    }
    if track.player == .spotify {
      FocusGuard.script("tell application id \"\(track.player.rawValue)\" to get artwork url of current track") {
        address, _ in
        guard let url = address.flatMap({ URL(string: $0) }), url.scheme == "https" else { return }
        URLSession.shared.dataTask(with: url) { data, _, _ in
          DispatchQueue.main.async { MainActor.assumeIsolated { show(data.flatMap { NSImage(data: $0) }) } }
        }.resume()
      }
    } else {
      let file = FileManager.default.temporaryDirectory.appendingPathComponent("sweetmac-artwork")
      let source = """
        tell application id "\(track.player.rawValue)" to set picture to raw data of artwork 1 of current track
        set handle to open for access POSIX file "\(file.path)" with write permission
        set eof handle to 0
        write picture to handle
        close access handle
        return "ok"
        """
      FocusGuard.script(source) { output, _ in
        guard output == "ok" else { return }
        show((try? Data(contentsOf: file)).flatMap { NSImage(data: $0) })
      }
    }
  }
}

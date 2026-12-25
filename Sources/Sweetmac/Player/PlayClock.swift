import Foundation

/// How far into a song it was when last asked. The time in between is worked out here, so
/// nothing has to be asked again to keep a clock running.
struct PlayClock: Equatable {
  var position: Double = 0
  /// Zero when it isn't known, as for a live stream.
  var duration: Double = 0
  var playing = false
  var read = Date.distantPast

  func elapsed(at now: Date) -> Double {
    let since = playing && read != .distantPast ? max(0, now.timeIntervalSince(read)) : 0
    let position = max(0, position + since)
    return duration > 0 ? min(duration, position) : position
  }

  func share(at now: Date) -> Double { duration > 0 ? elapsed(at: now) / duration : 0 }

  /// The same moment in the song, started or stopped.
  func turned(_ on: Bool, at now: Date) -> PlayClock {
    guard on != playing else { return self }
    return PlayClock(position: elapsed(at: now), duration: duration, playing: on, read: now)
  }

  func moved(to position: Double, at now: Date) -> PlayClock {
    PlayClock(position: min(duration, max(0, position)), duration: duration, playing: playing, read: now)
  }

  /// Readings arrive a little early or late. One that agrees to within a second changes nothing,
  /// so the time doesn't jitter.
  func settled(on reading: PlayClock, at now: Date) -> PlayClock {
    let same = playing == reading.playing && abs(duration - reading.duration) < 1
      && abs(elapsed(at: now) - reading.elapsed(at: now)) < 1
    return same && read != .distantPast ? self : reading
  }

  static func text(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds)
    let tail = String(format: "%02d", total % 60)
    return total < 3600 ? "\(total / 60):\(tail)" : String(format: "%d:%02d:", total / 3600, total / 60 % 60) + tail
  }
}

/// What a player says about its song beyond its name.
struct PlayDetail: Equatable {
  var title: String
  var clock: PlayClock
  /// Nil where favourites can't be read.
  var favourite: Bool?
}

struct QueueItem: Identifiable, Equatable {
  var id: String
  var title: String
  var artist: String
  var artwork: URL?
}

/// What comes after this song, and where that is known from.
struct PlayQueue: Equatable {
  var playlist = ""
  var items: [QueueItem] = []
}

enum PlayerScript {
  static let music = "com.apple.Music"

  /// Numbers come written the way the Mac's region writes them.
  static func number(_ text: String) -> Double? {
    Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
  }

  /// Extra lines for the script that reads a player: position, length and favourite. The
  /// favourite is named by its code, because its word has changed between versions of Music.
  static func extra(_ player: NotchPlayer) -> String {
    let favourite = player == .music ? "(«property pLov» of current track) as text" : "\"\""
    return """
      set extra to ""
        try
          set extra to (player position as text) & linefeed & ((duration of current track) as text)
          set extra to extra & linefeed & (\(favourite))
        end try
      """
  }

  static func detail(_ player: NotchPlayer, from output: String, at now: Date) -> PlayDetail? {
    let lines = output.components(separatedBy: "\n")
    guard lines.count >= 6, !lines[0].isEmpty, let position = number(lines[4]) else { return nil }
    // Spotify counts in thousandths.
    let length = (number(lines[5]) ?? 0) / (player == .spotify ? 1000 : 1)
    let favourite = player == .music && lines.count > 6 ? ["true": true, "false": false][lines[6]] : nil
    return PlayDetail(
      title: lines[0],
      clock: PlayClock(position: position, duration: length, playing: lines[2] == "playing", read: now),
      favourite: favourite)
  }

  static func favourite(_ on: Bool) -> String {
    "tell application id \"\(music)\" to set «property pLov» of current track to \(on)"
  }

  static let queueLength = 8

  /// The songs after this one in the playlist Music is playing from. Music won't say what is in
  /// its own Playing Next. Shuffled, on repeat or straight from the library, the playlist's order
  /// isn't what comes next, so nothing is returned.
  static let queue = """
    set gap to character id 9
    tell application id "\(music)"
      if player state is stopped then return ""
      if shuffle enabled or song repeat is one then return ""
      set p to current playlist
      if class of p is library playlist then return ""
      set i to index of current track
      set n to count of tracks of p
      set out to (name of p) & linefeed
      repeat with k from (i + 1) to (i + \(queueLength))
        if k > n then exit repeat
        set t to track k of p
        set out to out & (persistent ID of t) & gap & (name of t) & gap & (artist of t) & linefeed
      end repeat
      return out
    end tell
    """

  static func queue(from output: String) -> PlayQueue {
    var lines = output.components(separatedBy: "\n")
    guard lines.count > 1 else { return PlayQueue() }
    let name = lines.removeFirst()
    let items = lines.compactMap { line -> QueueItem? in
      let parts = line.components(separatedBy: "\t")
      guard parts.count == 3, !parts[1].isEmpty, id(parts[0]) == parts[0], !parts[0].isEmpty else { return nil }
      return QueueItem(id: parts[0], title: parts[1], artist: parts[2])
    }
    return PlayQueue(playlist: name, items: items)
  }

  /// Ids are hexadecimal. Nothing else is put back into a script.
  static func id(_ text: String) -> String { text.filter(\.isHexDigit) }

  static func play(_ item: QueueItem) -> String {
    "tell application id \"\(music)\" to play (first track of current playlist whose persistent ID is \"\(id(item.id))\")"
  }

  /// Saves the pictures of these songs, and returns the ids of those that have one.
  static func pictures(_ ids: [String], in folder: URL) -> String {
    let list = ids.map { "\"\(id($0))\"" }.joined(separator: ", ")
    let path = folder.path.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
    return """
      set out to ""
      repeat with x in {\(list)}
        set artworkFile to missing value
        try
          tell application id "\(music)" to set artworkBytes to raw data of artwork 1 of (first track of current playlist whose persistent ID is (x as text))
          set artworkFile to open for access POSIX file ("\(path)/" & x) with write permission
          set eof artworkFile to 0
          write artworkBytes to artworkFile
          close access artworkFile
          set out to out & x & linefeed
        on error
          if artworkFile is not missing value then
            try
              close access artworkFile
            end try
          end if
        end try
      end repeat
      return out
      """
  }

  static let lyrics = "tell application id \"\(music)\" to get lyrics of current track"

  static func shuffle(_ player: NotchPlayer) -> String {
    let verb = player == .spotify ? "set shuffling to not shuffling" : "set shuffle enabled to not shuffle enabled"
    return "tell application id \"\(player.rawValue)\" to \(verb)"
  }

  static func seek(_ source: MediaSource, to seconds: Double) -> String? {
    guard case .player(let player) = source.place else { return nil }
    return "tell application id \"\(player.rawValue)\" to set player position to \(Int(seconds.rounded()))"
  }
}

import Foundation

/// What macOS says is playing, the same thing Control Center shows: the right title from any
/// browser or app, and whether it is paused. macOS tells only Apple's own programs, so a script
/// run by the system's osascript asks on our behalf.
struct NowPlaying: Equatable {
  var app: String
  var title: String
  var artist = ""
  var playing: Bool
  /// Zero for a live stream or anything else that can't be scrubbed.
  var duration: Double = 0
  /// How far it had got when read.
  var elapsed: Double = 0
  var artwork: URL?

  private static let preamble = """
    $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
    const R = $.NSClassFromString('MRNowPlayingRequest');
    const item = R.localNowPlayingItem;
    if (item.isNil()) return '';
    const info = item.nowPlayingInfo;
    const value = k => info.valueForKey('kMRMediaRemoteNowPlayingInfo' + k);
    const get = k => { const v = value(k); return v.isNil() ? null : ObjC.unwrap(v); };
    const elapsed = () => {
      const stamp = value('Timestamp');
      // The elapsed time is as of the timestamp, so add what has played since.
      const since = stamp.isNil() ? 0 : -stamp.timeIntervalSinceNow * Number(get('PlaybackRate') || 0);
      return Number(get('ElapsedTime') || 0) + since;
    };
    """

  /// Artwork is only sent when it is not the one already held, named by the first argument.
  private static let reading = """
    function run(argv) {
    \(preamble)
      const client = R.localNowPlayingPlayerPath.client;
      const parent = client.parentApplicationBundleIdentifier;
      const id = String(get('ArtworkIdentifier') || get('Title') || '');
      const data = value('ArtworkData');
      return JSON.stringify({
        app: ObjC.unwrap(parent.isNil() ? client.bundleIdentifier : parent),
        title: get('Title'), artist: get('Artist'), playing: R.localIsPlaying, rate: get('PlaybackRate'),
        duration: get('Duration'), elapsed: elapsed(), artId: id,
        art: id === argv[0] || data.isNil() ? null : ObjC.unwrap(data.base64EncodedStringWithOptions(0))
      });
    }
    """

  private static let seeking = """
    function run(argv) {
    \(preamble)
      ObjC.bindFunction('MRMediaRemoteSetElapsedTime', ['void', ['double']]);
      const to = argv[0].startsWith('to:') ? Number(argv[0].slice(3)) : elapsed() + Number(argv[0]);
      $.MRMediaRemoteSetElapsedTime(Math.max(0, to));
      return '';
    }
    """

  private struct Reply: Decodable {
    var app: String?
    var title: String?
    var artist: String?
    var playing: Bool?
    var rate: Double?
    var duration: Double?
    var elapsed: Double?
    var artId: String?
    var art: String?
  }

  static func parse(_ output: String) -> (now: NowPlaying, artID: String, art: Data?)? {
    guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(output.utf8)),
      let app = reply.app, let title = reply.title, !title.isEmpty
    else { return nil }
    // Some players leave one of the two stale, so either saying it plays is enough.
    let playing = reply.rate.map { $0 > 0 } ?? (reply.playing ?? false)
    return (
      NowPlaying(
        app: app, title: title, artist: reply.artist ?? "", playing: playing, duration: reply.duration ?? 0,
        elapsed: reply.elapsed ?? 0),
      reply.artId ?? "", reply.art.flatMap { Data(base64Encoded: $0) })
  }

  private static func run(_ script: String, _ argument: String) -> String? {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-l", "JavaScript", "-e", script, argument]
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
  }

  /// Keeps the picture from the last reading, since it is only sent once.
  @MainActor final class Reader {
    private var artID = ""
    private var picture: URL?
    private var busy = false

    func read(_ done: @escaping @MainActor (NowPlaying?) -> Void) {
      guard !busy else { return }
      busy = true
      let held = artID
      DispatchQueue.global(qos: .utility).async {
        let found = NowPlaying.run(NowPlaying.reading, held).flatMap(NowPlaying.parse)
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            self.busy = false
            guard var found else { return done(nil) }
            if found.artID != self.artID {
              // A new song's picture can come a little after its name, so keep asking until it does.
              self.artID = found.art == nil ? "" : found.artID
              self.picture = found.art.flatMap(Self.keep)
            }
            found.now.artwork = self.picture
            done(found.now)
          }
        }
      }
    }

    private static func keep(_ data: Data) -> URL? {
      // A new name each time, so an old picture isn't shown from a cache.
      let file = FileManager.default.temporaryDirectory.appendingPathComponent("now-\(UUID().uuidString)")
      return (try? data.write(to: file)) == nil ? nil : file
    }
  }

  static func seek(by seconds: Int, then: @escaping @MainActor () -> Void) { seek("\(seconds)", then) }
  static func seek(to seconds: Double, then: @escaping @MainActor () -> Void) { seek("to:\(Int(seconds.rounded()))", then) }

  private static func seek(_ argument: String, _ then: @escaping @MainActor () -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
      _ = run(seeking, argument)
      DispatchQueue.main.async { MainActor.assumeIsolated { then() } }
    }
  }
}

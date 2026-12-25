import Combine
import CoreAudio
import SwiftUI

/// Something that can play: Music, Spotify, or a tab in a browser.
struct MediaSource: Identifiable, Equatable {
  enum Place: Equatable {
    case player(NotchPlayer)
    case tab(browser: String, window: String, tab: String)
  }

  var place: Place
  var title: String
  var detail: String
  /// Nil when the browser won't say.
  var playing: Bool?
  var artwork: URL?
  /// The tab its window is showing.
  var focused = false
  /// A browser that won't run scripts is worked with the media keys.
  var remote = false

  var id: String {
    switch place {
    case .player(let player): player.rawValue
    case .tab(let browser, let window, let tab): "\(browser)/\(window)/\(tab)"
    }
  }

  var app: String {
    switch place {
    case .player(let player): player.rawValue
    case .tab(let browser, _, _): browser
    }
  }
}

enum MediaCommand { case play, pause, next, previous }

enum MediaScript {
  /// Pages that are for listening and watching. Scripts run on no other tab.
  static let sites = [
    "youtube.com/watch", "youtube.com/shorts", "music.youtube.com", "soundcloud.com", "open.spotify.com",
    "twitch.tv/", "netflix.com/watch", "vimeo.com/",
  ]

  private static let state = "(()=>{const v=document.querySelector('video,audio');return v?(v.paused?'paused':'playing')+':'+v.currentTime+':'+(isFinite(v.duration)?v.duration:0):''})()"

  private static func quoted(_ text: String) -> String {
    "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
  }

  private static func safari(_ browser: String) -> Bool { browser.hasPrefix("com.apple.Safari") }

  /// One line for each media tab: window, tab, address, state, whether it is in front and title.
  static func list(_ browser: String) -> String {
    let match = sites.map { "u contains \(quoted($0))" }.joined(separator: " or ")
    let tab = safari(browser) ? "(index of t)" : "(id of t)"
    let name = safari(browser) ? "name of t" : "title of t"
    let front = safari(browser) ? "(index of current tab of w)" : "(id of active tab of w)"
    let ask = safari(browser) ? "do JavaScript \(quoted(state)) in t" : "execute t javascript \(quoted(state))"
    return """
      set gap to character id 9
      set out to ""
      tell application id \(quoted(browser))
        repeat with w in windows
          repeat with t in tabs of w
            try
              set u to URL of t
              if \(match) then
                set s to "?"
                try
                  set s to (\(ask)) as text
                end try
                set out to out & (id of w) & gap & \(tab) & gap & u & gap & s & gap & ((\(tab) is \(front)) as text) & gap & (\(name)) & linefeed
              end if
            end try
          end repeat
        end repeat
      end tell
      return out
      """
  }

  /// Unread counts and the site's name only take room.
  static func clean(_ title: String) -> String {
    var title = title.replacingOccurrences(of: #"^\(\d+\) "#, with: "", options: .regularExpression)
    for suffix in [" - YouTube Music", " - YouTube", " | SoundCloud", " - Twitch", " · Player · BingeBang"]
    where title.hasSuffix(suffix) {
      title.removeLast(suffix.count)
    }
    return title
  }

  static func tabs(from output: String, browser: String) -> [MediaSource] {
    output.split(separator: "\n").compactMap { line in
      let parts = line.split(separator: "\t", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
      // A page with nothing to play in it isn't a source.
      guard parts.count == 6, !parts[3].isEmpty, let url = URL(string: parts[2]) else { return nil }
      let title = clean(parts[5])
      var host = url.host() ?? ""
      if host.hasPrefix("www.") { host.removeFirst(4) }
      let video = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
        .first { $0.name == "v" }?.value
      let art = host.hasSuffix("youtube.com")
        ? video.flatMap { URL(string: "https://i.ytimg.com/vi/\($0)/mqdefault.jpg") } : nil
      return MediaSource(
        place: .tab(browser: browser, window: parts[0], tab: parts[1]), title: title, detail: host,
        playing: parts[3] == "?" ? nil : parts[3].hasPrefix("playing"), artwork: art, focused: parts[4] == "true")
    }
  }

  /// How far each tab has got, by the id of its source.
  static func details(from output: String, browser: String, at now: Date) -> [String: PlayDetail] {
    var found: [String: PlayDetail] = [:]
    for line in output.split(separator: "\n") {
      let parts = line.split(separator: "\t", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
      guard parts.count == 6 else { continue }
      let state = parts[3].components(separatedBy: ":")
      guard state.count == 3, let position = Double(state[1]), let duration = Double(state[2]) else { continue }
      found["\(browser)/\(parts[0])/\(parts[1])"] = PlayDetail(
        title: clean(parts[5]),
        clock: PlayClock(position: position, duration: duration, playing: state[0] == "playing", read: now))
    }
    return found
  }

  static func player(_ player: NotchPlayer) -> String {
    let art = player == .spotify ? "artwork url of current track" : "\"\""
    return """
      tell application id \(quoted(player.rawValue))
        if player state is stopped then return ""
        \(PlayerScript.extra(player))
        return (name of current track) & linefeed & (artist of current track) & linefeed & (player state as text) & linefeed & (\(art)) & linefeed & extra
      end tell
      """
  }

  static func player(_ player: NotchPlayer, from output: String) -> MediaSource {
    let name = player == .spotify ? "Spotify" : "Music"
    let lines = output.components(separatedBy: "\n")
    guard lines.count >= 3, !lines[0].isEmpty else {
      return MediaSource(place: .player(player), title: name, detail: "Stopped", playing: false)
    }
    return MediaSource(
      place: .player(player), title: lines[0], detail: lines[1].isEmpty ? name : lines[1],
      playing: lines[2] == "playing",
      artwork: lines.count > 3 && lines[3].hasPrefix("https://") ? URL(string: lines[3]) : nil)
  }

  /// Brings forward the tab whose title holds this one, in a browser that lists its tabs.
  static func reveal(_ browser: String, title: String) -> String {
    let name = safari(browser) ? "name of t" : "title of t"
    let choose =
      safari(browser)
      ? "set current tab of w to t"
      : browser == "com.ardia.browser" ? "focus t" : "set active tab index of w to n"
    return """
      tell application id \(quoted(browser))
        repeat with w in windows
          set n to 0
          repeat with t in tabs of w
            set n to n + 1
            if (\(name)) contains \(quoted(title)) then
              \(choose)
              try
                set index of w to 1
              end try
              return
            end if
          end repeat
        end repeat
      end tell
      """
  }

  /// Moves a video in a tab to a moment, in seconds.
  static func seek(_ source: MediaSource, to seconds: Double) -> String? {
    guard case .tab = source.place else { return PlayerScript.seek(source, to: seconds) }
    return run("v&&(v.currentTime=\(Int(seconds.rounded())))", in: source)
  }

  static func control(_ source: MediaSource, _ command: MediaCommand) -> String {
    switch source.place {
    case .player(let player):
      let verb =
        switch command {
        case .play: "play"
        case .pause: "pause"
        case .next: "next track"
        case .previous: "previous track"
        }
      return "tell application id \(quoted(player.rawValue)) to \(verb)"
    case .tab:
      let action =
        switch command {
        case .play: "v&&v.play()"
        case .pause: "v&&v.pause()"
        case .next: "(document.querySelector('.ytp-next-button,.next-button,.playControls__next')||{click(){}}).click()"
        case .previous:
          "const b=document.querySelector('.ytp-prev-button,.previous-button,.playControls__prev');if(b&&b.getAttribute('aria-disabled')!=='true'&&b.offsetParent){b.click()}else if(v){v.currentTime=0}"
        }
      return run(action, in: source)
    }
  }

  /// Runs a line of script on the video, `v`, in a source's tab.
  private static func run(_ action: String, in source: MediaSource) -> String {
    guard case .tab(let browser, let windowID, let tabID) = source.place else { return "" }
    let script = quoted("(()=>{const v=document.querySelector('video,audio');\(action)})()")
    // Ids come from the browser; only digits and letters are put back into a script.
    let window = windowID.filter { $0.isLetter || $0.isNumber || $0 == "-" }
    let tab = tabID.filter { $0.isLetter || $0.isNumber || $0 == "-" }
    return safari(browser)
      ? "tell application id \(quoted(browser)) to do JavaScript \(script) in tab \(tab) of window id \(window)"
      : "tell application id \(quoted(browser)) to execute (first tab of (first window whose id is \(quoted(window))) whose id is \(quoted(tab))) javascript \(script)"
  }
}

@MainActor final class DockMedia: ObservableObject {
  static let shared = DockMedia()

  @Published private(set) var sources: [MediaSource] = []
  @Published private(set) var selection: String?
  /// Something is playing, or was a moment ago and can be picked up again.
  @Published private(set) var audible = false
  private var heard = Date.distantPast
  /// How long the player stays after the sound stops.
  static let lingers: TimeInterval = 300
  /// Closed by hand, until something next starts.
  private var dismissed = false
  /// Readings in a row with nothing, which happens for a moment between episodes.
  private var misses = 0
  private var found: [String: [MediaSource]] = [:]
  private var asking: Set<String> = []
  private let reader = NowPlaying.Reader()
  private var now: NowPlaying?
  private var ticks = 0
  /// Readings in a row with no sound.
  private var silences = 0
  /// What was just pressed is believed for a moment, while the player catches up.
  private var pressed = Date.distantPast
  /// How far each source has got, kept apart so that a reading of it redraws only the player.
  private(set) var details: [String: PlayDetail] = [:]
  let detailed = PassthroughSubject<Void, Never>()

  var current: MediaSource? {
    sources.first { $0.id == selection } ?? sources.first { $0.playing == true } ?? sources.first
  }

  /// The apps with something to play, in a steady order.
  var apps: [String] {
    sources.reduce(into: []) { if !$0.contains($1.app) { $0.append($1.app) } }
  }

  func select(_ id: String) { selection = id }

  private static func running(_ id: String) -> Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
  }

  /// Looks at what is open. Apps that aren't running are never started by asking. What macOS
  /// says is playing is read each time; the players and tabs, which cost more, now and then.
  /// Each reading starts another program, so in silence most of them are skipped.
  func refresh(asked: Bool = false) {
    silences = asked || Self.sounding ? 0 : silences + 1
    guard Self.reads(silences: silences) else { return publish() }
    reader.read { [weak self] found in
      guard let self else { return }
      misses = found == nil ? misses + 1 : 0
      if found != nil || misses > 3 { now = found }
      if let found {
        details["\(found.app)/now/now"] = PlayDetail(
          title: MediaScript.clean(found.title),
          clock: PlayClock(
            position: found.elapsed, duration: found.duration, playing: found.playing, read: Date()))
      }
      publish()
    }
    defer { ticks += 1 }
    guard ticks.isMultiple(of: 3) else { return }
    NotchPlayer.allCases.forEach(look)
    for browser in FocusGuard.browsers {
      ask(browser, MediaScript.list(browser)) { [weak self] output in
        self?.details.merge(MediaScript.details(from: output, browser: browser, at: Date())) { $1 }
        return MediaScript.tabs(from: output, browser: browser)
      }
    }
  }

  /// Asks one player. Music and Spotify announce each change, so this need not wait for a reading.
  func look(at player: NotchPlayer) {
    ask(player.rawValue, MediaScript.player(player)) { [weak self] output in
      self?.details[player.rawValue] = PlayerScript.detail(player, from: output, at: Date())
      return [MediaScript.player(player, from: output)]
    }
  }

  /// A few readings after the sound stops, to see it paused, then one in five.
  nonisolated static func reads(silences: Int) -> Bool { silences <= 5 || silences.isMultiple(of: 5) }

  /// Whether any app is sending sound to the current speakers. Costs next to nothing to ask.
  private static var sounding: Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var device = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr
    else { return true }
    address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
    var running: UInt32 = 0
    size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) != noErr || running != 0
  }

  private func ask(_ app: String, _ script: String, _ read: @escaping (String) -> [MediaSource]) {
    guard Self.running(app) else {
      if found[app] != nil {
        found[app] = nil
        publish()
      }
      return
    }
    guard !asking.contains(app) else { return }
    asking.insert(app)
    FocusGuard.script(script) { [weak self] output, _ in
      guard let self else { return }
      asking.remove(app)
      found[app] = output.map(read)
      publish()
    }
  }

  /// Music and Spotify speak for themselves, and so do tabs in a browser that runs scripts.
  /// Anything else macOS says is playing is added as it is, borrowing the tab's picture.
  static func merge(players: [MediaSource], tabs: [MediaSource], now: NowPlaying?) -> [MediaSource] {
    var all = players + tabs.filter { $0.playing != nil }
    // Music doesn't say where its picture is, but macOS has it.
    if let now, let at = all.firstIndex(where: { $0.app == now.app && $0.title == now.title && $0.artwork == nil }) {
      all[at].artwork = now.artwork
    }
    guard let now, !NotchPlayer.allCases.contains(where: { $0.rawValue == now.app }) else { return all }
    let title = MediaScript.clean(now.title)
    if all.contains(where: { $0.app == now.app && $0.title == title }) { return all }
    let tab = tabs.first { $0.app == now.app && $0.title == title }
    let name =
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: now.app)?.deletingPathExtension().lastPathComponent
      ?? now.app
    all.append(
      MediaSource(
        place: .tab(browser: now.app, window: "now", tab: "now"), title: title,
        detail: tab?.detail ?? (now.artist.isEmpty ? name : now.artist), playing: now.playing,
        artwork: tab?.artwork ?? now.artwork, remote: true))
    return all
  }

  private func publish() {
    defer { detailed.send() }
    guard Date().timeIntervalSince(pressed) > 2.5 else { return }
    // Players first, then tabs, in an order that doesn't jump about.
    let all = Self.merge(
      players: NotchPlayer.allCases.flatMap { found[$0.rawValue] ?? [] },
      tabs: FocusGuard.browsers.sorted().flatMap { found[$0] ?? [] }, now: now)
    let started = all.first { source in
      source.playing == true && !sources.contains { $0.id == source.id && $0.playing == true }
    }
    if all != sources { sources = all }
    if all.contains(where: { $0.playing == true }) { heard = Date() }
    if started != nil { dismissed = false }
    let visible = !dismissed && !all.isEmpty && Date().timeIntervalSince(heard) < Self.lingers
    if audible != visible { audible = visible }
    // Turn to whatever starts, and stay with it when it pauses.
    if let started {
      selection = started.id
    } else if selection == nil || !all.contains(where: { $0.id == selection }) {
      selection = all.first { $0.playing == true }?.id
    }
  }

  func dismiss() {
    dismissed = true
    audible = false
  }

  /// Goes to where it is playing: the app, and in a browser the tab.
  func open(_ source: MediaSource) {
    bringForward(source.app)
    guard case .tab = source.place, FocusGuard.browsers.contains(source.app) else { return }
    FocusGuard.script(MediaScript.reveal(source.app, title: source.title)) { _, _ in }
  }

  /// The shelf is never the active app, and macOS ignores `activate()` from one that isn't.
  /// Asking it to open the app, which is already running, is honoured.
  private func bringForward(_ app: String) {
    guard Self.running(app), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return }
    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
  }

  /// True for a video or episode that can be moved through, where there is no next track.
  func scrubs(_ source: MediaSource) -> Bool { source.remote && (now?.duration ?? 0) > 0 }

  private func send(_ source: MediaSource, _ command: MediaCommand) {
    guard Self.running(source.app) else { return }
    if source.remote {
      // These reach whatever macOS has as playing, which is the source they are shown for.
      guard now?.app == source.app else { return }
      guard AXIsProcessTrusted() else {
        bringForward(source.app)
        return
      }
      return DockSound.press(command)
    }
    FocusGuard.script(MediaScript.control(source, command)) { [weak self] _, _ in
      self?.refresh(asked: true)
    }
  }

  private func set(_ id: String, playing: Bool) {
    pressed = Date()
    sources = sources.map {
      var source = $0
      if source.id == id { source.playing = playing }
      return source
    }
  }

  /// Starting one quiets the others, so switching takes one press.
  func toggle() {
    guard let source = current else { return }
    selection = source.id
    if source.playing == true {
      set(source.id, playing: false)
      return send(source, .pause)
    }
    for other in sources where other.id != source.id && other.playing == true {
      set(other.id, playing: false)
      send(other, .pause)
    }
    set(source.id, playing: true)
    send(source, .play)
  }

  func skip(_ command: MediaCommand) {
    if let source = current { send(source, command) }
  }

  /// Moves through what is playing without leaving it.
  func seek(by seconds: Int) {
    guard let source = current, scrubs(source), now?.app == source.app else { return }
    NowPlaying.seek(by: seconds) { [weak self] in self?.refresh(asked: true) }
  }

  func seek(to seconds: Double) {
    guard let source = current else { return }
    let done: @MainActor () -> Void = { [weak self] in self?.refresh(asked: true) }
    if source.remote {
      if now?.app == source.app { NowPlaying.seek(to: seconds, then: done) }
    } else if Self.running(source.app), let script = MediaScript.seek(source, to: seconds) {
      FocusGuard.script(script) { _, _ in done() }
    }
  }

  /// Switches to another source. If something was playing, the new one takes over.
  func pick(_ id: String) {
    let wasPlaying = sources.contains { $0.playing == true }
    select(id)
    if wasPlaying, current?.playing != true { toggle() }
  }
}

/// What is playing, with its controls and a menu of sources and speakers.
struct PlayerWidget: View {
  @ObservedObject private var media = DockMedia.shared

  @Environment(\.dockCompact) private var compact
  @Environment(\.dockZoom) private var zoom

  private func pt(_ size: CGFloat) -> CGFloat { size / zoom }

  var body: some View {
    HStack(spacing: pt(8)) {
      if let source = media.current {
        artwork(source)
        VStack(alignment: .leading, spacing: 2) {
          Text(source.title).font(.system(size: pt(13), weight: .semibold))
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { media.open(source) }
          HStack(spacing: pt(2)) {
            button("backward.fill", "Previous") { media.skip(.previous) }
            if media.scrubs(source) { button("gobackward.10", "Back 10 seconds") { media.seek(by: -10) } }
            button(source.playing == true ? "pause.fill" : "play.fill", "Play or pause", media.toggle)
            if media.scrubs(source) { button("goforward.10", "Forward 10 seconds") { media.seek(by: 10) } }
            button("forward.fill", "Next") { media.skip(.next) }
            Spacer(minLength: 2)
            Button { DockSourcePanel.toggle(media) } label: {
              HStack(spacing: pt(2)) {
                icon(source.app).frame(width: pt(16), height: pt(16))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: pt(8), weight: .bold))
              }
              .frame(minHeight: pt(18)).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Switch source or speaker")
            .accessibilityLabel("Switch source or speaker")
          }
        }
        .help(source.title)
      } else {
        Image(systemName: "play.slash").font(.system(size: 18)).foregroundStyle(.secondary)
        Text("Nothing to play. Open Spotify, Music or a video in your browser.")
          .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(.horizontal, 4)
    .overlay(alignment: .topTrailing) {
      Button("Close Player", systemImage: "xmark", action: media.dismiss)
        .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: pt(9), weight: .bold)).opacity(0.7)
        .frame(width: pt(16), height: pt(16)).contentShape(Rectangle())
    }
    .transition(.scale(scale: 0.6).combined(with: .opacity))
  }

  private func icon(_ app: String) -> some View {
    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app)
    return Image(nsImage: NSWorkspace.shared.icon(forFile: url?.path ?? "/Applications")).resizable()
  }

  private func artwork(_ source: MediaSource) -> some View {
    AsyncImage(url: source.artwork) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: {
      icon(source.app)
    }
    .frame(width: compact ? 54 : 50, height: compact ? 54 : 50).clipShape(RoundedRectangle(cornerRadius: 9))
    .contentShape(Rectangle())
    .onTapGesture { media.open(source) }
    .help("Show \(source.title)")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { media.open(source) }
  }

  private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
    Button(label, systemImage: symbol, action: action).labelStyle(.iconOnly).buttonStyle(.plain)
      .font(.system(size: pt(14))).frame(minWidth: pt(22), minHeight: pt(18)).contentShape(Rectangle())
  }
}

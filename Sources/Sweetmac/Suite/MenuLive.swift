import AppKit
import Combine

/// What the panel's live tiles read while it is open. Each source starts when a tile first asks and
/// all of them stop when the panel closes; none of them polls.
@MainActor final class MenuLive: ObservableObject {
  /// Nil for an output without a volume control.
  @Published private(set) var volume: Double?
  @Published private(set) var muted = false
  /// Nil for a display whose brightness can't be changed.
  @Published private(set) var brightness: Double?
  @Published private(set) var track: Track?
  @Published private(set) var artwork: NSImage?

  private let sample: Bool
  private let display: CGDirectDisplayID
  private var output: NotchVolume?
  private var media: NotchMedia?
  private var observers: Set<AnyCancellable> = []

  var hasBrightness: Bool { brightness != nil }

  init(display: CGDirectDisplayID = CGMainDisplayID()) {
    sample = false
    self.display = display
    brightness = ScreenBrightness.shared?.level(display).map(Double.init)
  }

  /// Made-up readings that touch nothing on this Mac, for drawing the panel in tests.
  init(sample track: Track?, volume: Double?, brightness: Double?) {
    sample = true
    display = 0
    self.track = track
    self.volume = volume
    self.brightness = brightness
  }

  func watchVolume() {
    guard !sample, output == nil else { return }
    let output = NotchVolume()
    output.changed = { [weak self] level, muted in
      self?.volume = Double(level)
      self?.muted = muted
    }
    output.start()
    self.output = output
    volume = output.level.map(Double.init)
    muted = output.muted
  }

  func watchMedia() {
    guard !sample, media == nil else { return }
    let media = NotchMedia()
    media.$track.sink { [weak self] in self?.track = $0 }.store(in: &observers)
    media.$artwork.sink { [weak self] in self?.artwork = $0 }.store(in: &observers)
    media.start()
    self.media = media
  }

  func setVolume(_ level: Double) {
    volume = level
    guard let output else { return }
    if muted, output.set(muted: false) { muted = false }
    output.set(level: Float(level))
  }

  func setBrightness(_ level: Double) {
    brightness = level
    if !sample { _ = ScreenBrightness.shared?.set(Float(level), on: display) }
  }

  func playPause() { media?.playPause() }
  func next() { media?.next() }
  func previous() { media?.previous() }

  func stop() {
    output?.stop()
    output = nil
    media?.stop()
    media = nil
    observers = []
  }
}

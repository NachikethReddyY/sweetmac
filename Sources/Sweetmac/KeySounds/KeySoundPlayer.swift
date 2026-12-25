import AVFoundation

/// Plays ready-made buffers through a few player nodes. Everything happens on its own queue, so
/// starting the audio device never holds up the app.
final class KeySoundPlayer: @unchecked Sendable {
  /// The audio device is let go this long after the last key.
  static let idle = 20.0
  /// A sound later than this feels detached from its key, so it is skipped.
  static let latest = 0.15

  private struct Sound: Hashable {
    let key: KeyClass
    let released: Bool
  }

  private let queue = DispatchQueue(label: "KeySoundPlayer", qos: .userInteractive)
  private let format = AVAudioFormat(standardFormatWithSampleRate: KeySound.rate, channels: 1)!
  private var style: KeySoundStyle?
  private var buffers: [Sound: [AVAudioPCMBuffer]] = [:]
  private var volume: Float = 0.5
  private var engine: AVAudioEngine?
  private var players: [AVAudioPlayerNode] = []
  private var turn = 0
  private var lastTake = 0
  private var sleep: DispatchWorkItem?
  private var change: NSObjectProtocol?

  /// Makes the sounds of a style ahead of time.
  func prepare(_ style: KeySoundStyle, volume: Double) {
    queue.async { [self] in
      self.volume = Float(volume)
      engine?.mainMixerNode.outputVolume = self.volume
      guard style != self.style else { return }
      self.style = style
      for key in KeyClass.allCases {
        for released in [false, true] {
          buffers[Sound(key: key, released: released)] = (0..<KeySound.takes).compactMap {
            Self.buffer(KeySound.samples(style, key, released: released, take: $0), format)
          }
        }
      }
    }
  }

  /// `pressed` is the system uptime when the key moved. `silent` is asked on the queue, as it may be slow.
  func play(
    _ key: KeyClass, released: Bool, pressed: TimeInterval, unless silent: @escaping @Sendable () -> Bool = { false }
  ) {
    queue.async { [self] in
      guard !silent(), let takes = buffers[Sound(key: key, released: released)], !takes.isEmpty, wake() else { return }
      rest()
      guard ProcessInfo.processInfo.systemUptime - pressed < Self.latest else { return }
      // Any take but the last one.
      lastTake = (lastTake + .random(in: 1..<takes.count)) % takes.count
      turn = (turn + 1) % players.count
      players[turn].scheduleBuffer(takes[lastTake], at: nil, options: .interrupts)
    }
  }

  func stop() {
    queue.async { [self] in
      sleep?.cancel()
      letGo()
      style = nil
      buffers = [:]
    }
  }

  private func wake() -> Bool {
    if engine?.isRunning == true { return true }
    letGo()
    let engine = AVAudioEngine()
    guard engine.outputNode.outputFormat(forBus: 0).sampleRate > 0 else { return false }
    // Ask for a short device buffer: 128 frames is under 3 ms.
    if let unit = engine.outputNode.audioUnit {
      var frames: UInt32 = 128
      AudioUnitSetProperty(
        unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &frames,
        UInt32(MemoryLayout<UInt32>.size))
    }
    let players = (0..<8).map { _ in AVAudioPlayerNode() }
    for player in players {
      engine.attach(player)
      engine.connect(player, to: engine.mainMixerNode, format: format)
    }
    engine.mainMixerNode.outputVolume = volume
    do { try engine.start() } catch { return false }
    players.forEach { $0.play() }
    self.engine = engine
    self.players = players
    // Headphones came or went: build a new one for the next key.
    change = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
    ) { [weak self, weak engine] _ in
      self?.queue.async {
        guard let self, self.engine === engine else { return }
        self.letGo()
      }
    }
    return true
  }

  /// A running audio device uses power and keeps the Mac from sleeping.
  private func rest() {
    sleep?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.letGo() }
    sleep = work
    queue.asyncAfter(deadline: .now() + Self.idle, execute: work)
  }

  private func letGo() {
    change.map(NotificationCenter.default.removeObserver)
    change = nil
    engine?.stop()
    engine = nil
    players = []
  }

  static func buffer(_ samples: [Float], _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
      let channel = buffer.floatChannelData?[0]
    else { return nil }
    buffer.frameLength = buffer.frameCapacity
    for (index, sample) in samples.enumerated() { channel[index] = sample }
    return buffer
  }
}

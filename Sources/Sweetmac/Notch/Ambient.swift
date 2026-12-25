import AVFoundation

/// Background sound made on the spot from noise, so there are no recordings to ship.
@MainActor final class Ambient: ObservableObject {
  static let shared = Ambient()

  enum Kind: String, CaseIterable {
    case calm = "Calm", rain = "Rain", waves = "Waves", fan = "Fan"
  }

  @Published private(set) var playing: Kind?
  private var engine: AVAudioEngine?

  func toggle(_ kind: Kind) {
    let same = playing == kind
    stop()
    guard !same else { return }
    let engine = AVAudioEngine()
    let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
    guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
    let generator = Noise(kind, rate: Float(rate))
    let source = AVAudioSourceNode(format: format) { _, _, frames, buffers in
      let list = UnsafeMutableAudioBufferListPointer(buffers)
      for frame in 0..<Int(frames) {
        let value = generator.next()
        for buffer in list { buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = value }
      }
      return noErr
    }
    engine.attach(source)
    engine.connect(source, to: engine.mainMixerNode, format: format)
    engine.mainMixerNode.outputVolume = 0.35
    do { try engine.start() } catch { return }
    self.engine = engine
    playing = kind
  }

  func stop() {
    engine?.stop()
    engine = nil
    playing = nil
  }
}

/// One sample at a time. Only the audio thread touches it, and it never allocates.
final class Noise: @unchecked Sendable {
  private let kind: Ambient.Kind
  private let rate: Float
  private var seed: UInt32 = 0x9E37_79B9
  private var brown: Float = 0
  private var soft: Float = 0
  private var drop: Float = 0
  private var time: Float = 0

  init(_ kind: Ambient.Kind, rate: Float) {
    self.kind = kind
    self.rate = rate
  }

  private func white() -> Float {
    seed ^= seed << 13
    seed ^= seed >> 17
    seed ^= seed << 5
    return Float(seed) / Float(UInt32.max) * 2 - 1
  }

  func next() -> Float {
    let white = white()
    // Brown noise: white noise that leaks back towards silence.
    brown = (brown + white * 0.02) / 1.02
    time += 1 / rate
    if time > 1000 { time -= 1000 }
    let value: Float
    switch kind {
    case .calm:
      value = brown * 3
    case .rain:
      soft += (white - soft) * 0.25
      // Now and then a nearer drop.
      if seed % 2400 == 0 { drop = 0.6 }
      drop *= 0.995
      value = soft * 0.55 + white * drop * 0.5
    case .waves:
      // A swell every ten seconds or so.
      let swell = 0.5 - 0.5 * cos(time * 2 * .pi * 0.1)
      soft += (white - soft) * 0.06
      value = brown * (0.8 + 3 * swell) + soft * swell * swell * 0.7
    case .fan:
      soft += (white - soft) * 0.08
      value = soft * 1.4 + sin(time * 2 * .pi * 100) * 0.03
    }
    return max(-1, min(1, value))
  }
}

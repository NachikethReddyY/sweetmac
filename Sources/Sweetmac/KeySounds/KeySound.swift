import Foundation

/// All that is ever kept of a key press, and only while its sound starts.
enum KeyClass: CaseIterable {
  case letter, space, enter, delete

  init(keyCode: UInt16) {
    switch keyCode {
    case 49: self = .space
    case 36, 76: self = .enter
    case 51, 117: self = .delete
    default: self = .letter
    }
  }

  /// Bigger keys sound lower.
  fileprivate var pitch: Double {
    switch self {
    case .letter: 1
    case .delete: 0.9
    case .enter: 0.8
    case .space: 0.7
    }
  }
}

enum KeySoundStyle: String, CaseIterable, Identifiable {
  case soft = "Soft", clicky = "Clicky", deep = "Deep"

  var id: Self { self }

  /// What one hit is made of: ringing tones from the case, and a burst of noise from the contact.
  fileprivate struct Hit {
    var tones: [(hz: Double, level: Double, decay: Double)]
    var noise: Double
    var noiseDecay: Double
    /// Noise above this is softened.
    var cutoff: Double
    var attack: Double
  }

  fileprivate var hit: Hit {
    switch self {
    case .soft:
      Hit(
        tones: [(210, 1, 0.018), (430, 0.5, 0.012), (900, 0.18, 0.006)], noise: 0.35, noiseDecay: 0.007, cutoff: 1400,
        attack: 0.0015)
    case .clicky:
      Hit(
        tones: [(420, 0.5, 0.012), (1850, 0.35, 0.006), (3400, 0.3, 0.004)], noise: 0.8, noiseDecay: 0.004, cutoff: 9000,
        attack: 0.0002)
    case .deep:
      Hit(
        tones: [(125, 1, 0.032), (260, 0.8, 0.024), (540, 0.35, 0.012)], noise: 0.3, noiseDecay: 0.006, cutoff: 2200,
        attack: 0.0006)
    }
  }
}

/// Key sounds worked out from tones and noise, so there are no recordings to ship.
enum KeySound {
  static let rate = 48_000.0
  static let length = 0.16
  /// Takes of each sound, so that repeats differ.
  static let takes = 6

  /// One sound. The same take always comes out the same.
  static func samples(_ style: KeySoundStyle, _ key: KeyClass, released: Bool = false, take: Int) -> [Float] {
    var random = KeyNoise(take: take)
    var output = [Double](repeating: 0, count: Int(rate * length))
    let hit = style.hit
    let pitch = key.pitch * (released ? 1.35 : 1) * (1 + 0.03 * random.next())

    func strike(after delay: Double, level: Double, pitch: Double) {
      let start = Int(delay * rate)
      let tones = hit.tones.map {
        (step: $0.hz * pitch * 2 * .pi / rate, level: $0.level * (1 + 0.15 * random.next()), decay: $0.decay / pitch)
      }
      let soften = 1 - exp(-2 * .pi * hit.cutoff * pitch / rate)
      var soft = 0.0
      for index in start..<output.count {
        let time = Double(index - start) / rate
        soft += (random.next() - soft) * soften
        var value = soft * hit.noise * exp(-time / hit.noiseDecay)
        for tone in tones { value += sin(tone.step * Double(index - start)) * tone.level * exp(-time / tone.decay) }
        output[index] += value * level * min(1, time / hit.attack)
      }
    }

    strike(after: 0, level: 1, pitch: pitch)
    // The click of the switch, then the key reaching the bottom.
    if style == .clicky && !released { strike(after: 0.008, level: 0.6, pitch: pitch * 0.8) }
    // Long keys rattle a little on their stabilisers.
    if key == .space || key == .enter { strike(after: 0.011, level: 0.25, pitch: pitch * 1.6) }

    let peak = output.map(abs).max() ?? 1
    let level = (released ? 0.18 : 0.5) * (1 + 0.08 * random.next())
    let fade = Double(output.count) * 0.3
    return output.enumerated().map { index, value in
      Float(value / peak * level * min(1, Double(output.count - 1 - index) / fade))
    }
  }
}

private struct KeyNoise {
  private var seed: UInt32

  init(take: Int) { seed = 0x9E37_79B9 &+ UInt32(take) &* 0x6C07_8965 }

  /// From -1 to 1.
  mutating func next() -> Double {
    seed ^= seed << 13
    seed ^= seed >> 17
    seed ^= seed << 5
    return Double(seed) / Double(UInt32.max) * 2 - 1
  }
}

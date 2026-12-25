import AVFoundation
import SwiftUI
import XCTest

@testable import Sweetmac

final class KeySoundsTests: XCTestCase {
  func testKeysAreOnlyToldApartByKind() {
    XCTAssertEqual(KeyClass(keyCode: 49), .space)
    XCTAssertEqual([36, 76].map(KeyClass.init), [.enter, .enter])
    XCTAssertEqual([51, 117].map(KeyClass.init), [.delete, .delete])
    // A, 1, Tab, Escape and an arrow.
    for code: UInt16 in [0, 18, 48, 53, 123] { XCTAssertEqual(KeyClass(keyCode: code), .letter) }
  }

  func testHeldAndSentKeysAreSilent() {
    func sounds(released: Bool = false, repeated: Bool = false, sender: Int64 = 0, releases: Bool = false) -> Bool {
      KeySounds.sounds(released: released, repeated: repeated, sender: sender, releases: releases)
    }
    XCTAssertTrue(sounds())
    XCTAssertFalse(sounds(repeated: true))
    XCTAssertFalse(sounds(sender: 400))
    XCTAssertFalse(sounds(released: true))
    XCTAssertTrue(sounds(released: true, releases: true))
  }

  func testEverySoundIsShortAudibleAndClean() throws {
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: KeySound.rate, channels: 1))
    for style in KeySoundStyle.allCases {
      for key in KeyClass.allCases {
        for released in [false, true] {
          for take in 0..<KeySound.takes {
            let samples = KeySound.samples(style, key, released: released, take: take)
            let name = "\(style) \(key) \(released) \(take)"
            let peak = samples.map(abs).max() ?? 0
            XCTAssertTrue(samples.allSatisfy(\.isFinite), name)
            XCTAssertLessThan(peak, 0.6, name)
            XCTAssertGreaterThan(peak, released ? 0.1 : 0.4, name)
            // Heard at once, and gone without a click at the end.
            XCTAssertGreaterThan(samples.prefix(480).map(abs).max() ?? 0, peak * 0.3, name)
            XCTAssertEqual(samples.last ?? 1, 0, accuracy: 0.0001, name)
            XCTAssertLessThan(Double(samples.count) / KeySound.rate, 0.2, name)
            XCTAssertEqual(KeySoundPlayer.buffer(samples, format)?.frameLength, UInt32(samples.count), name)
          }
        }
      }
    }
  }

  func testStylesKeysAndTakesDiffer() {
    /// How much of a sound is high: rapid change against size.
    func brightness(_ style: KeySoundStyle, _ key: KeyClass) -> Float {
      let samples = KeySound.samples(style, key, take: 0)
      let change = zip(samples.dropFirst(), samples).reduce(Float(0)) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }
      return (change / samples.reduce(0) { $0 + $1 * $1 }).squareRoot()
    }
    let clicky = brightness(.clicky, .letter)
    let soft = brightness(.soft, .letter)
    let deep = brightness(.deep, .letter)
    XCTAssertGreaterThan(clicky, soft * 2)
    XCTAssertGreaterThan(soft, deep * 1.2)
    let sounds = KeyClass.allCases.map { KeySound.samples(.deep, $0, take: 0) }
    XCTAssertEqual(Set(sounds).count, sounds.count)
    let takes = (0..<KeySound.takes).map { KeySound.samples(.soft, .letter, take: $0) }
    XCTAssertEqual(Set(takes).count, takes.count)
    XCTAssertEqual(takes[1], KeySound.samples(.soft, .letter, take: 1))
  }

  @MainActor func testSettingsAreKeptAndOffAtFirst() throws {
    let name = "keys-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let sounds = KeySounds(defaults: defaults)
    XCTAssertFalse(sounds.on)
    XCTAssertFalse(sounds.releases)
    XCTAssertTrue(sounds.quietOnMicrophone)
    sounds.on = true
    sounds.style = .deep
    sounds.volume = 0.3
    sounds.releases = true
    sounds.quietOnMicrophone = false
    let again = KeySounds(defaults: defaults)
    XCTAssertTrue(again.on && again.releases && !again.quietOnMicrophone)
    XCTAssertEqual(again.style, .deep)
    XCTAssertEqual(again.volume, 0.3)
  }

  func testNoMicrophoneIsInUseHere() {
    XCTAssertFalse(KeySounds.recordsAudio(getpid()))
  }

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawKeySounds`
  @MainActor func testDrawKeySounds() throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw these.")
    }
    _ = NSApplication.shared
    let name = "keys-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let sounds = KeySounds(defaults: defaults)
    for (on, height) in [(false, 150.0), (true, 390.0)] {
      sounds.on = on
      let view = Form { KeySoundsSettings(sounds: sounds) }.formStyle(.grouped)
      let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
      let window = NSWindow(
        contentRect: CGRect(x: -4000, y: -4000, width: 640, height: height), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.orderFrontRegardless()
      RunLoop.current.run(until: Date().addingTimeInterval(0.6))
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "key-sounds-\(on ? "on" : "off").png"))
      window.orderOut(nil)
    }
  }
}

import AppKit
import Combine
import CoreAudio

/// A soft mechanical keyboard sound for each key press, in any app. Off until turned on.
///
/// Which key it was is read once, to tell a space from a letter, and is never kept or passed on.
@MainActor final class KeySounds: ObservableObject {
  static let shared = KeySounds()

  private let defaults: UserDefaults
  @Published var on: Bool {
    didSet {
      defaults.set(on, forKey: "keySounds")
      update()
    }
  }
  @Published var style: KeySoundStyle {
    didSet {
      defaults.set(style.rawValue, forKey: "keySoundsStyle")
      prepare()
    }
  }
  /// From 0 to 1.
  @Published var volume: Double {
    didSet {
      defaults.set(volume, forKey: "keySoundsVolume")
      prepare()
    }
  }
  /// Also play a quieter sound when a key comes back up.
  @Published var releases: Bool { didSet { defaults.set(releases, forKey: "keySoundsReleases") } }
  /// No sounds while Sweetmac itself is using a microphone.
  @Published var quietOnMicrophone: Bool { didSet { defaults.set(quietOnMicrophone, forKey: "keySoundsQuiet") } }
  @Published private(set) var needsAccess = false

  private let player = KeySoundPlayer()
  private var available = false
  private var observation: AnyCancellable?
  private var monitors: [Any] = []
  private var retry: Timer?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    on = defaults.bool(forKey: "keySounds")
    style = defaults.string(forKey: "keySoundsStyle").flatMap(KeySoundStyle.init) ?? .soft
    volume = defaults.object(forKey: "keySoundsVolume") as? Double ?? 0.5
    releases = defaults.bool(forKey: "keySoundsReleases")
    quietOnMicrophone = defaults.object(forKey: "keySoundsQuiet") as? Bool ?? true
  }

  /// Works while Switches is turned on.
  func observe() {
    observation = UtilityStore.shared.$installations
      .map { $0["switches"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] on in
        self?.available = on
        self?.update()
      }
  }

  func requestAccess() {
    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
  }

  /// One key press, to hear the style. It may wait for the audio device to start.
  func playSample() {
    player.prepare(style, volume: volume)
    player.play(.letter, released: false, pressed: ProcessInfo.processInfo.systemUptime + 1)
  }

  // MARK: Listening

  private func update() {
    guard on && available else {
      retry?.invalidate()
      retry = nil
      listen(false)
      player.stop()
      needsAccess = false
      return
    }
    guard retry == nil else { return }
    prepare()
    refresh()
    // Permission can be given or taken away at any time.
    let retry = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    retry.tolerance = 0.5
    RunLoop.main.add(retry, forMode: .common)
    self.retry = retry
  }

  private func prepare() { if on && available { player.prepare(style, volume: volume) } }

  private func refresh() {
    let trusted = AXIsProcessTrusted()
    if needsAccess == trusted { needsAccess = !trusted }
    listen(trusted)
  }

  /// These only watch: they can't hold up, change or stop a key.
  private func listen(_ on: Bool) {
    guard on == monitors.isEmpty else { return }
    monitors.forEach(NSEvent.removeMonitor)
    monitors = []
    guard on else { return }
    let keys: NSEvent.EventTypeMask = [.keyDown, .keyUp]
    let others = NSEvent.addGlobalMonitorForEvents(matching: keys) { [weak self] event in
      MainActor.assumeIsolated { self?.hear(event) }
    }
    let own = NSEvent.addLocalMonitorForEvents(matching: keys) { [weak self] event in
      MainActor.assumeIsolated { self?.hear(event) }
      return event
    }
    monitors = [others, own].compactMap { $0 }
  }

  private func hear(_ event: NSEvent) {
    let released = event.type == .keyUp
    guard
      Self.sounds(
        released: released, repeated: !released && event.isARepeat,
        sender: event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0, releases: releases),
      !(quietOnMicrophone && Self.recordsVoice)
    else { return }
    let quiet = quietOnMicrophone
    player.play(KeyClass(keyCode: event.keyCode), released: released, pressed: event.timestamp) {
      quiet && Self.recordsAudio(getpid())
    }
  }

  /// Not for a held key repeating, nor for keys sent by an app, such as a paste.
  nonisolated static func sounds(released: Bool, repeated: Bool, sender: Int64, releases: Bool) -> Bool {
    !repeated && sender == 0 && (!released || releases)
  }

  // MARK: Microphone

  /// A screen recording with a voice. It captures sound through a system service, which the check
  /// below may not see.
  private static var recordsVoice: Bool { ShotRecorder.shared.isActive && ShotRecorder.shared.options.microphone }

  /// Whether macOS says this process has an audio input running, as dictation does.
  nonisolated static func recordsAudio(_ pid: pid_t) -> Bool {
    func read(_ selector: AudioObjectPropertySelector, of object: AudioObjectID, for pid: pid_t? = nil) -> UInt32 {
      var address = AudioObjectPropertyAddress(
        mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
      let qualifier = UInt32(pid == nil ? 0 : MemoryLayout<pid_t>.size)
      var pid = pid ?? 0
      var value: UInt32 = 0
      var size = UInt32(MemoryLayout<UInt32>.size)
      AudioObjectGetPropertyData(object, &address, qualifier, &pid, &size, &value)
      return value
    }
    let process = read(
      kAudioHardwarePropertyTranslatePIDToProcessObject, of: AudioObjectID(kAudioObjectSystemObject), for: pid)
    return process != kAudioObjectUnknown && read(kAudioProcessPropertyIsRunningInput, of: process) != 0
  }
}

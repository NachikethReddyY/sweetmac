import AppKit
import Carbon.HIToolbox
import Dictation

/// What holding or tapping the shortcut means.
struct SkyHold: Equatable {
  enum State: Equatable { case idle, pressed(wasOpen: Bool), talking }
  enum Action: Equatable { case none, open, close, listen, send }
  /// Held longer than this, it is a question by voice.
  static let delay: TimeInterval = 0.35
  private(set) var state = State.idle

  mutating func press(open: Bool) -> Action {
    guard state == .idle else { return .none }
    state = .pressed(wasOpen: open)
    return .open
  }

  /// The delay is over and the keys are still down.
  mutating func held() -> Action {
    guard case .pressed = state else { return .none }
    state = .talking
    return .listen
  }

  mutating func release() -> Action {
    defer { state = .idle }
    switch state {
    case .pressed(let wasOpen): return wasOpen ? .close : .none
    case .talking: return .send
    case .idle: return .none
    }
  }

  mutating func cancel() { state = .idle }
}

/// Hears one question and writes it down, on this Mac, with the same speech models as Dictation.
@MainActor protocol SkyHearing: AnyObject {
  /// Why it can't listen, or nil. Asks for the microphone the first time.
  func refusal() -> String?
  func start() throws
  func finish() async throws -> String
  func cancel()
}

@MainActor final class SkyEars: SkyHearing {
  private var recorder: DictationRecorder?

  /// Apple's model on macOS 26, else Dictation's Parakeet when it is already downloaded.
  static var engine: (any DictationEngine)? {
    if #available(macOS 26.0, *) { return AppleSpeechEngine(language: "") }
    return ParakeetEngine.isDownloaded(.parakeetV3) ? ParakeetEngine(kind: .parakeetV3) : nil
  }

  func refusal() -> String? {
    switch Permission.microphone.status {
    case .allowed: return nil
    case .notAsked:
      Permission.microphone.request {}
      return "Allow the microphone, then hold the shortcut again."
    case .off: return "Sweetmac may not use the microphone. Allow it in System Settings, Privacy & Security."
    }
  }

  func start() throws {
    let recorder = DictationRecorder()
    try recorder.start(microphoneID: "")
    self.recorder = recorder
  }

  func finish() async throws -> String {
    guard let recorder, let engine = Self.engine else { return "" }
    self.recorder = nil
    let samples = recorder.stop()
    recorder.close()
    guard SpeechAudio.canTranscribe(samples) else { return "" }
    let text = try await engine.transcribe(samples, vocabulary: [])
    await engine.unload()
    return text
  }

  func cancel() {
    recorder?.abort()
    recorder?.close()
    recorder = nil
  }
}

/// Tells Sky High when its shortcut is let go. The app's own handler hears only presses.
@MainActor enum SkyRelease {
  private static var handler: EventHandlerRef?

  static func watch() {
    guard handler == nil else { return }
    var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ in
        var key = EventHotKeyID()
        guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
          nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr, key.signature == 0x5357_4D43,
          key.id == GlobalShortcut.skyHighID
        else { return OSStatus(eventNotHandledErr) }
        MainActor.assumeIsolated { SkyHigh.shared.released() }
        return noErr
      }, 1, &type, nil, &handler)
  }
}

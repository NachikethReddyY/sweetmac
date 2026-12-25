import Foundation
import Observation

/// Which model turns speech into text.
public enum SpeechEngineKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case parakeetV3
    case parakeetV2
    case apple
    case cloud

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .parakeetV3: "Parakeet v3 (local, recommended)"
        case .parakeetV2: "Parakeet v2 (local, English only)"
        case .apple: "Apple on-device speech"
        case .cloud: "Cloud or local server (OpenAI-compatible)"
        }
    }

    public var detail: String {
        switch self {
        case .parakeetV3: "NVIDIA Parakeet on the Neural Engine. 25 European languages, punctuation included. One download of about 500 MB."
        case .parakeetV2: "The English-only Parakeet. A good choice if you only dictate in English. One download of about 500 MB."
        case .apple: "The speech model that ships with macOS 26 and later. Nothing extra to keep in memory; many languages."
        case .cloud: "Sends the recording to the address you configure, such as Groq, OpenAI or a server on this Mac."
        }
    }

    public var isParakeet: Bool { self == .parakeetV3 || self == .parakeetV2 }
}

/// What happens to other sound while recording.
public enum OtherAudio: String, Codable, CaseIterable, Sendable, Identifiable {
    case leave
    case lower
    case pause

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .leave: "Leave it playing"
        case .lower: "Lower the volume"
        case .pause: "Pause media"
        }
    }
}

/// Where the recorder pill sits.
public enum IndicatorPlacement: String, Codable, CaseIterable, Sendable, Identifiable {
    case followDisplay
    case followPointer
    case fixed

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .followDisplay: "Bottom of the display the mouse is on"
        case .followPointer: "Beside the mouse pointer"
        case .fixed: "Stay on the display it appeared on"
        }
    }
}

/// What tidies the transcript after speech recognition.
extension CleanupKind {
    var usesS1: Bool { self == .s1mini || self == .s1Apple }
}

public enum CleanupKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case apple
    case s1Apple
    case s1mini
    case cloud
    case rules
    case off

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .apple: "Apple Intelligence (on this Mac)"
        case .s1Apple: "S1-mini, then Apple Intelligence (on this Mac)"
        case .s1mini: "S1-mini by Superwhisper (on this Mac)"
        case .cloud: "Cloud or local server (OpenAI-compatible)"
        case .rules: "Basic rules only"
        case .off: "Off: insert exactly what was heard"
        }
    }
}

/// A modifier key that is held (or double-tapped) to dictate.
public enum TriggerKey: String, Codable, CaseIterable, Sendable, Identifiable {
    case fn
    case rightCommand
    case rightOption
    case rightControl
    case none

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fn: "fn / 🌐"
        case .rightCommand: "Right ⌘"
        case .rightOption: "Right ⌥"
        case .rightControl: "Right ⌃"
        case .none: "None (shortcut only)"
        }
    }

    /// For use inside a sentence.
    public var shortTitle: String {
        self == .fn ? "🌐" : title
    }

    /// Physical key code reported by `flagsChanged` events.
    public var keyCode: UInt16? {
        switch self {
        case .fn: 63
        case .rightCommand: 54
        case .rightOption: 61
        case .rightControl: 62
        case .none: nil
        }
    }

    /// The bit in the event flags that is set while this exact key is down.
    /// Right-hand modifiers use the device-dependent bits, so the left-hand
    /// key does not count.
    public var flagMask: UInt64 {
        switch self {
        case .fn: 0x0080_0000
        case .rightCommand: 0x0000_0010
        case .rightOption: 0x0000_0040
        case .rightControl: 0x0000_2000
        case .none: 0
        }
    }

    /// Whether `flags` show this exact key down.
    public func isDown(in flags: UInt64) -> Bool {
        flags & flagMask != 0
    }
}

/// How text gets into the app in front.
public enum InsertionMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case automatic
    case paste
    case type

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: "Automatic (paste, but type where pasting is blocked)"
        case .paste: "Always paste"
        case .type: "Always type it out"
        }
    }

    /// Pages known to throw pasted text away.
    static let pasteBlockingTitles = ["monkeytype"]

    public func shouldType(windowTitle: String?) -> Bool {
        switch self {
        case .paste: false
        case .type: true
        case .automatic:
            Self.pasteBlockingTitles.contains { windowTitle?.localizedCaseInsensitiveContains($0) == true }
        }
    }
}

/// An OpenAI-compatible endpoint. The API key lives in the Keychain, never here.
public struct CloudEndpoint: Codable, Equatable, Sendable {
    public var baseURL: String
    public var model: String

    public init(baseURL: String = "", model: String = "") {
        self.baseURL = baseURL
        self.model = model
    }
}

/// Every dictation preference. Missing keys decode to their defaults, so
/// settings written by an older build keep working.
public struct DictationSettings: Codable, Equatable, Sendable {
    public var engine: SpeechEngineKind = .parakeetV3
    public var cleanup: CleanupKind = .s1Apple
    /// The keys that start dictation, each with its own action.
    public var triggers: [TriggerBinding] = [.primary(.fn)]
    public var doubleTapHandsFree = true
    /// BCP-47 identifier for Apple speech and cloud speech, or empty for automatic.
    public var language = ""
    /// A `MicrophoneSelection`: automatic, the macOS input, or a device ID.
    public var microphoneID = MicrophoneSelection.automatic
    public var cloudSpeech = CloudEndpoint(baseURL: "https://api.groq.com/openai/v1", model: "whisper-large-v3-turbo")
    public var cloudCleanup = CloudEndpoint(baseURL: "https://api.groq.com/openai/v1", model: "")
    public var systemPrompt = CleanupPrompt.defaultSystemPrompt
    public var defaultStyleID = DictationStyle.natural.id
    public var styles = DictationStyle.builtIns
    public var appRules = AppRule.builtIns
    public var dictionary: [VocabularyEntry] = []
    public var snippets: [Snippet] = []
    public var removeFillers = true
    public var spokenCommands = true
    public var numbersAsDigits = false
    public var smartSpacing = true
    public var insertion: InsertionMethod = .automatic
    /// Skips the cleanup model when a short sentence has nothing to fix.
    public var skipCleanSentences = true
    /// Applies only to remote cleanup. A cold local model may still be loading.
    public var limitCleanupWait = true

    var usesRemoteCleanup: Bool { cleanup == .cloud && !cloudCleanup.isLoopback }

    func interactiveTimeout(for text: String, style: DictationStyle) -> Duration? {
        guard usesRemoteCleanup else { return nil }
        // Explicit rewrites (for example translation) need the model to finish.
        if limitCleanupWait && !style.allowRewrite { return .seconds(3) }
        return .seconds(10 + text.count / 150)
    }
    /// A neural model cuts background noise before transcription.
    public var noiseRemoval: NoiseRemovalLevel = .off
    /// Silero voice detection: trims silence and ignores empty recordings.
    public var voiceDetection = true
    public var transcribeWhileRecording = true
    /// Watches for edits to dictated text and learns spellings from them.
    public var learnCorrections = true
    public var autoAddCorrections = true
    public var suggestions: [CorrectionSuggestion] = []
    public var dismissedCorrections: [String] = []
    public var restoreClipboard = true
    public var sounds = true
    public var saveHistory = true
    /// Days to keep history; 0 keeps it until deleted.
    public var historyDays = 3
    /// Lowers other audio while recording, to this fraction of its volume.
    public var otherAudio: OtherAudio = .lower
    public var indicator: IndicatorPlacement = .followDisplay
    /// Saying this ends hands-free dictation.
    public var stopPhraseEnabled = true
    public var stopPhrase = StopPhrase.standard
    /// Seconds the microphone stays open after a dictation; 0 closes it.
    public var keepMicOpenSeconds = 0
    /// Cancelling a long recording takes a second press.
    public var confirmLongCancel = true
    /// Says when cleanup failed and the basic version was typed.
    public var failureNotices = true
    /// Reads names off the front window as hints.
    public var wordsOnScreen = false
    /// "hashtag", "forward slash" and spoken addresses become symbols.
    public var spokenSymbols = true
    /// Lets Apple Intelligence correct words the context shows were misheard.
    public var fixMisheard = true
    public var neutralVoice = false
    /// Types into the field you are in when text is ready, even after moving.
    public var pasteWhereYouAre = true
    public var otherAudioLevel = 0.2

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DictationSettings()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        engine = value(.engine, d.engine)
        cleanup = value(.cleanup, d.cleanup)
        if c.contains(.triggers) {
            triggers = value(.triggers, d.triggers)
        } else if let legacy = try? decoder.container(keyedBy: LegacyKeys.self),
                  let old = try? legacy.decodeIfPresent(TriggerKey.self, forKey: .trigger) {
            // Older builds stored a single modifier key.
            triggers = old == .none ? [] : [.primary(old)]
        } else {
            triggers = d.triggers
        }
        doubleTapHandsFree = value(.doubleTapHandsFree, d.doubleTapHandsFree)
        language = value(.language, d.language)
        microphoneID = value(.microphoneID, d.microphoneID)
        cloudSpeech = value(.cloudSpeech, d.cloudSpeech)
        cloudCleanup = value(.cloudCleanup, d.cloudCleanup)
        systemPrompt = value(.systemPrompt, d.systemPrompt)
        defaultStyleID = value(.defaultStyleID, d.defaultStyleID)
        styles = value(.styles, d.styles)
        appRules = value(.appRules, d.appRules)
        dictionary = value(.dictionary, d.dictionary)
        snippets = value(.snippets, d.snippets)
        removeFillers = value(.removeFillers, d.removeFillers)
        spokenCommands = value(.spokenCommands, d.spokenCommands)
        numbersAsDigits = value(.numbersAsDigits, d.numbersAsDigits)
        smartSpacing = value(.smartSpacing, d.smartSpacing)
        insertion = value(.insertion, d.insertion)
        limitCleanupWait = value(.limitCleanupWait, d.limitCleanupWait)
        skipCleanSentences = value(.skipCleanSentences, d.skipCleanSentences)
        noiseRemoval = value(.noiseRemoval, d.noiseRemoval)
        transcribeWhileRecording = value(.transcribeWhileRecording, d.transcribeWhileRecording)
        voiceDetection = value(.voiceDetection, d.voiceDetection)
        learnCorrections = value(.learnCorrections, d.learnCorrections)
        autoAddCorrections = value(.autoAddCorrections, d.autoAddCorrections)
        suggestions = value(.suggestions, d.suggestions)
        dismissedCorrections = value(.dismissedCorrections, d.dismissedCorrections)
        restoreClipboard = value(.restoreClipboard, d.restoreClipboard)
        sounds = value(.sounds, d.sounds)
        saveHistory = value(.saveHistory, d.saveHistory)
        historyDays = value(.historyDays, d.historyDays)
        otherAudio = value(.otherAudio, d.otherAudio)
        indicator = value(.indicator, d.indicator)
        stopPhraseEnabled = value(.stopPhraseEnabled, d.stopPhraseEnabled)
        stopPhrase = value(.stopPhrase, d.stopPhrase)
        keepMicOpenSeconds = value(.keepMicOpenSeconds, d.keepMicOpenSeconds)
        confirmLongCancel = value(.confirmLongCancel, d.confirmLongCancel)
        failureNotices = value(.failureNotices, d.failureNotices)
        wordsOnScreen = value(.wordsOnScreen, d.wordsOnScreen)
        spokenSymbols = value(.spokenSymbols, d.spokenSymbols)
        fixMisheard = value(.fixMisheard, d.fixMisheard)
        neutralVoice = value(.neutralVoice, d.neutralVoice)
        pasteWhereYouAre = value(.pasteWhereYouAre, d.pasteWhereYouAre)
        otherAudioLevel = value(.otherAudioLevel, d.otherAudioLevel)
    }

    private enum LegacyKeys: CodingKey { case trigger }

    /// The dictation keys that are switched on.
    public var enabledTriggers: [TriggerBinding] {
        triggers.filter { $0.isEnabled && $0.input != .modifier(.none) }
    }

    /// Whether fn / 🌐 is one of the dictation keys.
    public var usesFn: Bool {
        enabledTriggers.contains { $0.input == .modifier(.fn) }
    }

    public var primaryTrigger: TriggerBinding? { enabledTriggers.first }
}

/// Loads and saves `DictationSettings` as one JSON value in `UserDefaults`.
/// The key sits under `sweetmac.dictation.`, so "Delete its data" removes it.
@MainActor
@Observable
public final class DictationSettingsStore {
    public static let key = "sweetmac.dictation.settings"

    private let defaults: UserDefaults
    /// Called after every change.
    @ObservationIgnored public var onChange: ((_ old: DictationSettings, _ new: DictationSettings) -> Void)?
    /// Set while Settings waits for a new dictation key, so that pressing one
    /// does not start dictating.
    @ObservationIgnored var isCapturingKey = false

    public var value: DictationSettings {
        didSet {
            guard value != oldValue else { return }
            if let data = try? JSONEncoder().encode(value) {
                defaults.set(data, forKey: Self.key)
            }
            onChange?(oldValue, value)
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        value = Self.load(defaults)
    }

    /// Rereads the stored value, for after the data was deleted elsewhere.
    public func reload() {
        value = Self.load(defaults)
    }

    private static func load(_ defaults: UserDefaults) -> DictationSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(DictationSettings.self, from: data) else {
            return DictationSettings()
        }
        return settings
    }
}

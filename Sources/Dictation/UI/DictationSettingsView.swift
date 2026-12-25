import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Everything that changes how dictation listens and writes.
struct DictationSettingsView: View {
    let model: DictationPageModel
    let controller: DictationController

    private var store: DictationSettingsStore { controller.settings }

    var body: some View {
        Form {
            DictationKeySection(store: store)
            TranscriptionSection(controller: controller)
            OutputSection(store: store)
            WhileDictatingSection(store: store)
            HistorySettingsSection(controller: controller)
            Section("Shortcuts") {
                ForEach(DictationCommand.allCases) { command in
                    LabeledContent(command.title, value: command.keys)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { controller.refreshModelState() }
    }
}

struct HistorySettingsSection: View {
    let controller: DictationController

    var body: some View {
        Section {
            Toggle("Save history", isOn: controller.settings.binding(\.saveHistory))
            Picker("Keep for", selection: controller.settings.binding(\.historyDays)) {
                Text("1 day").tag(1)
                Text("3 days").tag(3)
                Text("1 week").tag(7)
                Text("30 days").tag(30)
                Text("1 year").tag(365)
                Text("Until deleted").tag(0)
            }
            LabeledContent("All history") {
                Button("Delete…", role: .destructive, action: deleteAll)
            }
        } header: {
            Text("History")
        } footer: {
            Text("Stored on this Mac. Audio is saved only when a dictation fails, and deleted once retried or after this period. Starred entries are kept.")
        }
    }

    private func deleteAll() {
        guard Confirm.destructive("Delete all dictation history?", "You can’t undo this.", action: "Delete") else { return }
        controller.deleteHistory()
    }
}

/// A row title with its explanation underneath.
struct SettingLabel: View {
    let title: String
    let detail: String

    init(_ title: String, _ detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        Text(title)
        Text(detail)
    }
}

struct TranscriptionSection: View {
    let controller: DictationController

    private var store: DictationSettingsStore { controller.settings }

    private static let languages: [(String, String)] = [
        ("", "Automatic"), ("en-US", "English (US)"), ("en-GB", "English (UK)"), ("en-IN", "English (India)"),
        ("en-SG", "English (Singapore)"), ("hi-IN", "Hindi"), ("es-ES", "Spanish"), ("fr-FR", "French"),
        ("de-DE", "German"), ("it-IT", "Italian"), ("pt-BR", "Portuguese (Brazil)"), ("zh-CN", "Chinese"),
        ("ja-JP", "Japanese"), ("ko-KR", "Korean"),
    ]

    var body: some View {
        let settings = store.value
        Section("Transcription") {
            Picker(selection: store.binding(\.engine)) {
                Text("This Mac · Parakeet v3").tag(SpeechEngineKind.parakeetV3)
                Text("This Mac · Parakeet v2 (English)").tag(SpeechEngineKind.parakeetV2)
                Text("This Mac · Apple Speech").tag(SpeechEngineKind.apple)
                Text("Cloud or Local Server").tag(SpeechEngineKind.cloud)
            } label: {
                Text("Transcribe with")
            }
            if settings.engine.isParakeet {
                LabeledContent {
                    SpeechModelControl(controller: controller)
                } label: {
                    SettingLabel("Speech model", modelDetail)
                }
            }
            if settings.engine == .cloud {
                CloudEndpointFields(endpoint: store.binding(\.cloudSpeech))
            } else {
                let available = settings.noiseRemoval == .off && !settings.wordsOnScreen
                Toggle(isOn: store.binding(\.transcribeWhileRecording)) {
                    SettingLabel("Transcribe while recording", available
                        ? "Start recognising speech as you talk. Text appears when you finish."
                        : "Turn off noise removal and words on screen to use this option.")
                }
                .disabled(!available)
            }
            Picker(selection: store.binding(\.language)) {
                ForEach(Self.languages, id: \.0) { Text($0.1).tag($0.0) }
                if !Self.languages.contains(where: { $0.0 == settings.language }) {
                    Text(settings.language).tag(settings.language)
                }
            } label: {
                SettingLabel("Language", settings.engine.isParakeet
                    ? "Parakeet works out the language itself."
                    : "Automatic uses your Mac’s language. The first use of a language downloads it.")
            }
            .disabled(settings.engine.isParakeet)
            MicrophonePicker(controller: controller)
            Picker(selection: store.binding(\.noiseRemoval)) {
                ForEach(NoiseRemovalLevel.allCases) { Text($0.title).tag($0) }
            } label: {
                SettingLabel("Noise removal", "Filters the recording on this Mac. Strong filtering can reduce accuracy.")
            }
            Toggle(isOn: store.binding(\.voiceDetection)) {
                SettingLabel("Silence filtering", settings.engine == .apple
                    ? "Apple Speech handles silence itself."
                    : "Trims silence and ignores recordings without speech.")
            }
            .disabled(settings.engine == .apple)
            Toggle(isOn: store.binding(\.removeFillers)) {
                SettingLabel("Remove filler words", "Such as “um”, “uh” and doubled words.")
            }
            Toggle(isOn: Binding(
                get: { store.value.wordsOnScreen },
                set: { on in
                    if on, !ScreenCapturer.hasPermission { ScreenCapturer.requestPermission() }
                    store.value.wordsOnScreen = on
                }
            )) {
                SettingLabel("Use words on screen", settings.wordsOnScreen && !ScreenCapturer.hasPermission
                    ? "Allow Screen Recording for this to work."
                    : "Reads names in the front window as spelling hints. No picture is saved.")
            }
        }
    }

    private var modelDetail: String {
        switch controller.modelState {
        case .needsDownload: "About 500 MB, downloaded once."
        case .preparing(let fraction): "Getting ready: \(Int(fraction * 100))%"
        case .ready: "Downloaded and ready."
        case .failed(let reason): reason
        }
    }
}

struct WhileDictatingSection: View {
    let store: DictationSettingsStore

    var body: some View {
        let settings = store.value
        Section("While Dictating") {
            Picker(selection: store.binding(\.otherAudio)) {
                ForEach(OtherAudio.allCases) { Text($0.title).tag($0) }
            } label: {
                SettingLabel("Other audio", settings.otherAudio == .pause
                    ? "Pauses music and video, then resumes what it paused."
                    : "Sound that is already playing.")
            }
            if settings.otherAudio == .lower {
                LabeledContent {
                    Slider(value: store.binding(\.otherAudioLevel), in: 0...0.9, step: 0.05).frame(width: 200)
                    Text("\(Int((settings.otherAudioLevel * 100).rounded()))%").monospacedDigit().frame(width: 42, alignment: .trailing)
                } label: {
                    SettingLabel("Volume while dictating", "Compared with the current volume.")
                }
            }
            Toggle(isOn: store.binding(\.stopPhraseEnabled)) {
                SettingLabel("Stop phrase", "Say it to finish hands-free dictation. It is left out of the text.")
            }
            if settings.stopPhraseEnabled {
                TextField("Phrase", text: store.binding(\.stopPhrase), prompt: Text(StopPhrase.standard))
            }
            Picker(selection: store.binding(\.keepMicOpenSeconds)) {
                Text("Off").tag(0)
                Text("30 seconds").tag(30)
                Text("1 minute").tag(60)
                Text("3 minutes").tag(180)
                Text("10 minutes").tag(600)
            } label: {
                SettingLabel("Keep microphone open", "The next dictation starts without waiting. macOS shows the microphone indicator.")
            }
            Picker(selection: store.binding(\.indicator)) {
                ForEach(IndicatorPlacement.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("Recording indicator")
            }
            Toggle(isOn: store.binding(\.confirmLongCancel)) {
                SettingLabel("Confirm before discarding", "After 10 seconds of recording, press Escape twice.")
            }
            Toggle(isOn: store.binding(\.failureNotices)) {
                SettingLabel("Show cleanup problems", "Says why when cleanup fails and basic text is inserted.")
            }
        }
    }
}

struct OutputSection: View {
    let store: DictationSettingsStore

    var body: some View {
        Section("Output") {
            Toggle(isOn: store.binding(\.spokenSymbols)) {
                SettingLabel("Spoken symbols", "“hashtag”, “colon”, “forward slash”, and addresses such as “github dot com”.")
            }
            Toggle(isOn: store.binding(\.spokenCommands)) {
                SettingLabel("Spoken formatting", "“New line”, “new paragraph”, “open quote” and “scratch that”.")
            }
            Toggle(isOn: store.binding(\.fixMisheard)) {
                SettingLabel("Fix misheard words", "Apple Intelligence uses the window title and nearby text, on this Mac only.")
            }
            Toggle(isOn: store.binding(\.neutralVoice)) {
                SettingLabel("Neutral voice", "Rewrites into calm, plain wording.")
            }
        }
    }
}

struct CleanupSection: View {
    let controller: DictationController

    private var store: DictationSettingsStore { controller.settings }

    var body: some View {
        let settings = store.value
        Section("Cleanup") {
            Toggle(isOn: Binding(
                get: { store.value.cleanup != .off },
                set: { store.value.cleanup = $0 ? .s1Apple : .off }
            )) {
                SettingLabel("Clean up dictation", "Fixes punctuation, self-corrections and layout. The model gets text, never audio.")
            }
            if settings.cleanup != .off {
                Picker(selection: store.binding(\.cleanup)) {
                    Text("S1-mini, then Apple Intelligence").tag(CleanupKind.s1Apple)
                    Text("Apple Intelligence").tag(CleanupKind.apple)
                    Text("S1-mini by Superwhisper").tag(CleanupKind.s1mini)
                    Text("Cloud or Local Server").tag(CleanupKind.cloud)
                    Text("Fast — Basic Rules Only").tag(CleanupKind.rules)
                } label: {
                    SettingLabel("Model", detail)
                }
                if settings.cleanup.usesS1 {
                    S1ModelRow(controller: controller)
                }
                if settings.cleanup == .cloud {
                    CloudEndpointFields(endpoint: store.binding(\.cloudCleanup))
                }
                if settings.usesRemoteCleanup {
                    Toggle(isOn: store.binding(\.limitCleanupWait)) {
                        SettingLabel("Limit cleanup to 3 seconds", "Use basic rules if the model takes longer. Voice edits and rewrite styles can take longer.")
                    }
                }
                if settings.cleanup != .rules {
                    Toggle(isOn: store.binding(\.skipCleanSentences)) {
                        SettingLabel("Skip clean sentences", "Inserts a short sentence at once when nothing needs fixing.")
                    }
                }
                Toggle(isOn: store.binding(\.numbersAsDigits)) {
                    SettingLabel("Write numbers as digits", "Can convert too much, such as “1 of the best”.")
                }
            }
        }
    }

    private var detail: String {
        switch store.value.cleanup {
        case .apple: LocalModelStatus.current.cleanupMessage
        case .s1Apple: "S1-mini removes fillers and punctuates, then Apple Intelligence formats it. Two passes take a little longer."
        case .s1mini: "A small model made only for transcripts. English. Ignores styles’ written instructions."
        case .cloud: "Your transcript is sent to this address."
        case .rules: "Filler words, spoken commands and your dictionary."
        case .off: ""
        }
    }
}

struct S1ModelRow: View {
    let controller: DictationController

    var body: some View {
        LabeledContent {
            switch controller.s1State {
            case .needsDownload: Button("Download") { controller.downloadS1() }
            case .preparing(let fraction): ProgressView(value: fraction).frame(width: 110)
            case .ready: Label("Ready", systemImage: "checkmark").foregroundStyle(.green)
            case .failed: Button("Try Again") { controller.downloadS1() }
            }
        } label: {
            SettingLabel(S1Mini.displayName, state)
        }
    }

    private var state: String {
        switch controller.s1State {
        case .needsDownload: "462 MB, downloaded once. Apache 2.0."
        case .preparing(let fraction): "Downloading: \(Int(fraction * 100))%"
        case .ready: "Downloaded. Runs on this Mac."
        case .failed(let reason): reason
        }
    }
}

import AVFoundation
import AppKit
import ApplicationServices
import Foundation
import Observation
import OSLog

public enum DictationPhase: Equatable, Sendable {
    case idle
    case recording
    case transcribing
    case polishing
    case done
    /// A short notice that clears itself.
    case message(String)
    /// The text could not be typed; it waits here to be copied.
    case recovery(text: String, reason: String)
    /// The dictionary changed, or could.
    case dictionary(DictionaryNotice)

    public var isBusy: Bool { self == .recording || self == .transcribing || self == .polishing }
}

public enum DictionaryNotice: Equatable, Sendable {
    case added([DictionaryChange])
    case removed([DictionaryChange])
    case suggested(Correction)
}

public enum SpeechModelState: Equatable, Sendable {
    case needsDownload
    case preparing(Double)
    /// Downloaded or configured; loaded on first use.
    case ready
    case failed(String)
}

/// What the controller talks to. Tests replace any of these.
@MainActor
public struct DictationServices {
    public var recorder: any AudioRecording
    public var inserter: any TextInserting
    public var keyTap: any DictationKeyTapping
    public var makeEngine: (DictationSettings) throws -> any DictationEngine
    public var makeRefiner: (DictationSettings) -> (any TextRefiner)?
    public var isDownloaded: (SpeechEngineKind) -> Bool
    public var microphoneStatus: () -> AVAuthorizationStatus
    public var requestMicrophone: () async -> Bool
    public var playSound: (String) -> Void
    /// Whether this dictation key is physically down.
    public var isInputDown: (TriggerInput) -> Bool = { _ in true }
    public var denoiser: (any NoiseRemoving)?
    public var microphones: (any MicrophoneWatching)?
    public var ducker: (any AudioDucking)?
    public var media: (any MediaPausing)?
    /// Names visible in the front window of a process.
    public var screenWords: ((pid_t) async -> [String])?
    public var failed: FailedRecordings?
    public var detector: (any SpeechDetecting)?
    /// The model used to edit by voice when the cleanup model cannot.
    public var editFallback: (any TextRefiner)?
    /// Releases whatever must be freed before the app exits.
    public var shutdown: () -> Void = {}
    /// Gives back S1-mini's memory.
    public var releaseS1: () -> Void = {}
    public var isOrdinaryWord: (String) -> Bool = { _ in true }

    public init(
        recorder: any AudioRecording,
        inserter: any TextInserting,
        keyTap: any DictationKeyTapping,
        makeEngine: @escaping (DictationSettings) throws -> any DictationEngine,
        makeRefiner: @escaping (DictationSettings) -> (any TextRefiner)?,
        isDownloaded: @escaping (SpeechEngineKind) -> Bool,
        microphoneStatus: @escaping () -> AVAuthorizationStatus,
        requestMicrophone: @escaping () async -> Bool,
        playSound: @escaping (String) -> Void
    ) {
        self.recorder = recorder
        self.inserter = inserter
        self.keyTap = keyTap
        self.makeEngine = makeEngine
        self.makeRefiner = makeRefiner
        self.isDownloaded = isDownloaded
        self.microphoneStatus = microphoneStatus
        self.requestMicrophone = requestMicrophone
        self.playSound = playSound
    }

    public static func system() -> DictationServices {
        // One Apple refiner for the app, so a prewarmed session is kept.
        let apple: (any TextRefiner)? = if #available(macOS 26.0, *) { AppleRefiner() } else { nil }
        let s1 = S1Refiner()
        var services = DictationServices(
            recorder: DictationRecorder(),
            inserter: SystemTextInserter(),
            keyTap: DictationKeyTap(),
            makeEngine: { settings in
                switch settings.engine {
                case .parakeetV3, .parakeetV2:
                    return ParakeetEngine(kind: settings.engine)
                case .apple:
                    guard #available(macOS 26.0, *) else {
                        throw DictationError("Apple speech needs macOS 26 or later.")
                    }
                    return AppleSpeechEngine(language: settings.language)
                case .cloud:
                    return CloudEngine(endpoint: settings.cloudSpeech, language: settings.language)
                }
            },
            makeRefiner: { settings in
                switch settings.cleanup {
                case .apple: apple
                case .s1mini: s1
                case .s1Apple:
                    // Whichever half is missing, the other works alone.
                    if let apple, S1Mini.isDownloaded { ChainRefiner(first: s1, second: apple) }
                    else if S1Mini.isDownloaded { s1 }
                    else { apple }
                case .cloud: CloudRefiner(endpoint: settings.cloudCleanup)
                case .rules, .off: nil
                }
            },
            isDownloaded: { !$0.isParakeet || ParakeetEngine.isDownloaded($0) },
            microphoneStatus: { AVCaptureDevice.authorizationStatus(for: .audio) },
            requestMicrophone: { await AVCaptureDevice.requestAccess(for: .audio) },
            playSound: { NSSound(named: $0)?.play() }
        )
        services.denoiser = LocalNoiseRemover()
        services.detector = SileroDetector()
        services.microphones = SystemMicrophones()
        services.ducker = SystemDucker()
        services.media = SystemMediaPauser()
        services.screenWords = { pid in
            await ScreenWords.read(pid: pid) { word in MainActor.assumeIsolated { CorrectionLearner.isOrdinaryWord(word) } }
        }
        services.failed = .standard
        services.editFallback = apple
        services.shutdown = { s1.shutdown() }
        services.releaseS1 = { Task { await s1.unload() } }
        services.isOrdinaryWord = { word in MainActor.assumeIsolated { CorrectionLearner.isOrdinaryWord(word) } }
        services.isInputDown = { input in
            switch input {
            case .modifier(let key):
                // The device-dependent bit, so the left-hand key does not count.
                key.isDown(in: CGEventSource.flagsState(.combinedSessionState).rawValue)
            case .key(let code):
                CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(code))
            }
        }
        return services
    }
}

/// Runs dictation from key press to inserted text.
@MainActor
@Observable
public final class DictationController {
    public static let levelCount = 14
    /// State changes only: never what was typed or said.
    private static let log = Logger(subsystem: "com.nachikethreddyy.sweetmac", category: "Dictation")
    /// The key code macOS may send after the globe key is released.
    static let globeKeyCode: UInt16 = 179
    /// The recorder shows at once, but the start sound waits this long, so using
    /// the key as an ordinary modifier stays silent.
    static let soundDelay: TimeInterval = 0.15

    private enum Purpose: Equatable {
        case dictate
        case edit(selection: String)
    }

    public let settings: DictationSettingsStore
    public private(set) var phase: DictationPhase = .idle {
        didSet {
            guard phase != oldValue else { return }
            if oldValue == .recording {
                services.ducker?.restore()
                services.media?.resume()
            }
            if !phase.isBusy {
                cancelArmed = false
            }
            Self.log.notice("phase \(Self.name(of: self.phase), privacy: .public)")
            onPhaseChange?(phase)
        }
    }
    public private(set) var handsFree = false
    public private(set) var isEditing = false
    public private(set) var isRevealed = false
    public private(set) var levels = [Float](repeating: 0, count: DictationController.levelCount)
    public private(set) var elapsed: Double = 0
    public private(set) var modelState: SpeechModelState = .needsDownload
    /// Whether the dictation key is being listened to.
    public private(set) var isKeyArmed = false
    public private(set) var isRunning = false
    public private(set) var styleName = ""
    public private(set) var lastResult: PipelineResult?
    /// Bumped when history changes, so views reload.
    public private(set) var historyRevision = 0
    public private(set) var history: DictationHistory?
    public private(set) var canRetry = false
    public private(set) var microphones = MicrophoneSnapshot()
    /// The device the next dictation records from.
    public private(set) var activeMicrophone: Microphone?
    /// True while a headset is waking up and has sent no sound yet.
    public private(set) var isConnectingMicrophone = false
    /// The icon for the current notice.
    public private(set) var messageSymbol = "info.circle"
    /// Bumped when saved recordings change.
    public private(set) var failedRevision = 0
    /// A long recording was asked to cancel once; again discards it.
    public private(set) var cancelArmed = false
    /// How long a recording runs before cancelling it asks first.
    static let longRecording: Double = 10
    static let defaultConfirmWindow: Duration = .seconds(3)
    /// How long the second press is waited for. Tests lengthen it.
    var confirmWindow = DictationController.defaultConfirmWindow
    /// Seconds between listens for the stop phrase.
    static let phraseInterval: TimeInterval = 1
    /// Seconds a device may take to send its first sound.
    static let connectionLimit: TimeInterval = 6
    public private(set) var s1State: SpeechModelState = S1Mini.isDownloaded ? .ready : .needsDownload

    @ObservationIgnored public var onPhaseChange: ((DictationPhase) -> Void)?
    @ObservationIgnored private var services: DictationServices
    @ObservationIgnored private let openHistory: () throws -> DictationHistory
    @ObservationIgnored private var liveTranscription: LiveTranscription?
    @ObservationIgnored private var engine: (any DictationEngine)?
    @ObservationIgnored private var machine = TriggerStateMachine()
    /// The dictation key the current press or recording belongs to.
    @ObservationIgnored private(set) var activeBinding: TriggerBinding?
    /// The style this take's dictation key asks for, if it asks for one.
    @ObservationIgnored private var styleOverrideID: String?
    @ObservationIgnored private var selectionRead: Task<Void, Never>?
    @ObservationIgnored private var session = UUID()
    @ObservationIgnored private var purpose: Purpose = .dictate
    @ObservationIgnored private var target: FocusSnapshot?
    @ObservationIgnored private var work: Task<Void, Never>?
    private let cleanup = InteractiveCleanup()

    /// Stop only polishing. The session still owns insertion and focus checks.
    public func skipPolishing() {
        guard phase == .polishing, !isEditing else { return }
        cleanup.skip()
    }
    @ObservationIgnored private var modelTask: Task<Void, Never>?
    @ObservationIgnored private var meterTimer: Timer?
    @ObservationIgnored private var armTimer: Timer?
    @ObservationIgnored private var sleepObserver: NSObjectProtocol?
    @ObservationIgnored private var releasedTicks = 0
    @ObservationIgnored private var sawTriggerDown = false
    @ObservationIgnored private var startSoundPlayed = false
    /// Hands-free ended on a press of this key, which may still be held.
    @ObservationIgnored private var awaitingRelease: TriggerInput?
    @ObservationIgnored private var heardFromKeyboard = false
    @ObservationIgnored private var tapTimer: Task<Void, Never>?
    @ObservationIgnored private var hideTimer: Task<Void, Never>?
    @ObservationIgnored private var failedTake: (samples: [Float], purpose: Purpose, target: FocusSnapshot?, saved: UUID?, styleID: String?)?
    @ObservationIgnored private var pendingNotice: DictionaryNotice?
    @ObservationIgnored private var disarm: Task<Void, Never>?
    /// Length of the recording being captured or processed.
    @ObservationIgnored private var takeSeconds: Double = 0
    @ObservationIgnored private var phraseCheck: Task<Void, Never>?
    @ObservationIgnored private var lastPhraseCheck: TimeInterval = 0
    @ObservationIgnored private var endedByPhrase = false
    @ObservationIgnored private var screenRead: Task<[String], Never>?
    @ObservationIgnored private var learnedThisWatch: Set<Correction> = []
    /// A dictation being watched for corrections.
    @ObservationIgnored private var watched: (field: AXHandle, inserted: String, seen: String)?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var hud: DictationHUD?
    /// Off in tests, which have no screen to draw on.
    @ObservationIgnored private let showsHUD: Bool

    public init(
        settings: DictationSettingsStore,
        services: DictationServices,
        history: @escaping () throws -> DictationHistory = DictationHistory.openDefault,
        showsHUD: Bool = true
    ) {
        self.settings = settings
        self.services = services
        self.openHistory = history
        self.showsHUD = showsHUD
        settings.onChange = { [weak self] old, new in self?.settingsChanged(old, new) }
        services.inserter.onUnconfirmedPaste { [weak self] in
            guard let self, !self.phase.isBusy else { return }
            Self.log.notice("paste not confirmed")
            self.show(.message("Couldn’t confirm the paste. It’s on your clipboard."), for: 6, symbol: "doc.on.clipboard")
        }
    }

    // MARK: Lifecycle

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        openHistoryIfNeeded()
        if showsHUD, hud == nil { hud = DictationHUD(controller: self) }
        configureMachine()
        armKey()
        // Accessibility can be granted while we run; keep trying until it is.
        armTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.armKeyIfNeeded() }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.interruptRecording("Dictation stopped when the Mac went to sleep.")
                self?.services.recorder.close()
            }
        }
        services.microphones?.start { [weak self] in self?.microphonesChanged() }
        refreshMicrophones()
        refreshModelState()
        Self.log.notice("started: accessibility=\(AXIsProcessTrusted()) keyArmed=\(self.isKeyArmed) microphone=\(self.services.microphoneStatus().rawValue) model=\(String(describing: self.modelState), privacy: .public) keys=\(self.settings.value.enabledTriggers.map(\.input.title).joined(separator: ", "), privacy: .public)")
        // Hold off on model allocation until the first actual recording.
    }

    public func stop() {
        isRunning = false
        cancel()
        services.microphones?.stop()
        services.recorder.close()
        armTimer?.invalidate()
        armTimer = nil
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        sleepObserver = nil
        services.keyTap.stop()
        isKeyArmed = false
        modelTask?.cancel()
        modelTask = nil
        let old = engine
        engine = nil
        Task { await old?.unload() }
        failedTake = nil
        canRetry = false
        watchTask?.cancel()
        watched = nil
        hud?.close()
        hud = nil
    }

    /// Loads the small audio models, once the speech model is there.
    private func prepareAudioModels() {
        guard services.isDownloaded(settings.value.engine) else { return }
        if settings.value.noiseRemoval != .off, let denoiser = services.denoiser { Task { await denoiser.prepare() } }
        if settings.value.voiceDetection, let detector = services.detector { Task { await detector.prepare() } }
    }

    /// Downloads S1-mini.
    public func downloadS1() {
        guard downloadTask == nil else { return }
        s1State = .preparing(0)
        downloadTask = Task { [weak self] in
            do {
                try await S1Mini.download { fraction in
                    Task { @MainActor in
                        guard let self, case .preparing = self.s1State else { return }
                        self.s1State = .preparing(fraction)
                    }
                }
                self?.s1State = .ready
            } catch {
                self?.s1State = .failed(error.localizedDescription)
            }
            self?.downloadTask = nil
        }
    }

    /// Called as the app quits.
    public func shutdown() {
        finishWatching()
        services.ducker?.restore()
        services.recorder.close()
        services.shutdown()
    }

    // MARK: Microphone

    /// Rereads the devices and works out which one the setting means now.
    public func refreshMicrophones() {
        guard let watcher = services.microphones else { return }
        microphones = watcher.snapshot
        activeMicrophone = MicrophoneSelection.resolve(settings.value.microphoneID, in: microphones)
    }

    /// Devices came or went, or macOS changed its input.
    func microphonesChanged() {
        let before = activeMicrophone
        refreshMicrophones()
        guard activeMicrophone?.id != before?.id else { return }
        Self.log.notice("microphone changed to \(self.activeMicrophone?.kind.rawValue ?? "none", privacy: .public)")
        if phase == .recording {
            // Keep recording unless the device in use has gone.
            if let before, !microphones.devices.contains(where: { $0.id == before.id }) { finish() }
        } else {
            services.recorder.close()
            announceMicrophone()
        }
    }

    private func announceMicrophone() {
        guard let active = activeMicrophone, !phase.isBusy else { return }
        if case .recovery = phase { return }
        show(.message("Using \(active.name)"), for: 2, symbol: active.kind.symbol)
    }

    public func selectMicrophone(_ choice: String) {
        settings.value.microphoneID = choice
        refreshMicrophones()
        if phase != .recording { services.recorder.close() }
        announceMicrophone()
    }

    public func nextMicrophone() {
        refreshMicrophones()
        selectMicrophone(MicrophoneSelection.next(after: settings.value.microphoneID, in: microphones))
    }

    private func configureMachine() {
        machine.doubleTapEnabled = settings.value.doubleTapHandsFree
        machine.finishOnPress = (activeBinding ?? settings.value.primaryTrigger)?.finishesOnPress ?? false
    }

    /// Forgets the key state, and which key it belonged to.
    private func resetKey() {
        machine.reset()
        activeBinding = nil
    }

    /// The take's own style when its key asks for one that still exists,
    /// otherwise the one the app rules pick.
    private func style(
        bundleID: String?, windowTitle: String?, websiteHost: String? = nil, settings: DictationSettings, override: String? = nil
    ) -> DictationStyle {
        if let id = override ?? styleOverrideID, let style = settings.styles.first(where: { $0.id == id }) {
            return style
        }
        return StyleResolver.style(bundleID: bundleID, windowTitle: windowTitle, websiteHost: websiteHost, settings: settings)
    }

    private func openHistoryIfNeeded() {
        guard history == nil else { return }
        history = try? openHistory()
        try? history?.prune(days: settings.value.historyDays)
        pruneFailed()
    }

    private func pruneFailed() {
        let days = settings.value.historyDays
        services.failed?.prune(days: days == 0 ? 3 : days)
        failedRevision += 1
    }

    private func settingsChanged(_ old: DictationSettings, _ new: DictationSettings) {
        if old.engine != new.engine || old.language != new.language || old.dictionary != new.dictionary
            || old.transcribeWhileRecording != new.transcribeWhileRecording || old.voiceDetection != new.voiceDetection
            || old.noiseRemoval != new.noiseRemoval || old.wordsOnScreen != new.wordsOnScreen {
            liveTranscription?.cancel()
            liveTranscription = nil
        }
        configureMachine()
        if old.microphoneID != new.microphoneID { refreshMicrophones() }
        if old.keepMicOpenSeconds != new.keepMicOpenSeconds { services.recorder.keepOpen(for: TimeInterval(new.keepMicOpenSeconds)) }
        if old.triggers != new.triggers, isRunning {
            if phase == .recording { cancel() }
            resetKey()
            armKey()
        }
        if old.engine != new.engine || old.language != new.language || old.cloudSpeech != new.cloudSpeech {
            modelTask?.cancel()
            modelTask = nil
            let previous = engine
            engine = nil
            Task { await previous?.unload() }
            refreshModelState()
        }
        if old.cleanup != new.cleanup, isRunning {
            // Give the memory back when S1-mini is no longer in use.
            if old.cleanup.usesS1, !new.cleanup.usesS1 { services.releaseS1() }
            prewarmCleanup(style: style(bundleID: nil, windowTitle: nil, settings: new), focus: nil)
        }
        if old.voiceDetection != new.voiceDetection || old.noiseRemoval != new.noiseRemoval, isRunning { prepareAudioModels() }
        if old.historyDays != new.historyDays {
            try? history?.prune(days: new.historyDays)
            pruneFailed()
            historyRevision += 1
        }
    }

    // MARK: Model

    public func refreshModelState() {
        if case .preparing = modelState, modelTask != nil { return }
        modelState = services.isDownloaded(settings.value.engine) ? .ready : .needsDownload
    }

    private func recognition(_ settings: DictationSettings) throws -> SpeechRecognition {
        SpeechRecognition(engine: try currentEngine(), detector: services.detector,
                          denoiser: services.denoiser, settings: settings)
    }

    private func currentEngine() throws -> any DictationEngine {
        if let engine { return engine }
        let made = try services.makeEngine(settings.value)
        engine = made
        return made
    }

    /// Downloads (if needed) and loads the speech model.
    public func prepareModel() {
        guard modelTask == nil else { return }
        let wasDownloaded = services.isDownloaded(settings.value.engine)
        if !wasDownloaded { modelState = .preparing(0) }
        do {
            let engine = try currentEngine()
            modelTask = Task { [weak self] in
                do {
                    try await engine.prepare { fraction in
                        Task { @MainActor in
                            guard let self, case .preparing = self.modelState else { return }
                            self.modelState = .preparing(fraction)
                        }
                    }
                    guard !Task.isCancelled else { return }
                    self?.modelTask = nil
                    self?.modelState = .ready
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.modelTask = nil
                    self?.modelState = .failed(error.localizedDescription)
                }
            }
        } catch {
            modelState = .failed(error.localizedDescription)
        }
    }

    private static func context(_ focus: FocusSnapshot?) -> CleanupContext? {
        focus.map { CleanupContext(windowTitle: $0.windowTitle, textBefore: $0.precedingText) }
    }

    private func prewarmCleanup(style: DictationStyle, focus: FocusSnapshot?) {
        let current = settings.value
        guard style.useModel, let refiner = services.makeRefiner(current) else { return }
        let instructions = DictationPipeline.instructions(
            settings: current, style: style, appName: focus?.appName, context: Self.context(focus)
        )
        Task { await refiner.prewarm(instructions: instructions, style: style) }
    }

    /// Waits for a running download or load. For tests.
    func waitForModel() async { await modelTask?.value }
    /// Waits for the current transcription to finish. For tests.
    func waitForWork() async { await work?.value }

    // MARK: Key

    private func armKeyIfNeeded() {
        guard !isKeyArmed else { return }
        armKey()
        if isKeyArmed { Self.log.notice("dictation key armed") }
    }

    private func armKey() {
        services.keyTap.stop()
        isKeyArmed = services.keyTap.start { [weak self] event, time in
            self?.handle(event, at: time) ?? false
        }
    }

    /// Returns true to swallow the event.
    func handle(_ event: DictationKeyEvent, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        // Settings is waiting for a new dictation key.
        if settings.isCapturingKey { return false }
        if !heardFromKeyboard {
            heardFromKeyboard = true
            Self.log.notice("key events are arriving")
        }
        switch event {
        case .modifier(let keyCode, let flags):
            let found = binding(modifierCode: keyCode)
            // Only the dictation keys and the globe key's codes are logged.
            if found != nil || keyCode == 63 || keyCode == Self.globeKeyCode {
                Self.log.notice("dictation key code \(keyCode) flags \(String(flags, radix: 16), privacy: .public)")
            }
            if let (binding, key) = found {
                if key.isDown(in: flags) {
                    guard !Self.hasOtherModifiers(flags, besides: key) else { return false }
                    press(binding, at: time)
                } else if activeBinding == nil || activeBinding?.input == binding.input {
                    release(at: time)
                }
            } else if machine.isActive {
                run(machine.handle(.otherKey, at: time))
            }
            // Modifier changes are never swallowed.
            return false
        case .key(let keyCode, let isRepeat):
            if let binding = binding(plainCode: keyCode) {
                if !isRepeat { press(binding, at: time) }
                return true
            }
            // The globe key's own echo is not another key.
            if keyCode == Self.globeKeyCode, settings.value.usesFn { return false }
            if keyCode == 53, phase.isBusy {
                // While asking, the key state stays as it is.
                if needsCancelConfirmation {
                    later { $0.requestCancel() }
                } else {
                    resetKey()
                    later { $0.cancel() }
                }
                return true
            }
            if machine.isActive { run(machine.handle(.otherKey, at: time)) }
            return false
        case .keyUp(let keyCode):
            guard binding(plainCode: keyCode) != nil else { return false }
            if activeBinding?.input != .key(keyCode: keyCode) {
                guard case .waitingForSecondTap = machine.state else { return false }
            }
            release(at: time)
            return true
        case .interrupted:
            // The release may have been lost. Keep the audio and let the user
            // finish by hand.
            if case .holding = machine.state {
                machine.enterHandsFree()
                later { $0.setHandsFree() }
            }
            return false
        }
    }

    private func binding(modifierCode: UInt16) -> (TriggerBinding, TriggerKey)? {
        for binding in settings.value.enabledTriggers {
            if case .modifier(let key) = binding.input, key.keyCode == modifierCode { return (binding, key) }
        }
        return nil
    }

    private func binding(plainCode: UInt16) -> TriggerBinding? {
        settings.value.enabledTriggers.first { $0.input == .key(keyCode: plainCode) }
    }

    /// A dictation key went down.
    private func press(_ binding: TriggerBinding, at time: TimeInterval) {
        // A second dictation key is just another key while one is in use.
        if machine.isActive, let activeBinding, activeBinding.input != binding.input {
            run(machine.handle(.otherKey, at: time))
            return
        }
        // A press while text is still being processed is ignored.
        if machine.state == .idle, phase == .transcribing || phase == .polishing { return }
        Self.log.notice("trigger down")
        activeBinding = binding
        machine.finishOnPress = binding.finishesOnPress
        let wasHandsFree = machine.state == .handsFree
        let commands = machine.handle(.keyDown, at: time)
        if wasHandsFree, commands == [.finish] { awaitingRelease = binding.input }
        run(commands)
    }

    private func release(at time: TimeInterval) {
        if case .holding(let since) = machine.state {
            Self.log.notice("trigger up after \(time - since, format: .fixed(precision: 2))s")
        } else {
            Self.log.notice("trigger up")
        }
        run(machine.handle(.keyUp, at: time))
    }

    private static func hasOtherModifiers(_ flags: UInt64, besides trigger: TriggerKey) -> Bool {
        var others: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
        switch trigger {
        case .rightCommand: others.remove(.maskCommand)
        case .rightOption: others.remove(.maskAlternate)
        case .rightControl: others.remove(.maskControl)
        case .fn, .none: break
        }
        return flags & others.rawValue != 0
    }

    /// Leaves the event tap callback quickly; commands keep their order.
    private func later(_ action: @escaping @MainActor (DictationController) -> Void) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
    }

    private func run(_ commands: [TriggerStateMachine.Command]) {
        // Read now: the key may have been forgotten by the time a command runs.
        let layer = activeBinding?.layer ?? .dictate
        for command in commands {
            Self.log.notice("command \(String(describing: command), privacy: .public)")
            switch command {
            case .start:
                tapTimer?.cancel()
                later { $0.beginFromKey(layer, handsFree: false) }
            case .finish:
                later { $0.finish() }
            case .cancel:
                tapTimer?.cancel()
                later { $0.cancel() }
            case .handsFree:
                tapTimer?.cancel()
                later { $0.startHandsFree(layer) }
            case .awaitSecondTap:
                // Close at once. A second press starts over, hands-free.
                later { $0.dropTap() }
                tapTimer = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(TriggerStateMachine.doubleTapWindow + TriggerStateMachine.timeoutGrace))
                    guard !Task.isCancelled, let self else { return }
                    // Nothing is recording by now, so only the key state resets.
                    _ = self.machine.handle(.tapTimeout, at: ProcessInfo.processInfo.systemUptime)
                    if !self.machine.isActive { self.activeBinding = nil }
                }
            }
        }
    }

    // MARK: Recording

    /// Starts hands-free dictation, or finishes the one running.
    public func toggle() {
        if phase == .recording {
            finish()
        } else {
            begin(handsFree: true, purpose: .dictate)
        }
    }

    /// Takes the selected text and records a spoken instruction for it.
    public func toggleEdit() {
        if phase == .recording {
            finish()
            return
        }
        startEdit(handsFree: true, fromKey: false)
    }

    private func startEdit(handsFree: Bool, fromKey: Bool) {
        guard !phase.isBusy else { return }
        guard editor(settings.value) != nil else {
            if fromKey { resetKey() }
            show(.message("Editing by voice needs Apple Intelligence or cloud cleanup."))
            return
        }
        let request = UUID()
        session = request
        let earlier = selectionRead
        let read = Task {
            // Two reads at once would fight over the clipboard.
            await earlier?.value
            let selection = await services.inserter.selection()
            // Cancelled, or something else started, while we were looking.
            guard request == session, isRunning else { return }
            var handsFree = handsFree
            if fromKey {
                // The key may have moved on while we were looking.
                switch machine.state {
                case .waitingForSecondTap: return
                case .holding: handsFree = false
                case .idle, .locking, .handsFree, .unlocking: handsFree = true
                }
            }
            let released = fromKey && machine.state == .idle
            guard let selection else {
                if fromKey { resetKey() }
                show(.message("Select some text first."))
                return
            }
            // Let go before recording could start.
            guard !released else {
                activeBinding = nil
                return
            }
            begin(handsFree: handsFree, purpose: .edit(selection: selection), fromKey: fromKey)
        }
        selectionRead = read
        work = read
    }

    /// Starts what the pressed dictation key is for.
    private func beginFromKey(_ layer: TriggerLayer, handsFree: Bool) {
        if layer == .editSelection {
            guard isRunning else { return }
            startEdit(handsFree: handsFree, fromKey: true)
        } else {
            begin(handsFree: handsFree, purpose: .dictate, fromKey: true, styleID: layer.styleID)
        }
    }

    /// The model that can follow an editing instruction.
    private func editor(_ settings: DictationSettings) -> (any TextRefiner)? {
        settings.cleanup == .s1mini ? services.editFallback : services.makeRefiner(settings)
    }

    private func begin(handsFree: Bool, purpose: Purpose, fromKey: Bool = false, styleID: String? = nil) {
        guard isRunning, !phase.isBusy else { return }
        switch services.microphoneStatus() {
        case .authorized:
            break
        case .notDetermined:
            resetKey()
            Task {
                let granted = await services.requestMicrophone()
                show(.message(granted ? "Microphone allowed. Try again." : "Dictation needs the microphone."))
            }
            return
        default:
            resetKey()
            show(.message("Allow the microphone in System Settings → Privacy & Security."))
            return
        }
        let current = settings.value
        if !services.isDownloaded(current.engine) {
            resetKey()
            if case .preparing = modelState {
                show(.message("The speech model is still downloading."))
            } else {
                show(.message("Downloading the speech model. Try again when it is ready."))
                prepareModel()
            }
            return
        }
        // The microphone starts first, so no words are lost while the app in
        // front is being inspected.
        let pressed = ContinuousClock.now
        do {
            refreshMicrophones()
            try services.recorder.start(microphoneID: activeMicrophone?.id ?? "")
        } catch {
            resetKey()
            show(.message(error.localizedDescription))
            return
        }
        Self.log.notice("microphone started in \((ContinuousClock.now - pressed) / .milliseconds(1), format: .fixed(precision: 0))ms")
        let focus = services.inserter.focus()
        if focus?.isSecure == true {
            _ = services.recorder.stop()
            resetKey()
            show(.message("Dictation is off in password fields."))
            return
        }
        finishWatching()
        hideTimer?.cancel()
        session = UUID()
        failedTake = nil
        canRetry = false
        self.purpose = purpose
        target = focus
        self.handsFree = handsFree
        isEditing = purpose != .dictate
        // Cleared before anything below can start a new read.
        screenRead?.cancel()
        screenRead = nil
        isRevealed = true
        startSoundPlayed = !fromKey
        awaitingRelease = nil
        if !fromKey { activeBinding = nil }
        styleOverrideID = styleID
        elapsed = 0
        isConnectingMicrophone = activeMicrophone?.kind == .bluetooth
        levels = [Float](repeating: 0, count: Self.levelCount)
        let style = style(bundleID: focus?.bundleID, windowTitle: focus?.windowTitle, websiteHost: focus?.websiteHost, settings: current)
        styleName = isEditing ? "Edit selection" : style.name
        if handsFree, !fromKey { machine.enterHandsFree() }
        phase = .recording
        // A headset makes the sound once it can actually hear.
        if !fromKey || handsFree, !isConnectingMicrophone {
            startSoundPlayed = true
            recordingConfirmed()
        }
        endedByPhrase = false
        lastPhraseCheck = 0
        takeSeconds = 0
        cancelArmed = false
        services.recorder.keepOpen(for: TimeInterval(current.keepMicOpenSeconds))
        startMeter()

        prepareModel()
        prepareAudioModels()
        if !isEditing, let recognizer = try? recognition(current) {
            liveTranscription = LiveTranscription(recognizer)
        }
        if !isEditing { prewarmCleanup(style: style, focus: focus) }
    }

    private func readScreen() {
        guard settings.value.wordsOnScreen, !isEditing, screenRead == nil,
              let pid = target?.pid, let read = services.screenWords else { return }
        screenRead = Task { await read(pid) }
    }

    /// The words read off the screen, if they are ready in time.
    private func screenTerms(_ task: Task<[String], Never>?) async -> [String] {
        guard let task else { return [] }
        return (try? await DictationPipeline.withDeadline(.now + .seconds(1.2)) { await task.value }) ?? []
    }

    /// While hands-free, listens now and then for the phrase that ends it.
    private func listenForStopPhrase(at time: TimeInterval) {
        let current = settings.value
        // Only models on this Mac: this must not upload audio every second.
        guard current.stopPhraseEnabled, handsFree, current.engine != .cloud,
              phraseCheck == nil, time - lastPhraseCheck >= Self.phraseInterval,
              services.recorder.seconds > 1 else { return }
        lastPhraseCheck = time
        let window = services.recorder.recent(seconds: 4)
        guard SpeechAudio.canTranscribe(window), let engine = try? currentEngine() else { return }
        let id = session
        phraseCheck = Task { [weak self] in
            let heard = (try? await engine.transcribe(window, vocabulary: [])) ?? ""
            guard let self else { return }
            self.phraseCheck = nil
            guard id == self.session, self.phase == .recording, self.handsFree,
                  StopPhrase.ends(heard, with: current.stopPhrase) else { return }
            Self.log.notice("stop phrase heard")
            self.endedByPhrase = true
            self.finish()
        }
    }

    /// Escape or the cancel button. A long recording asks for a second press.
    public func requestCancel() {
        guard needsCancelConfirmation else {
            cancel()
            return
        }
        cancelArmed = true
        disarm?.cancel()
        disarm = Task { [weak self, confirmWindow] in
            try? await Task.sleep(for: confirmWindow)
            if !Task.isCancelled { self?.cancelArmed = false }
        }
    }

    private var needsCancelConfirmation: Bool {
        guard settings.value.confirmLongCancel, phase.isBusy, !cancelArmed else { return false }
        let length = phase == .recording ? services.recorder.seconds : takeSeconds
        return length >= Self.longRecording
    }

    /// Ends the recording a short tap made, keeping the key state so a second
    /// tap still counts.
    private func dropTap() {
        guard phase == .recording, !handsFree else { return }
        stopMeter()
        services.recorder.abort()
        styleOverrideID = nil
        phase = .idle
    }

    /// The second press of a double tap.
    private func startHandsFree(_ layer: TriggerLayer) {
        if phase == .recording {
            setHandsFree()
        } else {
            beginFromKey(layer, handsFree: true)
        }
    }

    private func setHandsFree() {
        guard phase == .recording else { return }
        handsFree = true
        playStartSound()
    }

    private func playStartSound() {
        guard phase == .recording, !startSoundPlayed, !isConnectingMicrophone else { return }
        startSoundPlayed = true
        recordingConfirmed()
    }

    /// The press is a real dictation: say so and quieten other audio.
    private func recordingConfirmed() {
        playSound("Pop")
        switch settings.value.otherAudio {
        case .lower: services.ducker?.duck(to: settings.value.otherAudioLevel)
        case .pause: services.media?.pause()
        case .leave: break
        }
        readScreen()
    }

    /// Stops a recording without inserting anything, keeping the audio to retry.
    func interruptRecording(_ reason: String) {
        guard phase == .recording else { return }
        stopMeter()
        resetKey()
        let samples = services.recorder.stop()
        let styleID = styleOverrideID
        styleOverrideID = nil
        if SpeechAudio.canTranscribe(samples) { keepForRetry(samples, reason: reason, purpose: purpose, target: target, styleID: styleID) }
        show(.message(reason), for: 30)
    }

    /// Notices a release the event tap never delivered, for example while
    /// secure input was on, and gives the recording visible controls.
    func checkForLostRelease() {
        guard case .holding = machine.state else {
            releasedTicks = 0
            return
        }
        if let activeBinding, services.isInputDown(activeBinding.input) {
            sawTriggerDown = true
            releasedTicks = 0
            return
        }
        // Only a key the system has reported as down can be reported released.
        // Otherwise a normal hold would turn into hands-free.
        guard sawTriggerDown else { return }
        releasedTicks += 1
        if releasedTicks >= 10 {
            releasedTicks = 0
            machine.enterHandsFree()
            setHandsFree()
        }
    }

    private func startMeter() {
        meterTimer?.invalidate()
        releasedTicks = 0
        sawTriggerDown = false
        let started = ProcessInfo.processInfo.systemUptime
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase == .recording else { return }
                let waited = ProcessInfo.processInfo.systemUptime - started
                if self.isConnectingMicrophone, self.services.recorder.seconds > 0 {
                    self.isConnectingMicrophone = false
                    self.startSoundPlayed = false
                }
                if waited >= Self.soundDelay { self.playStartSound() }
                if self.services.recorder.seconds == 0, waited > Self.connectionLimit {
                    self.interruptRecording("No sound from \(self.activeMicrophone?.name ?? "the microphone")")
                    return
                }
                // A device that stops sending mid-sentence was switched off.
                if self.services.recorder.secondsSinceAudio > 2 {
                    self.finish()
                    return
                }
                self.checkForLostRelease()
                if self.phraseCheck == nil { self.liveTranscription?.poll(self.services.recorder) }
                if self.liveTranscription?.isBusy != true { self.listenForStopPhrase(at: waited) }
                guard self.phase == .recording else { return }
                self.levels = Array(self.levels.dropFirst()) + [self.services.recorder.level]
                self.elapsed = self.services.recorder.seconds
                if self.services.recorder.seconds >= Double(DictationRecorder.maximumSamples) / 16_000 {
                    self.finish()
                }
            }
        }
    }

    private func stopMeter() {
        liveTranscription?.cancel()
        liveTranscription = nil
        meterTimer?.invalidate()
        meterTimer = nil
    }

    private func playSound(_ name: String) {
        if settings.value.sounds { services.playSound(name) }
    }

    public func finish() {
        guard phase == .recording else { return }
        let live = liveTranscription
        liveTranscription = nil
        stopMeter()
        resetKey()
        tapTimer?.cancel()
        let styleID = styleOverrideID
        styleOverrideID = nil
        let samples = services.recorder.stop()
        Self.log.notice("recorded \(Double(samples.count) / 16_000, format: .fixed(precision: 2))s")
        guard SpeechAudio.canTranscribe(samples) else {
            live?.cancel()
            handsFree = false
            // A short accidental press just closes.
            if samples.count >= SpeechAudio.sampleRate * 3 / 2 {
                show(.message("No sound from the microphone"), for: 2.5)
            } else {
                phase = .idle
            }
            return
        }
        playSound("Bottle")
        process(samples, purpose: purpose, target: target, styleID: styleID, progress: live?.finish(samples))
    }

    /// Runs the last failed recording again.
    public func retry() {
        guard let take = failedTake, !phase.isBusy else { return }
        failedTake = nil
        canRetry = false
        session = UUID()
        process(take.samples, purpose: take.purpose, target: take.target, styleID: take.styleID, checkSpeech: false, saved: take.saved)
    }

    /// Keeps a recording that produced no text, in memory and on disk.
    private func keepForRetry(
        _ samples: [Float], reason: String, purpose: Purpose, target: FocusSnapshot?,
        saved: UUID? = nil, styleID: String? = nil
    ) {
        var id = saved
        if id == nil {
            id = try? services.failed?.save(samples, reason: reason, appBundleID: target?.bundleID, appName: target?.appName).id
            failedRevision += 1
        }
        failedTake = (samples, purpose, target, id, styleID)
        canRetry = true
    }

    private func forgetFailed(_ id: UUID?) {
        guard let id else { return }
        services.failed?.delete(id)
        failedRevision += 1
    }

    public var failedRecordings: [FailedRecording] { services.failed?.all() ?? [] }

    public func deleteFailedRecording(_ id: UUID) {
        if failedTake?.saved == id {
            failedTake = nil
            canRetry = false
        }
        forgetFailed(id)
    }

    public func failedRecordingURL(_ id: UUID) -> URL? { services.failed?.audioURL(id) }

    /// Retries a saved recording from the app. The text goes to the clipboard
    /// and history, since the original app is no longer in front.
    public func retrySaved(_ recording: FailedRecording) async throws -> String {
        guard let store = services.failed else { throw DictationError("The recording is gone.") }
        let current = settings.value
        let samples = try store.samples(recording.id)
        let raw = try await currentEngine().transcribe(samples, vocabulary: current.dictionary.map(\.term))
        guard !raw.isEmpty else { throw DictationError("Still no speech in this recording.") }
        let override = failedTake?.saved == recording.id ? failedTake?.styleID : nil
        let style = style(bundleID: recording.appBundleID, windowTitle: nil, settings: current, override: override)
        let pipeline = DictationPipeline(settings: current, refiner: services.makeRefiner(current), remoteTimeout: .seconds(30 + raw.count / 150))
        let result = await pipeline.process(raw, style: style, appName: recording.appName)
        try Task.checkCancellation()
        services.inserter.copy(result.text)
        lastResult = result
        let target = FocusSnapshot(pid: 0, bundleID: recording.appBundleID, appName: recording.appName)
        record(result, samples: samples, target: target, seconds: 0)
        deleteFailedRecording(recording.id)
        return result.text
    }

    private func process(
        _ samples: [Float], purpose: Purpose, target: FocusSnapshot?, styleID: String?,
        checkSpeech: Bool = true, saved: UUID? = nil, progress: RecordingProgress? = nil
    ) {
        let id = session
        let current = settings.value
        hideTimer?.cancel()
        handsFree = false
        isRevealed = true
        takeSeconds = Double(samples.count) / 16_000
        let phraseUsed = endedByPhrase
        endedByPhrase = false
        let reading = screenRead
        screenRead = nil
        phase = .transcribing
        work = Task { [weak self] in
            guard let self else { return }
            let started = ContinuousClock.now
            do {
                let recognizer = try self.recognition(current)
                let seen = await self.screenTerms(reading)
                var heard = try await recognizer.finish(samples, progress: progress, hints: seen, checkSpeech: checkSpeech)
                if phraseUsed { heard = StopPhrase.removing(current.stopPhrase, from: heard) }
                if !seen.isEmpty {
                    heard = ScreenWords.correct(heard, using: seen, isOrdinaryWord: self.services.isOrdinaryWord)
                }
                let raw = heard
                Self.log.notice("transcribed in \((ContinuousClock.now - started) / .seconds(1), format: .fixed(precision: 2))s")
                guard id == self.session else { return }
                guard !raw.isEmpty else {
                    self.nothingHeard(samples, purpose: purpose, target: target, saved: saved, styleID: styleID)
                    return
                }
                let result: PipelineResult
                switch purpose {
                case .dictate:
                    let style = self.style(
                        bundleID: target?.bundleID, windowTitle: target?.windowTitle, websiteHost: target?.websiteHost, settings: current, override: styleID
                    )
                    let refiner = self.services.makeRefiner(current)
                    if refiner != nil, style.useModel { self.phase = .polishing }
                    result = await self.cleanup.polish(
                        raw, settings: current, style: style, refiner: refiner,
                        hints: seen, context: Self.context(target), appName: target?.appName
                    )
                case .edit(let selection):
                    guard let refiner = self.editor(current) else {
                        throw DictationError("Editing by voice needs a cleanup model.")
                    }
                    self.phase = .polishing
                    result = try await self.cleanup.edit(selection, instruction: raw, refiner: refiner, settings: current)
                }
                guard id == self.session else { return }
                guard !result.text.isEmpty else {
                    self.nothingHeard(samples, purpose: purpose, target: target, saved: saved, styleID: styleID)
                    return
                }
                self.forgetFailed(saved)
                self.lastResult = result
                let elapsed = ContinuousClock.now - started
                Self.log.notice("text ready in \(elapsed / .seconds(1), format: .fixed(precision: 2))s, cleanup model used=\(result.usedModel)")
                self.record(result, samples: samples, target: target, seconds: elapsed / .seconds(1))
                await self.waitForTriggerRelease()
                guard id == self.session else { return }
                var replacing: String?
                if case .edit(let selection) = purpose { replacing = selection }
                var expected = target
                // Moved elsewhere, but into a text field: type there.
                if purpose == .dictate, current.pasteWhereYouAre, let target,
                   let here = self.services.inserter.focus(), target.movement(to: here) != nil, here.isEditable == true {
                    expected = nil
                }
                let outcome = await self.services.inserter.insert(
                    result.text, expecting: expected, replacing: replacing, method: current.insertion,
                    smartSpacing: current.smartSpacing && purpose == .dictate,
                    restoreClipboard: current.restoreClipboard
                )
                guard id == self.session else { return }
                Self.log.notice("insert \(outcome == .inserted ? "ok" : "refused", privacy: .public) after \((ContinuousClock.now - started) / .seconds(1), format: .fixed(precision: 2))s")
                switch outcome {
                case .inserted:
                    if current.failureNotices, let note = result.note {
                        self.show(.message("Typed without cleanup: \(note)"), for: 5, symbol: "exclamationmark.triangle")
                    } else {
                        self.show(.done)
                    }
                    if purpose == .dictate { self.watchForCorrections(result.text) }
                case .refused(let reason):
                    // Never leave the words stranded: they are ready to paste.
                    self.services.inserter.copy(result.text)
                    self.phase = .recovery(text: result.text, reason: "\(reason) Copied to your clipboard.")
                }
            } catch {
                guard id == self.session else { return }
                // The audio is kept so nothing has to be said twice.
                self.keepForRetry(samples, reason: error.localizedDescription, purpose: purpose, target: target, saved: saved, styleID: styleID)
                self.show(.message(error.localizedDescription), for: 8)
            }
        }
    }

    /// Closes quietly after a short press; says so after a real attempt, and
    /// keeps the audio in case the detector was wrong.
    private func nothingHeard(_ samples: [Float], purpose: Purpose, target: FocusSnapshot?, saved: UUID?, styleID: String?) {
        guard samples.count >= SpeechAudio.sampleRate * 3 / 2 || saved != nil else {
            phase = .idle
            return
        }
        keepForRetry(samples, reason: "No speech heard", purpose: purpose, target: target, saved: saved, styleID: styleID)
        show(.message("No speech heard"), for: 2.5)
    }

    // MARK: Learning

    /// Seconds between looks at the field after typing into it, and how long
    /// to keep looking.
    static let watchInterval: Double = 1.5
    static let watchLooks = 30

    private func watchForCorrections(_ inserted: String) {
        finishWatching()
        guard settings.value.learnCorrections else { return }
        guard let field = services.inserter.focus()?.field, services.inserter.text(in: field) != nil else {
            Self.log.notice("corrections: this app does not let its text be read")
            return
        }
        watched = (field, inserted, "")
        learnedThisWatch = []
        watchTask = Task { [weak self] in
            for _ in 0..<Self.watchLooks {
                try? await Task.sleep(for: .seconds(Self.watchInterval))
                guard !Task.isCancelled else { return }
                self?.lookAtWatchedField()
            }
            self?.finishWatching()
        }
    }

    /// Remembers the field's latest text while it still holds the dictation,
    /// since sending a message empties it. Text that has stopped changing is
    /// learned from straight away.
    func lookAtWatchedField() {
        guard let current = watched, let value = services.inserter.text(in: current.field) else { return }
        let before = CorrectionLearner.words(current.inserted)
        let now = Set(CorrectionLearner.words(value).map { $0.lowercased() })
        guard before.filter({ now.contains($0.lowercased()) }).count * 2 >= before.count else { return }
        let settled = value == current.seen
        watched?.seen = value
        if settled { learnFromWatched() }
    }

    private func learnFromWatched() {
        guard let current = watched, !current.seen.isEmpty else { return }
        let found = CorrectionLearner.corrections(
            inserted: current.inserted, edited: current.seen, isOrdinaryWord: services.isOrdinaryWord
        ).filter { !learnedThisWatch.contains($0) }
        guard !found.isEmpty else { return }
        learnedThisWatch.formUnion(found)
        apply(found)
    }

    func finishWatching() {
        guard watched != nil else { return }
        if let current = watched, let value = services.inserter.text(in: current.field) {
            let before = CorrectionLearner.words(current.inserted)
            let now = Set(CorrectionLearner.words(value).map { $0.lowercased() })
            if before.filter({ now.contains($0.lowercased()) }).count * 2 >= before.count { watched?.seen = value }
        }
        watchTask?.cancel()
        watchTask = nil
        learnFromWatched()
        watched = nil
    }

    /// Learns spellings from how a text was edited. Returns what was found.
    @discardableResult
    public func learn(from original: String, to edited: String) -> [Correction] {
        let found = CorrectionLearner.corrections(inserted: original, edited: edited, isOrdinaryWord: services.isOrdinaryWord)
        if !found.isEmpty { apply(found) }
        return found
    }

    private func apply(_ corrections: [Correction]) {
        var changed = settings.value
        let outcome = changed.learn(corrections, isOrdinaryWord: services.isOrdinaryWord)
        settings.value = changed
        Self.log.notice("dictionary: added \(outcome.added.count), suggested \(outcome.suggested.count)")
        if !outcome.added.isEmpty {
            notify(.added(outcome.added))
        } else if let suggestion = outcome.suggested.first {
            notify(.suggested(suggestion))
        }
    }

    /// Shows a dictionary notice, after any dictation in progress.
    private func notify(_ notice: DictionaryNotice) {
        if phase.isBusy || phase == .done {
            pendingNotice = notice
            return
        }
        if case .recovery = phase {
            pendingNotice = notice
            return
        }
        show(.dictionary(notice), for: 9)
    }

    public func undoDictionary(_ changes: [DictionaryChange]) {
        var changed = settings.value
        for change in changes { changed.undo(change) }
        settings.value = changed
        show(.dictionary(.removed(changes)), for: 6)
    }

    public func redoDictionary(_ changes: [DictionaryChange]) {
        var changed = settings.value
        let again = changes.map { changed.add($0.correction) }
        settings.value = changed
        show(.dictionary(.added(again)), for: 6)
    }

    public func acceptSuggestion(_ correction: Correction) {
        var changed = settings.value
        let change = changed.add(correction)
        settings.value = changed
        show(.dictionary(.added([change])), for: 6)
    }

    /// Text must not arrive while the dictation key is still held down.
    private func waitForTriggerRelease() async {
        guard let input = awaitingRelease else { return }
        awaitingRelease = nil
        for _ in 0..<50 where services.isInputDown(input) {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func record(_ result: PipelineResult, samples: [Float], target: FocusSnapshot?, seconds: Double) {
        guard settings.value.saveHistory else { return }
        openHistoryIfNeeded()
        try? history?.add(DictationEntry(
            raw: result.raw, text: result.text,
            appBundleID: target?.bundleID, appName: target?.appName, styleName: result.styleName,
            audioSeconds: Double(samples.count) / 16_000, processingSeconds: seconds
        ))
        try? history?.prune(days: settings.value.historyDays)
        historyRevision += 1
    }

    public func cancel() {
        session = UUID()
        work?.cancel()
        tapTimer?.cancel()
        stopMeter()
        if phase == .recording { _ = services.recorder.stop() }
        resetKey()
        styleOverrideID = nil
        handsFree = false
        hideTimer?.cancel()
        phase = .idle
    }

    /// A phase without any dictated text in it, for the log.
    private static func name(of phase: DictationPhase) -> String {
        switch phase {
        case .idle: "idle"
        case .recording: "recording"
        case .transcribing: "transcribing"
        case .polishing: "polishing"
        case .done: "done"
        case .message(let text): "message: \(text)"
        case .recovery(_, let reason): "recovery: \(reason)"
        case .dictionary: "dictionary notice"
        }
    }

    private func show(_ next: DictationPhase, for seconds: Double? = nil, symbol: String? = nil) {
        messageSymbol = symbol ?? (canRetry ? "waveform.slash" : "info.circle")
        stopMeter()
        handsFree = false
        isRevealed = true
        phase = next
        hideTimer?.cancel()
        let delay = seconds ?? (next == .done ? 0.4 : 3.5)
        hideTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.phase == next else { return }
            self.phase = .idle
            self.showPendingNotice()
        }
    }

    private func showPendingNotice() {
        guard phase == .idle, let notice = pendingNotice else { return }
        pendingNotice = nil
        show(.dictionary(notice), for: 9)
    }

    // MARK: Text

    /// The most recent dictation, from memory or history.
    public var lastText: String? {
        lastResult?.text ?? (try? history?.entries(limit: 1).first?.text)
    }

    /// What speech recognition last heard.
    public var lastRawText: String? {
        lastResult?.raw ?? (try? history?.entries(limit: 1).first?.raw)
    }

    public func pasteLast() {
        guard !phase.isBusy else { return }
        openHistoryIfNeeded()
        guard let text = lastText else {
            show(.message("Nothing has been dictated yet."))
            return
        }
        Task {
            // Let the shortcut's own keys come up first.
            try? await Task.sleep(for: .milliseconds(120))
            let current = settings.value
            let outcome = await services.inserter.insert(
                text, expecting: nil, replacing: nil, method: current.insertion, smartSpacing: current.smartSpacing, restoreClipboard: current.restoreClipboard
            )
            if case .refused(let reason) = outcome {
                services.inserter.copy(text)
                phase = .recovery(text: text, reason: "\(reason) Copied to your clipboard.")
            }
        }
    }

    public func copy(_ text: String) {
        services.inserter.copy(text)
    }

    public func dismiss() {
        if phase.isBusy { return }
        hideTimer?.cancel()
        phase = .idle
    }

    /// Runs text through cleanup as it would for an app with this style.
    /// `cleanup` tries another model without changing the setting.
    public func preview(_ raw: String, style: DictationStyle, cleanup: CleanupKind? = nil) async -> PipelineResult {
        var current = settings.value
        if let cleanup { current.cleanup = cleanup }
        // Asked for by hand: always show what the model does.
        current.skipCleanSentences = false
        let pipeline = DictationPipeline(settings: current, refiner: services.makeRefiner(current), remoteTimeout: .seconds(30))
        return await pipeline.process(raw, style: style)
    }

    /// Transcribes and cleans an audio file.
    public func transcribeFile(_ url: URL) async throws -> PipelineResult {
        let current = settings.value
        guard services.isDownloaded(current.engine) else { throw DictationError("Download the speech model first.") }
        let samples = try await Task.detached { try AudioConvert.readFile(url) }.value
        let raw = try await currentEngine().transcribe(samples, vocabulary: current.dictionary.map(\.term))
        var plain = current
        // A long recording is a transcript, not a message: skip the model.
        if raw.count > 4_000 { plain.cleanup = .rules }
        let pipeline = DictationPipeline(settings: plain, refiner: services.makeRefiner(plain), remoteTimeout: .seconds(60))
        let result = await pipeline.process(raw, style: .natural)
        try Task.checkCancellation()
        return result
    }

    public func deleteHistoryEntry(_ id: String) {
        try? history?.delete(id)
        if lastResult != nil { lastResult = nil }
        historyRevision += 1
    }

    public func deleteHistory() {
        try? history?.deleteAll()
        lastResult = nil
        historyRevision += 1
    }

    /// Saves a fix to a past dictation and learns spellings from it.
    public func fixHistoryEntry(_ entry: DictationEntry, text: String) {
        let fixed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fixed.isEmpty, fixed != entry.text else { return }
        try? history?.update(entry.id, text: fixed)
        if lastResult?.text == entry.text { lastResult?.text = fixed }
        historyRevision += 1
        learn(from: entry.text, to: fixed)
    }

    public func addVocabulary(_ word: String, heardAs: String? = nil) {
        let term = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        var changed = settings.value
        let change = changed.add(Correction(heard: heardAs ?? term, corrected: term))
        settings.value = changed
        notify(.added([change]))
    }

    /// The last few dictations, for the menu bar.
    public func recentEntries(_ limit: Int = 5) -> [DictationEntry] {
        _ = historyRevision
        openHistoryIfNeeded()
        return (try? history?.entries(limit: limit)) ?? []
    }

    public func setStarred(_ id: String, _ starred: Bool) {
        try? history?.setStarred(id, starred)
        historyRevision += 1
    }
}

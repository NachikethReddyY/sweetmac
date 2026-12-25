import AVFoundation
import ApplicationServices
import Foundation
import Testing
@testable import Dictation

private final class FakeRecorder: AudioRecording {
    var samples = [Float](repeating: 0.2, count: 16_000)
    var isRecording = false
    var microphoneID = ""
    var length: Double = 1
    func recent(seconds: Double) -> [Float] { Array(samples.prefix(Int(seconds * 16_000))) }
    func start(microphoneID: String) throws {
        isRecording = true
        self.microphoneID = microphoneID
    }
    func stop() -> [Float] {
        isRecording = false
        return samples
    }
    var level: Float { 0.5 }
    var seconds: Double { length }
}

@MainActor
private final class FakeInserter: TextInserting {
    var snapshot = FocusSnapshot(pid: 42, bundleID: "com.apple.TextEdit", appName: "TextEdit")
    var inserted: [String] = []
    var expected: [FocusSnapshot?] = []
    var outcome = InsertionOutcome.inserted
    var selected: String?
    func focus() -> FocusSnapshot? { snapshot }
    func insert(_ text: String, expecting target: FocusSnapshot?, replacing: String?, method: InsertionMethod, smartSpacing: Bool, restoreClipboard: Bool) async -> InsertionOutcome {
        expected.append(target)
        if outcome == .inserted { inserted.append(text) }
        return outcome
    }
    var copied: [String] = []
    func copy(_ text: String) { copied.append(text) }
    func selection() async -> String? { selected }
    var fieldText: String?
    func text(in field: AXHandle) -> String? { fieldText }
}

@MainActor
private final class FakeTap: DictationKeyTapping {
    func start(handler: @escaping @MainActor (DictationKeyEvent, TimeInterval) -> Bool) -> Bool { true }
    func stop() {}
}

private actor FakeEngine: DictationEngine {
    var failures: Int
    let text: String
    init(failures: Int = 0, text: String = "um hello from the test") {
        self.failures = failures
        self.text = text
    }
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {}
    func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String {
        if failures > 0 {
            failures -= 1
            throw DictationError("engine broke")
        }
        return text
    }
    func unload() async {}
}

@MainActor
private final class FakeMicrophones: MicrophoneWatching {
    var snapshot = MicrophoneSnapshot(
        devices: [Microphone(id: "built", name: "MacBook Mic", kind: .builtIn)],
        systemDefault: "built", connectionOrder: ["built"]
    )
    private var onChange: (@MainActor () -> Void)?
    func start(onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }
    func stop() { onChange = nil }

    func connect(_ microphone: Microphone) {
        snapshot.devices.append(microphone)
        snapshot.connectionOrder.append(microphone.id)
        onChange?()
    }

    func disconnect(_ id: String) {
        snapshot.devices.removeAll { $0.id == id }
        snapshot.connectionOrder.removeAll { $0 == id }
        onChange?()
    }
}

@MainActor
private final class FakeDucker: AudioDucking {
    var level: Double?
    func duck(to fraction: Double) { level = fraction }
    func restore() { level = nil }
}

@MainActor
private final class FakeMedia: MediaPausing {
    var isPaused = false
    func pause() { isPaused = true }
    func resume() { isPaused = false }
}

private struct SilentDetector: SpeechDetecting {
    func prepare() async {}
    func check(_ samples: [Float]) async -> SpeechCheck { .silence }
}

private struct UpperRefiner: TextRefiner {
    func prewarm(instructions: String, style: DictationStyle) async {}
    func refine(_ text: String, instructions: String, style: DictationStyle) async throws -> String { "Hello from the test." }
    func edit(selection: String, instruction: String) async throws -> String { selection.uppercased() }
}

private final class TriggerFlag {
    var down = true
}

@MainActor
private struct Harness {
    let controller: DictationController
    let recorder = FakeRecorder()
    let inserter = FakeInserter()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private let triggerDown = TriggerFlag()

    func setTriggerDown(_ down: Bool) { triggerDown.down = down }

    init(
        refiner: any TextRefiner = UpperRefiner(),
        engine: FakeEngine = FakeEngine(), detector: (any SpeechDetecting)? = nil,
        microphones: FakeMicrophones? = nil, ducker: FakeDucker? = nil, media: FakeMedia? = nil
    ) {
        let defaults = UserDefaults(suiteName: "dictation-tests-\(UUID().uuidString)")!
        var services = DictationServices(
            recorder: recorder, inserter: inserter, keyTap: FakeTap(),
            makeEngine: { _ in engine },
            makeRefiner: { _ in refiner },
            isDownloaded: { _ in true },
            microphoneStatus: { .authorized },
            requestMicrophone: { true },
            playSound: { _ in }
        )
        services.detector = detector
        services.microphones = microphones
        services.ducker = ducker
        services.media = media
        services.failed = FailedRecordings(directory: directory.appendingPathComponent("Failed"))
        // "test" stands in for a misheard name, so it is not an ordinary word.
        services.isOrdinaryWord = { ["hello", "from", "the"].contains($0.lowercased()) }
        let flag = triggerDown
        services.isInputDown = { _ in flag.down }
        let directory = directory
        controller = DictationController(
            settings: DictationSettingsStore(defaults: defaults),
            services: services,
            history: { try DictationHistory(directory: directory) },
            showsHUD: false
        )
        controller.start()
    }

    func finishAndWait() async {
        controller.finish()
        await controller.waitForWork()
    }

    /// Lets commands queued from the key handler run.
    func settle() async {
        try? await Task.sleep(for: .milliseconds(50))
    }

    /// For results a busy machine may deliver long after `settle` returns.
    func wait(until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
struct DictationControllerTests {
    @Test func localCleanupCanFinishAfterTheOldThreeSecondLimit() async {
        struct ColdModel: TextRefiner {
            func prewarm(instructions: String, style: DictationStyle) async {}
            func refine(_ text: String, instructions: String, style: DictationStyle) async throws -> String {
                try await Task.sleep(for: .milliseconds(3200))
                return "Hello from the test."
            }
            func edit(selection: String, instruction: String) async throws -> String { selection }
        }
        let harness = Harness(refiner: ColdModel())
        harness.controller.toggle()
        await harness.finishAndWait()
        #expect(harness.inserter.inserted == ["Hello from the test."])
        #expect(harness.controller.lastResult?.usedModel == true)
        #expect(harness.controller.lastResult?.note == nil)
    }

    @Test func skipPolishingInsertsBasicTextOnce() async {
        struct Slow: TextRefiner {
            func prewarm(instructions: String, style: DictationStyle) async {}
            func refine(_ text: String, instructions: String, style: DictationStyle) async throws -> String {
                try await Task.sleep(for: .seconds(30))
                return "Late result"
            }
            func edit(selection: String, instruction: String) async throws -> String { selection }
        }
        let harness = Harness(refiner: Slow())
        harness.controller.toggle()
        harness.controller.finish()
        await harness.wait { harness.controller.phase == .polishing }
        harness.controller.skipPolishing()
        await harness.controller.waitForWork()
        #expect(harness.inserter.inserted == ["Hello from the test"])
        #expect(harness.controller.phase == .done)
    }

    @Test(arguments: [true, false])
    func skipAndCancelReturnBeforeAnUncooperativeModel(skip: Bool) async throws {
        @MainActor final class PausedModel: TextRefiner {
            var pending: CheckedContinuation<String, Never>?
            func prewarm(instructions: String, style: DictationStyle) async {}
            func refine(_ text: String, instructions: String, style: DictationStyle) async throws -> String {
                await withCheckedContinuation { pending = $0 }
            }
            func edit(selection: String, instruction: String) async throws -> String { selection }
        }
        let model = PausedModel()
        let harness = Harness(refiner: model)
        harness.controller.toggle()
        harness.controller.finish()
        await harness.wait { model.pending != nil }
        let pending = try #require(model.pending)
        defer { pending.resume(returning: "Hello from the test.") }
        #expect(harness.controller.phase == .polishing)
        if skip { harness.controller.skipPolishing() } else { harness.controller.cancel() }
        // Bound the test even if a regression starts waiting on the model.
        try await DictationPipeline.withDeadline(.now + .seconds(5)) {
            await harness.controller.waitForWork()
        }
        #expect(harness.inserter.inserted == (skip ? ["Hello from the test"] : []))
        #expect(harness.controller.lastResult?.note == nil)
        #expect(harness.controller.phase == (skip ? .done : .idle))
    }

    @Test func recordsCleansInsertsAndRemembers() async throws {
        let harness = Harness()
        harness.controller.toggle()
        #expect(harness.controller.phase == .recording)
        #expect(harness.controller.handsFree)
        await harness.finishAndWait()
        #expect(harness.inserter.inserted == ["Hello from the test."])
        #expect(harness.controller.phase == .done)
        #expect(try harness.controller.history?.entries().first?.raw == "um hello from the test")
    }

    @Test func holdingTheKeyDictates() async {
        let harness = Harness()
        let down = DictationKeyEvent.modifier(keyCode: 63, flags: TriggerKey.fn.flagMask)
        _ = harness.controller.handle(down, at: 10)
        await harness.settle()
        #expect(harness.controller.phase == .recording)
        #expect(!harness.controller.handsFree)
        _ = harness.controller.handle(.modifier(keyCode: 63, flags: 0), at: 12)
        await harness.settle()
        await harness.controller.waitForWork()
        #expect(harness.inserter.inserted.count == 1)
    }

    @Test func doubleTappingStaysHandsFreeUntilTheNextTap() async {
        let harness = Harness()
        let down = DictationKeyEvent.modifier(keyCode: 63, flags: TriggerKey.fn.flagMask)
        let up = DictationKeyEvent.modifier(keyCode: 63, flags: 0)
        _ = harness.controller.handle(down, at: 10)
        _ = harness.controller.handle(up, at: 10.1)
        // The globe key's echo must not break the double tap.
        _ = harness.controller.handle(.key(keyCode: 179), at: 10.11)
        _ = harness.controller.handle(down, at: 10.3)
        _ = harness.controller.handle(up, at: 10.4)
        await harness.settle()
        #expect(harness.controller.phase == .recording)
        #expect(harness.controller.handsFree)
        _ = harness.controller.handle(down, at: 15)
        _ = harness.controller.handle(up, at: 15.1)
        await harness.settle()
        await harness.controller.waitForWork()
        #expect(harness.inserter.inserted.count == 1)
    }

    @Test func aSingleTapClosesAsSoonAsTheKeyComesUp() async {
        let harness = Harness()
        _ = harness.controller.handle(.modifier(keyCode: 63, flags: TriggerKey.fn.flagMask), at: 10)
        _ = harness.controller.handle(.modifier(keyCode: 63, flags: 0), at: 10.09)
        await harness.settle()
        #expect(harness.controller.phase == .idle)
        #expect(!harness.recorder.isRecording)
        #expect(harness.inserter.inserted.isEmpty)
    }

    @Test func holdingTheSecondPressTalksAndInserts() async {
        let harness = Harness()
        let down = DictationKeyEvent.modifier(keyCode: 63, flags: TriggerKey.fn.flagMask)
        let up = DictationKeyEvent.modifier(keyCode: 63, flags: 0)
        _ = harness.controller.handle(down, at: 10)
        _ = harness.controller.handle(up, at: 10.1)
        _ = harness.controller.handle(down, at: 10.3)
        _ = harness.controller.handle(up, at: 13)
        await harness.settle()
        await harness.controller.waitForWork()
        #expect(harness.inserter.inserted.count == 1)
    }

    @Test func aKeyTheSystemNeverReportsDownStaysAHold() async {
        let harness = Harness()
        harness.setTriggerDown(false)
        _ = harness.controller.handle(.modifier(keyCode: 63, flags: TriggerKey.fn.flagMask), at: 10)
        await harness.settle()
        for _ in 0..<30 { harness.controller.checkForLostRelease() }
        #expect(!harness.controller.handsFree)
        _ = harness.controller.handle(.modifier(keyCode: 63, flags: 0), at: 13)
        await harness.settle()
        await harness.controller.waitForWork()
        #expect(harness.inserter.inserted.count == 1)
    }

    @Test func aLostReleaseGivesTheRecordingControls() async {
        let harness = Harness()
        harness.setTriggerDown(true)
        _ = harness.controller.handle(.modifier(keyCode: 63, flags: TriggerKey.fn.flagMask), at: 10)
        await harness.settle()
        harness.controller.checkForLostRelease()
        harness.setTriggerDown(false)
        for _ in 0..<10 { harness.controller.checkForLostRelease() }
        await harness.settle()
        #expect(harness.controller.handsFree)
        harness.controller.cancel()
    }

    @Test func escapeThrowsTheRecordingAwayAndIsSwallowed() async {
        let harness = Harness()
        #expect(!harness.controller.handle(.key(keyCode: 53)), "Escape passes through when idle")
        harness.controller.toggle()
        #expect(harness.controller.handle(.key(keyCode: 53)))
        await harness.settle()
        #expect(harness.controller.phase == .idle)
        #expect(!harness.recorder.isRecording)
        #expect(harness.inserter.inserted.isEmpty)
    }

    @Test func theKeyUsedWithAnotherKeyInsertsNothing() async {
        let harness = Harness()
        _ = harness.controller.handle(.modifier(keyCode: 63, flags: TriggerKey.fn.flagMask), at: 1)
        _ = harness.controller.handle(.key(keyCode: 123), at: 1.1)
        await harness.settle()
        #expect(harness.controller.phase == .idle)
        #expect(!harness.recorder.isRecording)
    }

    @Test func passwordFieldsAreRefused() {
        let harness = Harness()
        harness.inserter.snapshot.isSecure = true
        harness.controller.toggle()
        #expect(!harness.recorder.isRecording)
        #expect(harness.controller.phase == .message("Dictation is off in password fields."))
    }

    @Test func textThatCannotBeTypedIsOfferedForCopying() async {
        let harness = Harness()
        harness.inserter.outcome = .refused("You switched apps while dictating.")
        harness.controller.toggle()
        await harness.finishAndWait()
        #expect(harness.controller.phase == .recovery(text: "Hello from the test.", reason: "You switched apps while dictating. Copied to your clipboard."))
        #expect(harness.inserter.copied == ["Hello from the test."])
    }

    @Test func aFailedTranscriptionCanBeRetried() async {
        let harness = Harness(engine: FakeEngine(failures: 1))
        harness.controller.toggle()
        await harness.finishAndWait()
        #expect(harness.controller.canRetry)
        #expect(harness.controller.phase == .message("engine broke"))
        harness.controller.retry()
        await harness.controller.waitForWork()
        #expect(harness.inserter.inserted == ["Hello from the test."])
    }

    @Test func cancellingWhileTranscribingInsertsNothing() async {
        let harness = Harness()
        harness.controller.toggle()
        harness.controller.finish()
        harness.controller.cancel()
        await harness.controller.waitForWork()
        #expect(harness.inserter.inserted.isEmpty)
        #expect(harness.controller.phase == .idle)
    }

    @Test func editingRewritesTheSelection() async {
        let harness = Harness()
        harness.inserter.selected = "make me loud"
        harness.controller.toggleEdit()
        await harness.settle()
        #expect(harness.controller.isEditing)
        await harness.finishAndWait()
        #expect(harness.inserter.inserted == ["MAKE ME LOUD"])
    }

    @Test func cancellingAnEditWhileReadingTheSelectionStartsNothing() async {
        let harness = Harness()
        harness.inserter.selected = "text"
        harness.controller.toggleEdit()
        harness.controller.cancel()
        await harness.settle()
        #expect(!harness.recorder.isRecording)
        #expect(harness.controller.phase == .idle)
    }

    @Test func sleepStopsRecordingButKeepsTheAudio() {
        let harness = Harness()
        harness.controller.toggle()
        harness.controller.interruptRecording("slept")
        #expect(!harness.recorder.isRecording)
        #expect(harness.controller.canRetry)
        #expect(harness.inserter.inserted.isEmpty)
    }

    @Test func switchingTabWindowOrAppIsNoticed() {
        let window = AXHandle(AXUIElementCreateApplication(1))
        let fieldA = AXHandle(AXUIElementCreateApplication(2))
        let fieldB = AXHandle(AXUIElementCreateApplication(3))
        var start = FocusSnapshot(pid: 42, windowTitle: "Inbox")
        start.window = window
        start.field = fieldA
        var now = start
        #expect(start.movement(to: now) == nil)
        now.field = fieldB
        #expect(start.movement(to: now) == nil, "an editor may rebuild its node")
        now.windowTitle = "Other tab"
        #expect(start.movement(to: now) != nil)
        now = start
        now.window = fieldB
        #expect(start.movement(to: now) != nil)
        now = start
        now.pid = 7
        #expect(start.movement(to: now) != nil)
    }

    @Test func aShortRecordingWithNoSpeechJustCloses() async {
        let harness = Harness(detector: SilentDetector())
        harness.controller.toggle()
        await harness.finishAndWait()
        #expect(harness.inserter.inserted.isEmpty)
        #expect(harness.controller.phase == .idle)
    }

    @Test func aLongOneCanBeRetriedPastTheDetector() async {
        let harness = Harness(detector: SilentDetector())
        harness.recorder.samples = [Float](repeating: 0.2, count: 48_000)
        harness.controller.toggle()
        await harness.finishAndWait()
        #expect(harness.controller.phase == .message("No speech heard"))
        harness.controller.retry()
        await harness.controller.waitForWork()
        #expect(harness.inserter.inserted == ["Hello from the test."])
    }

    @Test func fixingAWordAfterDictatingTeachesTheDictionary() async {
        let harness = Harness()
        harness.inserter.snapshot.field = AXHandle(AXUIElementCreateApplication(1))
        harness.inserter.fieldText = ""
        harness.controller.toggle()
        await harness.finishAndWait()
        harness.inserter.fieldText = "Hello from the Tesst."
        harness.controller.finishWatching()
        #expect(harness.controller.settings.value.dictionary.first?.term == "Tesst")
        #expect(harness.controller.phase != .idle)
    }

    @Test func connectingAHeadsetSwitchesToIt() async {
        let mics = FakeMicrophones()
        let harness = Harness(microphones: mics)
        #expect(harness.controller.activeMicrophone?.id == "built")
        mics.connect(Microphone(id: "pods", name: "AirPods", kind: .bluetooth))
        #expect(harness.controller.activeMicrophone?.id == "pods")
        #expect(harness.controller.phase == .message("Using AirPods"))
        harness.controller.toggle()
        #expect(harness.recorder.microphoneID == "pods")
        // Taking them off mid-sentence keeps what was said.
        mics.disconnect("pods")
        await harness.controller.waitForWork()
        #expect(harness.inserter.inserted.count == 1)
        #expect(harness.controller.activeMicrophone?.id == "built")
    }

    @Test func aChosenMicrophoneStaysChosen() {
        let mics = FakeMicrophones()
        let harness = Harness(microphones: mics)
        harness.controller.selectMicrophone("built")
        mics.connect(Microphone(id: "pods", name: "AirPods", kind: .bluetooth))
        #expect(harness.controller.activeMicrophone?.id == "built")
        harness.controller.nextMicrophone()
        #expect(harness.controller.activeMicrophone?.id == "pods")
    }

    @Test func anEditThatSettlesIsLearnedAndCanBeUndoneFromThePill() async throws {
        let harness = Harness()
        harness.inserter.snapshot.field = AXHandle(AXUIElementCreateApplication(1))
        harness.inserter.fieldText = "Hello from the test."
        harness.controller.toggle()
        await harness.finishAndWait()
        harness.inserter.fieldText = "Hello from the Tesst."
        harness.controller.lookAtWatchedField()
        harness.controller.lookAtWatchedField()
        try? await Task.sleep(for: .milliseconds(600))
        guard case .dictionary(.added(let changes)) = harness.controller.phase else {
            Issue.record("expected a pill, got \(harness.controller.phase)")
            return
        }
        harness.controller.undoDictionary(changes)
        #expect(harness.controller.settings.value.dictionary.isEmpty)
        #expect(harness.controller.phase == .dictionary(.removed(changes)))
        harness.controller.redoDictionary(changes)
        #expect(harness.controller.settings.value.dictionary.first?.term == "Tesst")
    }

    @Test func aFailedRecordingIsSavedAndRemovedOnceRetried() async throws {
        let harness = Harness(engine: FakeEngine(failures: 1))
        harness.controller.toggle()
        await harness.finishAndWait()
        let saved = try #require(harness.controller.failedRecordings.first)
        #expect(saved.reason == "engine broke")
        harness.controller.retry()
        await harness.controller.waitForWork()
        #expect(harness.controller.failedRecordings.isEmpty)
    }

    @Test func aSavedRecordingCanBeRetriedFromTheApp() async throws {
        let harness = Harness(engine: FakeEngine(failures: 1))
        harness.controller.toggle()
        await harness.finishAndWait()
        let saved = try #require(harness.controller.failedRecordings.first)
        let text = try await harness.controller.retrySaved(saved)
        #expect(text == "Hello from the test.")
        #expect(harness.controller.failedRecordings.isEmpty)
    }

    @Test func otherAudioIsLoweredOnlyWhileRecording() async {
        let ducker = FakeDucker()
        let harness = Harness(ducker: ducker)
        harness.controller.toggle()
        #expect(ducker.level == 0.2)
        harness.controller.finish()
        #expect(ducker.level == nil)
        await harness.controller.waitForWork()
        harness.controller.toggle()
        harness.controller.cancel()
        #expect(ducker.level == nil)
    }

    @Test func cancellingALongRecordingTakesTwoPresses() async {
        let harness = Harness()
        harness.recorder.length = 12
        // A starved machine can take longer than the real window between presses.
        harness.controller.confirmWindow = .seconds(600)
        harness.controller.toggle()
        #expect(harness.controller.handle(.key(keyCode: 53)))
        await harness.wait { harness.controller.cancelArmed }
        #expect(harness.controller.phase == .recording && harness.controller.cancelArmed)
        #expect(harness.controller.handle(.key(keyCode: 53)))
        await harness.wait { harness.controller.phase == .idle }
        #expect(harness.controller.phase == .idle)
        #expect(harness.inserter.inserted.isEmpty)
    }

    @Test func aShortRecordingStillCancelsAtOnce() {
        let harness = Harness()
        harness.controller.toggle()
        harness.controller.requestCancel()
        #expect(harness.controller.phase == .idle)
    }

    @Test func theStopPhraseEndsHandsFreeAndIsLeftOut() async {
        let harness = Harness(engine: FakeEngine(text: "um hello from the test, stop dictation."))
        harness.recorder.length = 3
        harness.controller.toggle()
        // The phrase is listened for on a timer, which a busy machine runs late.
        let deadline = ContinuousClock.now + .seconds(20)
        while harness.inserter.inserted.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        await harness.controller.waitForWork()
        #expect(harness.controller.lastResult?.raw == "um hello from the test")
        #expect(harness.inserter.inserted.count == 1)
    }

    @Test func pausingMediaReplacesLoweringIt() {
        let ducker = FakeDucker()
        let media = FakeMedia()
        let harness = Harness(ducker: ducker, media: media)
        harness.controller.settings.value.otherAudio = .pause
        harness.controller.toggle()
        #expect(media.isPaused && ducker.level == nil)
        harness.controller.cancel()
        #expect(!media.isPaused)
    }

    @Test func movingIntoAnotherTextFieldTypesThere() async {
        let harness = Harness()
        harness.controller.toggle()
        harness.inserter.snapshot = FocusSnapshot(pid: 99, bundleID: "com.apple.Notes", appName: "Notes")
        harness.inserter.snapshot.isEditable = true
        await harness.finishAndWait()
        #expect(harness.inserter.expected == [nil])
    }

    @Test func movingSomewhereWithoutAFieldKeepsTheOriginalCheck() async {
        let harness = Harness()
        harness.controller.toggle()
        harness.inserter.snapshot = FocusSnapshot(pid: 99)
        await harness.finishAndWait()
        #expect(harness.inserter.expected.first??.pid == 42)
    }

    @Test func fixingAPastDictationUpdatesItAndLearns() async throws {
        let harness = Harness()
        harness.controller.toggle()
        await harness.finishAndWait()
        let entry = try #require(harness.controller.recentEntries().first)
        harness.controller.fixHistoryEntry(entry, text: "Hello from the Tesst.")
        #expect(harness.controller.recentEntries().first?.text == "Hello from the Tesst.")
        #expect(harness.controller.settings.value.dictionary.first?.term == "Tesst")
    }

    @Test func silentRecordingsInsertNothing() async {
        let harness = Harness()
        harness.recorder.samples = [Float](repeating: 0, count: 16_000)
        harness.controller.toggle()
        await harness.finishAndWait()
        #expect(harness.inserter.inserted.isEmpty)
    }

    private func addF13(_ harness: Harness, layer: TriggerLayer = .dictate) {
        harness.controller.settings.value.triggers.append(TriggerBinding(input: .key(keyCode: 105), layer: layer))
    }

    @Test func holdingAPlainKeyDictatesAndIsSwallowed() async {
        let harness = Harness()
        addF13(harness)
        #expect(harness.controller.handle(.key(keyCode: 105), at: 10))
        await harness.settle()
        #expect(harness.controller.phase == .recording)
        #expect(!harness.controller.handsFree)
        #expect(harness.controller.handle(.key(keyCode: 105, isRepeat: true), at: 10.5), "autorepeat is swallowed")
        await harness.settle()
        #expect(harness.controller.phase == .recording)
        #expect(harness.controller.handle(.keyUp(keyCode: 105), at: 12))
        await harness.settle()
        await harness.controller.waitForWork()
        #expect(harness.inserter.inserted.count == 1)
        #expect(harness.controller.activeBinding == nil)
    }

    @Test func fnStillWorksBesideAPlainKey() async {
        let harness = Harness()
        addF13(harness)
        _ = harness.controller.handle(.modifier(keyCode: 63, flags: TriggerKey.fn.flagMask), at: 10)
        await harness.settle()
        #expect(harness.controller.phase == .recording)
        _ = harness.controller.handle(.modifier(keyCode: 63, flags: 0), at: 12)
        await harness.settle()
        await harness.controller.waitForWork()
        #expect(harness.inserter.inserted.count == 1)
    }

    @Test func otherKeysAndTheirReleasesPassThrough() {
        let harness = Harness()
        addF13(harness)
        #expect(!harness.controller.handle(.key(keyCode: 0)))
        #expect(!harness.controller.handle(.keyUp(keyCode: 0)))
        #expect(!harness.controller.handle(.keyUp(keyCode: 105)), "a release with no press is left alone")
    }

    @Test func aSecondDictationKeyCancelsTheHeldOne() async {
        let harness = Harness()
        addF13(harness)
        _ = harness.controller.handle(.modifier(keyCode: 63, flags: TriggerKey.fn.flagMask), at: 10)
        await harness.settle()
        #expect(harness.controller.handle(.key(keyCode: 105), at: 10.5))
        await harness.settle()
        #expect(harness.controller.phase == .idle)
        #expect(harness.inserter.inserted.isEmpty)
    }

    @Test func doubleTappingAPlainKeyIsHandsFreeAndEndsOnPress() async {
        let harness = Harness()
        addF13(harness)
        _ = harness.controller.handle(.key(keyCode: 105), at: 10)
        _ = harness.controller.handle(.keyUp(keyCode: 105), at: 10.1)
        _ = harness.controller.handle(.key(keyCode: 105), at: 10.3)
        _ = harness.controller.handle(.keyUp(keyCode: 105), at: 10.4)
        await harness.settle()
        #expect(harness.controller.handsFree)
        harness.setTriggerDown(false)
        _ = harness.controller.handle(.key(keyCode: 105), at: 15)
        await harness.settle()
        await harness.controller.waitForWork()
        #expect(harness.inserter.inserted.count == 1)
    }

    @Test func aStyleKeyRecordsInItsStyleForThatTakeOnly() async throws {
        let harness = Harness()
        addF13(harness, layer: .style(id: DictationStyle.formal.id))
        _ = harness.controller.handle(.key(keyCode: 105), at: 10)
        await harness.settle()
        #expect(harness.controller.styleName == DictationStyle.formal.name)
        _ = harness.controller.handle(.keyUp(keyCode: 105), at: 12)
        await harness.settle()
        await harness.controller.waitForWork()
        #expect(harness.controller.lastResult?.styleName == DictationStyle.formal.name)
        harness.controller.toggle()
        #expect(harness.controller.styleName == DictationStyle.natural.name)
        harness.controller.cancel()
    }

    @Test func aRetryKeepsTheKeysStyle() async {
        let harness = Harness(engine: FakeEngine(failures: 1))
        addF13(harness, layer: .style(id: DictationStyle.formal.id))
        _ = harness.controller.handle(.key(keyCode: 105), at: 10)
        await harness.settle()
        _ = harness.controller.handle(.keyUp(keyCode: 105), at: 12)
        await harness.settle()
        await harness.controller.waitForWork()
        harness.controller.retry()
        await harness.controller.waitForWork()
        #expect(harness.controller.lastResult?.styleName == DictationStyle.formal.name)
    }

    @Test func aKeyForARemovedStyleUsesTheUsualOne() async {
        let harness = Harness()
        addF13(harness, layer: .style(id: "gone"))
        _ = harness.controller.handle(.key(keyCode: 105), at: 10)
        await harness.settle()
        #expect(harness.controller.styleName == DictationStyle.natural.name)
        harness.controller.cancel()
    }

    @Test func holdingAnEditKeyRewritesTheSelection() async {
        let harness = Harness()
        harness.inserter.selected = "make me loud"
        addF13(harness, layer: .editSelection)
        _ = harness.controller.handle(.key(keyCode: 105), at: 10)
        // Reading the selection takes two turns of the main actor, which a
        // busy machine runs late.
        let deadline = ContinuousClock.now + .seconds(20)
        while !harness.controller.isEditing, ContinuousClock.now < deadline { await harness.settle() }
        #expect(harness.controller.isEditing)
        #expect(!harness.controller.handsFree)
        _ = harness.controller.handle(.keyUp(keyCode: 105), at: 12)
        await harness.settle()
        await harness.controller.waitForWork()
        #expect(harness.inserter.inserted == ["MAKE ME LOUD"])
    }

    @Test func releasingAnEditKeyBeforeTheSelectionIsReadRecordsNothing() async {
        let harness = Harness()
        harness.inserter.selected = "text"
        addF13(harness, layer: .editSelection)
        _ = harness.controller.handle(.key(keyCode: 105), at: 10)
        _ = harness.controller.handle(.keyUp(keyCode: 105), at: 12)
        await harness.settle()
        await harness.controller.waitForWork()
        #expect(harness.controller.phase == .idle)
        #expect(!harness.recorder.isRecording)
    }

    @Test func theLeftCommandKeyIsNotTheRightOne() {
        // maskCommand plus the left key's device bit.
        let left: UInt64 = 0x0010_0000 | 0x0000_0008
        let right: UInt64 = 0x0010_0000 | 0x0000_0010
        #expect(!TriggerKey.rightCommand.isDown(in: left))
        #expect(TriggerKey.rightCommand.isDown(in: right))
        #expect(!TriggerKey.rightOption.isDown(in: 0x0008_0000 | 0x0000_0020))
        #expect(!TriggerKey.rightControl.isDown(in: 0x0004_0000 | 0x0000_0001))
    }
}

extension DictationControllerTests {
}

extension DictationControllerTests {
}

import Foundation
import Testing
@testable import Dictation

struct TriggerStateMachineTests {
    @Test func holdingThenReleasingFinishes() {
        var machine = TriggerStateMachine()
        #expect(machine.handle(.keyDown, at: 0) == [.start])
        #expect(machine.handle(.keyUp, at: 1) == [.finish])
        #expect(!machine.isActive)
    }

    @Test func singleShortTapIsDiscarded() {
        var machine = TriggerStateMachine()
        _ = machine.handle(.keyDown, at: 0)
        #expect(machine.handle(.keyUp, at: 0.1) == [.awaitSecondTap])
        #expect(machine.handle(.tapTimeout, at: 0.5) == [.cancel])
    }

    @Test func doubleTapLocksAndNextTapFinishesOnRelease() {
        var machine = TriggerStateMachine()
        _ = machine.handle(.keyDown, at: 0)
        _ = machine.handle(.keyUp, at: 0.1)
        #expect(machine.handle(.keyDown, at: 0.2) == [.handsFree])
        #expect(machine.handle(.keyUp, at: 0.3) == [])
        #expect(machine.handle(.otherKey, at: 1) == [], "typing is allowed while hands-free")
        #expect(machine.handle(.keyDown, at: 5) == [])
        #expect(machine.handle(.keyUp, at: 5.1) == [.finish])
    }

    @Test func aLateSecondPressIsAHoldNotADoubleTap() {
        var machine = TriggerStateMachine()
        _ = machine.handle(.keyDown, at: 0)
        _ = machine.handle(.keyUp, at: 0.1)
        #expect(machine.handle(.keyDown, at: 1.5) == [.start])
        #expect(machine.handle(.keyUp, at: 3) == [.finish])
    }

    @Test func aSecondPressHalfASecondLaterIsStillADoubleTap() {
        var machine = TriggerStateMachine()
        _ = machine.handle(.keyDown, at: 0)
        _ = machine.handle(.keyUp, at: 0.11)
        #expect(machine.handle(.keyDown, at: 0.6) == [.handsFree])
        #expect(machine.handle(.keyUp, at: 0.7) == [])
        #expect(machine.state == .handsFree)
    }

    @Test func handsFreeCanFinishAsTheKeyGoesDown() {
        var machine = TriggerStateMachine()
        machine.finishOnPress = true
        machine.enterHandsFree()
        #expect(machine.handle(.keyDown, at: 1) == [.finish])
        #expect(machine.handle(.keyUp, at: 1.1) == [])
    }

    @Test func tappingThenHoldingActsAsAHold() {
        var machine = TriggerStateMachine()
        _ = machine.handle(.keyDown, at: 0)
        _ = machine.handle(.keyUp, at: 0.1)
        #expect(machine.handle(.keyDown, at: 0.5) == [.handsFree])
        #expect(machine.handle(.keyUp, at: 3) == [.finish])
    }

    @Test func eventTimestampsAreReadInEitherUnit() {
        let tick = 125.0 / 3 / 1e9
        #expect(abs(KeyEventTime.seconds(99_000_000_000, now: 100, secondsPerTick: tick) - 99) < 0.001)
        #expect(abs(KeyEventTime.seconds(UInt64(99 / tick), now: 100, secondsPerTick: tick) - 99) < 0.001)
        #expect(KeyEventTime.seconds(0, now: 100, secondsPerTick: tick) == 100)
    }

    @Test func usingTheKeyAsAModifierCancels() {
        var machine = TriggerStateMachine()
        _ = machine.handle(.keyDown, at: 0)
        #expect(machine.handle(.otherKey, at: 0.1) == [.cancel])
        #expect(machine.handle(.keyUp, at: 0.2) == [])
    }

    @Test func escapeCancelsOnlyWhenActive() {
        var machine = TriggerStateMachine()
        #expect(machine.handle(.escape, at: 0) == [])
        _ = machine.handle(.keyDown, at: 0)
        #expect(machine.handle(.escape, at: 0.1) == [.cancel])
    }

    @Test func tapWithoutDoubleTapCancels() {
        var machine = TriggerStateMachine(doubleTapEnabled: false)
        _ = machine.handle(.keyDown, at: 0)
        #expect(machine.handle(.keyUp, at: 0.1) == [.cancel])
    }
}

struct DictationTextRulesTests {
    @Test func removesFillersAndDoubledSmallWords() {
        #expect(TextRules.removeFillers("Um, so the the plan is, uh, good.") == "So the plan is good.")
        #expect(TextRules.removeFillers("And, uh, bring it") == "And bring it")
        #expect(TextRules.removeFillers("I had had enough of that that day") == "I had had enough of that that day")
        #expect(TextRules.removeFillers("The album was humming") == "The album was humming")
    }

    @Test func spokenCommandsNeedToBeSetApart() {
        #expect(TextRules.applySpokenCommands("First point. New line. Second point.") == "First point.\nSecond point.")
        #expect(TextRules.applySpokenCommands("Hello, new paragraph, goodbye") == "Hello\n\nGoodbye")
        #expect(TextRules.applySpokenCommands("We need a new line of products") == "We need a new line of products")
    }

    @Test func scratchThatDropsTheSentence() {
        #expect(TextRules.applySpokenCommands("Keep this. Send it to John, scratch that. Send it to Sara.")
            == "Keep this. Send it to Sara.")
        #expect(TextRules.applySpokenCommands("Keep this. Drop this. Scratch that. Done.") == "Keep this. Done.")
    }

    @Test func longTextIsSplitWithoutLosingWords() {
        let text = String(repeating: "This is a sentence about nothing much. ", count: 80)
        let chunks = TextRules.chunks(text, limit: 500)
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { $0.count <= 500 })
        #expect(CleanupGuard.words(chunks.joined(separator: " ")) == CleanupGuard.words(text))
        let unpunctuated = String(repeating: "word ", count: 300)
        #expect(TextRules.chunks(unpunctuated, limit: 200).allSatisfy { $0.count <= 200 })
    }

    @Test func styleMechanics() {
        #expect(TextRules.apply(style: .terminal, to: "git status\nthen push.") == "git status then push")
        #expect(TextRules.apply(style: .veryCasual, to: "See You Soon.") == "see you soon")
        #expect(TextRules.apply(style: .message, to: "Wait...") == "Wait...")
    }

    @Test func vocabularyReplacesWholeWordsOnce() {
        let entries = [VocabularyEntry(term: "Kubernetes", soundsLike: ["cooper netties"]), VocabularyEntry(term: "C++")]
        #expect(PhraseReplacer.applyVocabulary("I love Cooper Netties and c++.", entries) == "I love Kubernetes and C++.")
        #expect(PhraseReplacer.applyVocabulary("cooper nettiesx", entries) == "cooper nettiesx")
    }

    @Test func snippets() {
        let snippets = [Snippet(trigger: "my calendar link", expansion: "https://example.com/cal"), Snippet(trigger: "sig", expansion: "Best, N")]
        #expect(PhraseReplacer.wholeSnippet("My calendar link.", snippets) == "https://example.com/cal")
        #expect(PhraseReplacer.applyInlineSnippets("Here is my calendar link for you", snippets) == "Here is https://example.com/cal for you")
        #expect(PhraseReplacer.applyInlineSnippets("the sig is missing", snippets) == "the sig is missing")
    }

    @Test func smartSpacing() {
        #expect(SmartSpacing.fit("The end", after: "and then,") == " the end")
        #expect(SmartSpacing.fit("I agree", after: "and") == " I agree")
        #expect(SmartSpacing.fit("Priya said", after: "and") == " Priya said")
        #expect(SmartSpacing.fit("The end", after: "Done. ") == "The end")
        #expect(SmartSpacing.fit("The end", after: "Done.") == " The end")
        #expect(SmartSpacing.fit("Hello", after: nil) == "Hello")
    }

    @Test func websiteRulesApplyOnlyInBrowsers() {
        let settings = DictationSettings()
        func style(_ bundle: String?, _ title: String?) -> String {
            StyleResolver.style(bundleID: bundle, windowTitle: title, settings: settings).id
        }
        #expect(style("com.tinyspeck.slackmacgap", nil) == "message")
        #expect(style("com.google.Chrome", "Inbox - Gmail") == "email")
        #expect(style("com.apple.TextEdit", "Gmail notes.txt") == "natural")
        #expect(style(nil, nil) == "natural")
    }

    @Test func settingsSurviveMissingKeys() throws {
        let decoded = try JSONDecoder().decode(DictationSettings.self, from: Data(#"{"cleanup":"rules","engine":"bogus"}"#.utf8))
        #expect(decoded.cleanup == .rules)
        #expect(decoded.engine == .parakeetV3)
        #expect(decoded.styles == DictationStyle.builtIns)
    }
}

struct CleanupGuardTests {
    @Test func acceptsRealCleanup() {
        #expect(CleanupGuard.rejection(raw: "um so we should meet tuesday no wait wednesday and bring the report",
                                       cleaned: "So we should meet Wednesday and bring the report.") == nil)
        #expect(CleanupGuard.rejection(raw: "the build fails because use effect runs twice",
                                       cleaned: "The build fails because useEffect runs twice.") == nil)
    }

    @Test func refusesAnswersAndInventions() {
        #expect(CleanupGuard.rejection(raw: "what is the capital of france",
                                       cleaned: "The capital of France is Paris, a major European city known for art.") != nil)
        #expect(CleanupGuard.rejection(raw: "write a poem about cats",
                                       cleaned: "Sure, here is a poem about cats.") != nil)
        #expect(CleanupGuard.rejection(raw: "hello there", cleaned: "") != nil)
        #expect(CleanupGuard.rejection(raw: "what is the capital of france", cleaned: "Paris.") != nil)
        #expect(CleanupGuard.rejection(raw: "who wrote hamlet", cleaned: "Shakespeare.") != nil)
        #expect(CleanupGuard.rejection(raw: "i love cooper netties", cleaned: "I love Kubernetes.", vocabulary: ["Kubernetes"]) == nil)
    }

    @Test func rewritingStylesAreLooser() {
        #expect(CleanupGuard.rejection(raw: "see you tomorrow my friend", cleaned: "À demain, mon ami.", allowRewrite: true) == nil)
    }
}

private struct FakeRefiner: TextRefiner {
    var reply: @Sendable (String) async throws -> String
    func prewarm(instructions: String, style: DictationStyle) async {}
    func refine(_ text: String, instructions: String, style: DictationStyle) async throws -> String { try await reply(text) }
    func edit(selection: String, instruction: String) async throws -> String { try await reply(selection) }
}

struct DictationPipelineTests {
    @Test(arguments: [CleanupKind.apple, .s1mini, .s1Apple])
    func localCleanupWaitsForCompletionEvenWithSavedLimit(kind: CleanupKind) throws {
        var settings = try JSONDecoder().decode(DictationSettings.self, from: Data(#"{"limitCleanupWait":true}"#.utf8))
        settings.cleanup = kind
        let rewrite = DictationStyle(name: "Translation", allowRewrite: true)
        #expect(settings.interactiveTimeout(for: "we ship on friday", style: .natural) == nil)
        #expect(settings.interactiveTimeout(for: "we ship on friday", style: rewrite) == nil)
        #expect(DictationPipeline(settings: settings, refiner: nil).timeout == nil)
        #expect(DictationPipeline(settings: settings, refiner: nil, remoteTimeout: .seconds(30)).timeout == nil)
        settings.limitCleanupWait = false
        #expect(settings.interactiveTimeout(for: "we ship on friday", style: .natural) == nil)
    }

    @Test func remoteInteractiveBudgetIsBoundedAndOldSettingsCanOptOut() throws {
        var settings = try JSONDecoder().decode(DictationSettings.self, from: Data(#"{"cleanup":"cloud"}"#.utf8))
        #expect(DictationPipeline(settings: settings, refiner: nil).timeout == .seconds(10))
        let long = String(repeating: "words ", count: 500)
        #expect(settings.interactiveTimeout(for: long, style: .natural) == .seconds(3))
        let rewrite = DictationStyle(name: "Translation", allowRewrite: true)
        #expect(settings.interactiveTimeout(for: long, style: rewrite) == .seconds(30))
        settings.limitCleanupWait = false
        #expect(settings.interactiveTimeout(for: long, style: .natural) == .seconds(30))
    }

    @Test func expiredDeadlineNeverStartsAnotherModelRequest() async {
        let pipeline = DictationPipeline(settings: DictationSettings(), refiner: FakeRefiner { text in
            Issue.record("The deadline has already expired")
            return text
        }, timeout: .zero)
        let result = await pipeline.process("one two three\nfour five six", style: .natural)
        #expect(result.text == "one two three\nfour five six")
        #expect(!result.usedModel)
    }

    @Test func usesTheModelWhenItBehaves() async {
        let pipeline = DictationPipeline(settings: DictationSettings(), refiner: FakeRefiner { _ in "We ship on Friday." })
        let result = await pipeline.process("um we ship on friday", style: .natural)
        #expect(result.text == "We ship on Friday.")
        #expect(result.usedModel)
        #expect(result.note == nil)
    }

    @Test func keepsTheSpeakersWordsWhenTheModelFails() async {
        struct Broken: Error {}
        let pipeline = DictationPipeline(settings: DictationSettings(), refiner: FakeRefiner { _ in throw Broken() })
        let result = await pipeline.process("um we ship on friday", style: .natural)
        #expect(result.text == "We ship on friday")
        #expect(!result.usedModel)
        #expect(result.note != nil)
    }

    @Test func givesUpOnAModelThatNeverAnswers() async {
        let stuck = FakeRefiner { _ in
            // Ignores cancellation, like a wedged model.
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 60) { continuation.resume() }
            }
            return "late"
        }
        let pipeline = DictationPipeline(settings: DictationSettings(), refiner: stuck, timeout: .milliseconds(100))
        let start = ContinuousClock.now
        let result = await pipeline.process("we ship on friday", style: .natural)
        // Far short of the model's 60 s, with room for a starved CI machine.
        #expect(ContinuousClock.now - start < .seconds(30))
        #expect(result.text == "we ship on friday")
    }

    @Test func spokenLineBreaksSurviveCleanup() async {
        let pipeline = DictationPipeline(settings: DictationSettings(), refiner: FakeRefiner { $0 })
        let result = await pipeline.process("The first point here. New line. The second point here.", style: .natural)
        #expect(result.text == "The first point here.\nThe second point here.")
    }

    @Test func verbatimAndOffLeaveWordsAlone() async {
        let refiner = FakeRefiner { _ in "changed" }
        var settings = DictationSettings()
        let verbatim = await DictationPipeline(settings: settings, refiner: refiner).process("um keep this exactly", style: .verbatim)
        #expect(verbatim.text == "um keep this exactly")
        settings.cleanup = .off
        let off = await DictationPipeline(settings: settings, refiner: refiner).process("um keep this exactly", style: .natural)
        #expect(off.text == "um keep this exactly")
    }
}

struct DictationSpeedTests {
    @Test func cleanSentencesSkipTheModel() {
        #expect(CleanupNeed.canSkipModel("Can you send me the report?", style: .natural))
        #expect(CleanupNeed.canSkipModel("I'd like to ship it on Friday.", style: .message))
        for needsWork in [
            "Meet on Tuesday. No wait, Wednesday.", "Um, we should ship it.", "We need the the report.",
            "First buy milk, second call mom.", "can you send me the report", "It was, like, huge.",
            "Yeah, over here, I need you to convey this more properly.", "Yeah we should ship it on Friday.",
            "It is basically done.",
        ] {
            #expect(!CleanupNeed.canSkipModel(needsWork, style: .natural), "\(needsWork)")
        }
        #expect(!CleanupNeed.canSkipModel("Can you send me the report?", style: .email))
        #expect(!CleanupNeed.canSkipModel(String(repeating: "word ", count: 40) + "end.", style: .natural))
    }

    @Test func typingIsUsedWherePastingIsBlocked() {
        #expect(InsertionMethod.automatic.shouldType(windowTitle: "Monkeytype | A minimalistic typing test"))
        #expect(!InsertionMethod.automatic.shouldType(windowTitle: "Inbox - Gmail"))
        #expect(!InsertionMethod.paste.shouldType(windowTitle: "Monkeytype"))
        #expect(InsertionMethod.type.shouldType(windowTitle: nil))
    }

    @MainActor
    @Test func theWaveformReactsInTheMiddleFirst() {
        var levels = [Float](repeating: 0, count: 14)
        levels[13] = 1
        let shown = DictationHUDView.centred(levels)
        #expect(shown[6] > 0.9 && shown[7] > 0.9)
        #expect(shown[0] == 0 && shown[13] == 0)
    }
}

struct ChainRefinerTests {
    private struct Stub: TextRefiner {
        var reply: @Sendable (String) throws -> String
        func prewarm(instructions: String, style: DictationStyle) async {}
        func refine(_ text: String, instructions: String, style: DictationStyle) async throws -> String { try reply(text) }
        func edit(selection: String, instruction: String) async throws -> String { "edited" }
    }
    private struct Broken: Error {}
    private let raw = "um we should ship the report on friday"

    private func run(_ first: @escaping @Sendable (String) throws -> String, _ second: @escaping @Sendable (String) throws -> String) async throws -> String {
        try await ChainRefiner(first: Stub(reply: first), second: Stub(reply: second)).refine(raw, instructions: "", style: .natural)
    }

    @Test func theSecondPassStartsFromTheFirst() async throws {
        let out = try await run({ _ in "We should ship the report on Friday." }, { $0 + " Thanks." })
        #expect(out == "We should ship the report on Friday. Thanks.")
    }

    @Test func eitherPassFailingKeepsTheOther() async throws {
        let first = try await run({ _ in "We should ship the report on Friday." }, { _ in throw Broken() })
        #expect(first == "We should ship the report on Friday.")
        let second = try await run({ _ in throw Broken() }, { _ in "We should ship the report on Friday." })
        #expect(second == "We should ship the report on Friday.")
    }

    @Test func aSecondPassThatAnswersIsDiscarded() async throws {
        let out = try await run({ _ in "We should ship the report on Friday." }, { _ in "Sure, here is a plan." })
        #expect(out == "We should ship the report on Friday.")
    }
}

struct StopPhraseAndFileTests {
    @Test func theStopPhraseMatchesWholeWordsAtTheEnd() {
        #expect(StopPhrase.ends("We ship Friday. Stop dictation.", with: "stop dictation"))
        #expect(!StopPhrase.ends("it stops dictation", with: "stop dictation"))
        #expect(!StopPhrase.ends("stop dictation is the phrase", with: "stop dictation"))
        #expect(StopPhrase.removing("stop dictation", from: "We ship Friday. Stop dictation.") == "We ship Friday.")
        #expect(StopPhrase.removing("over and out", from: "Send it, over and out") == "Send it")
        #expect(StopPhrase.removing("stop dictation", from: "Stop dictation.") == "")
        #expect(!StopPhrase.ends("anything", with: "  "))
    }

    @Test func vocabularyRoundTripsThroughCSV() {
        let entries = [
            VocabularyEntry(term: "Kubernetes", soundsLike: ["cooper netties", "kuber netties"]),
            VocabularyEntry(term: "Smith, \"JJ\""),
            VocabularyEntry(term: "=SUM(A1)"),
        ]
        let csv = VocabularyCSV.export(entries)
        #expect(csv.contains("'=SUM"), "no formula runs when opened in a spreadsheet")
        let back = VocabularyCSV.entries(from: csv)
        #expect(back.map(\.term) == entries.map(\.term))
        #expect(back[0].soundsLike == ["cooper netties", "kuber netties"])
        #expect(VocabularyCSV.entries(from: "FluidAudio\r\nAravinth,aravint,are vint\n\n").map(\.soundsLike) == [[], ["aravint", "are vint"]])
    }

    @Test func screenTermsAreNamesAndJargon() {
        let ordinary: Set<String> = ["please", "review", "the", "report", "with", "today", "meeting"]
        let found = ScreenWords.terms(in: "Please review the report with Aravinth. FluidAudio, API, user_id. Settings Today Meeting Aravinth") { ordinary.contains($0) }
        #expect(found.first == "Aravinth")
        #expect(Set(found) == ["Aravinth", "FluidAudio", "API", "user_id"])
        #expect(ScreenWords.correct("ask aravinth and Aravanth about the report", using: ["Aravinth"]) { ordinary.contains($0) }
            == "ask Aravinth and Aravinth about the report")
    }

    @MainActor
    @Test func theIndicatorStaysOnScreenBesideThePointer() {
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 100, height: 34)
        #expect(DictationHUD.beside(CGPoint(x: 500, y: 400), size: size, in: frame) == CGPoint(x: 450, y: 344))
        #expect(DictationHUD.beside(CGPoint(x: 995, y: 10), size: size, in: frame) == CGPoint(x: 896, y: 32))
    }
}

struct SpokenSymbolTests {
    @Test(arguments: [
        ("hashtag release", "#release"),
        ("Note colon bring snacks.", "Note: bring snacks."),
        ("my underscore variable", "my_variable"),
        ("src forward slash main", "src/main"),
        ("C colon backslash users", "C:\\users"),
        ("Open https colon slash slash github dot com slash aravinth.", "Open https://github.com/aravinth."),
        ("https colon forward slash forward slash example dot com", "https://example.com"),
        ("h t t p s colon slash slash example dot com.", "https://example.com"),
        ("Go to www dot example dot com today", "Go to www.example.com today"),
        ("Email nick at sign example dot com", "Email nick@example.com"),
        ("Rename it to notes dot md.", "Rename it to notes.md."),
    ])
    func converts(spoken: String, written: String) {
        #expect(SpokenSymbols.apply(spoken) == written)
    }

    @Test(arguments: ["The commas are fine", "Connect the dot to the line", "Hashtags are popular", "We had a long day."])
    func leavesOrdinaryWords(text: String) {
        #expect(SpokenSymbols.apply(text) == text)
    }

    @Test func quotesAndLineBreaks() {
        #expect(TextRules.applySpokenCommands("He said open quote ship it close quote today") == "He said \"ship it\" today")
        #expect(TextRules.applySpokenCommands("Give me a quote tomorrow") == "Give me a quote tomorrow")
    }

    @Test func addressesKeepTheirCaseAndSkipTheModel() async {
        struct Mangle: TextRefiner {
            func prewarm(instructions: String, style: DictationStyle) async {}
            func refine(_ text: String, instructions: String, style: DictationStyle) async throws -> String { "mangled" }
            func edit(selection: String, instruction: String) async throws -> String { "" }
        }
        let pipeline = DictationPipeline(settings: DictationSettings(), refiner: Mangle())
        let result = await pipeline.process("please open https colon slash slash example dot com slash docs", style: .natural)
        #expect(result.text == "please open https://example.com/docs")
    }

    @Test func aModelThatDropsASymbolIsIgnored() async {
        struct Drops: TextRefiner {
            func prewarm(instructions: String, style: DictationStyle) async {}
            func refine(_ text: String, instructions: String, style: DictationStyle) async throws -> String { "Please tag the release today." }
            func edit(selection: String, instruction: String) async throws -> String { "" }
        }
        let result = await DictationPipeline(settings: DictationSettings(), refiner: Drops()).process("please tag hashtag release today", style: .natural)
        #expect(result.text.contains("#release"))
    }
}

struct CompatibleAPITests {
    @Test func onlyHTTPSOrLoopback() throws {
        _ = try CompatibleAPI.endpoint(CloudEndpoint(baseURL: "https://api.example.com/v1", model: "m"), path: "x")
        _ = try CompatibleAPI.endpoint(CloudEndpoint(baseURL: "http://localhost:11434/v1", model: "m"), path: "x")
        for bad in ["http://api.example.com/v1", "https://user:pw@example.com", "ftp://x", ""] {
            #expect(throws: DictationError.self) {
                try CompatibleAPI.endpoint(CloudEndpoint(baseURL: bad, model: "m"), path: "x")
            }
        }
    }

    @Test func onlyLoopbackChatGetsExtraTimeToLoadTheModel() throws {
        var settings = DictationSettings()
        settings.cleanup = .cloud
        for (address, local) in [
            ("http://localhost:11434/v1", true), ("http://127.0.0.1:1234/v1", true),
            ("https://[::1]:8080/v1", true), ("https://localhost.example.com/v1", false),
        ] {
            let endpoint = CloudEndpoint(baseURL: address, model: "m")
            settings.cloudCleanup = endpoint
            let chat = try CompatibleAPI.chatRequest(endpoint, key: "", system: "", examples: [], user: "hello")
            let speech = try CompatibleAPI.transcriptionRequest(endpoint, key: "", samples: [], language: "", vocabulary: [])
            #expect(settings.interactiveTimeout(for: "hello there again", style: .natural) == (local ? nil : .seconds(3)))
            #expect(local ? chat.timeoutInterval > 120 : chat.timeoutInterval == 60)
            #expect(speech.timeoutInterval == 60)
        }
    }

    @Test func transcriptionRequestCarriesAWAVAndShortLanguageCode() throws {
        let request = try CompatibleAPI.transcriptionRequest(
            CloudEndpoint(baseURL: "https://api.example.com/v1", model: "whisper"),
            key: "k", samples: [0, 0.5], language: "en-IN", vocabulary: ["FluidAudio"]
        )
        #expect(request.url?.absoluteString == "https://api.example.com/v1/audio/transcriptions")
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("name=\"language\"\r\n\r\nen\r\n"))
        #expect(body.contains("FluidAudio"))
        #expect(CompatibleAPI.wav([0, 0.5]).count == 48)
    }

    @Test func truncatedChatAnswersAreRefused() throws {
        let truncated = Data(#"{"choices":[{"message":{"content":"half"},"finish_reason":"length"}]}"#.utf8)
        #expect(throws: DictationError.self) { try CompatibleAPI.decodeChat(truncated) }
    }
}

struct DictationHistoryTests {
    @Test func storesSearchesPrunesAndCounts() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = try DictationHistory(directory: directory)
        let old = Date().addingTimeInterval(-100 * 86_400)
        try history.add(DictationEntry(createdAt: old, raw: "old", text: "old note", styleName: "Natural", audioSeconds: 1, processingSeconds: 1))
        try history.add(DictationEntry(createdAt: old, raw: "keep", text: "keep me", styleName: "Natural", audioSeconds: 1, processingSeconds: 1, starred: true))
        try history.add(DictationEntry(raw: "new", text: "100% sure about this", appName: "Slack", styleName: "Natural", audioSeconds: 2, processingSeconds: 1))
        #expect(try history.entries(matching: "100%").count == 1)
        #expect(try history.entries(matching: "slack").count == 1)
        try history.prune(days: 30)
        #expect(try history.entries().map(\.text) == ["100% sure about this", "keep me"])
        // Totals keep counting text that has since been pruned.
        #expect(try history.stats().words == 8)
        try history.deleteAll()
        #expect(try history.entries().isEmpty)
    }
}

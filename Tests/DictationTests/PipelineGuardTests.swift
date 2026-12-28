import Testing
@testable import Dictation

@Suite struct PipelineGuardTests {
    @Test func aDroppedOrAddedNotIsRefused() {
        #expect(CleanupGuard.rejection(raw: "do not send the report today", cleaned: "Do send the report today.") != nil)
        #expect(CleanupGuard.rejection(raw: "we can ship it on friday", cleaned: "We can't ship it on Friday.") != nil)
        #expect(CleanupGuard.rejection(raw: "do not send the report today", cleaned: "Don't send the report today.") == nil)
        #expect(CleanupGuard.rejection(raw: "no no I never said that", cleaned: "No, I never said that.") == nil)
    }

    @Test func aChangedNumberIsRefused() {
        #expect(CleanupGuard.rejection(raw: "please order 15 chairs for the room", cleaned: "Please order 50 chairs for the room.") != nil)
        #expect(CleanupGuard.rejection(raw: "please order 15 chairs for the room", cleaned: "Please order chairs for the room.") != nil)
        #expect(CleanupGuard.rejection(raw: "the budget is 1500 for 3 people", cleaned: "The budget is $1,500 for three people.") == nil)
        #expect(CleanupGuard.rejection(raw: "meet me at 5 near the station", cleaned: "Meet me at 5:00 near the station.") == nil)
    }

    @Test func takingSomethingBackStillWorks() {
        #expect(CleanupGuard.rejection(raw: "meet at 5 actually 6 near the station", cleaned: "Meet at 6 near the station.") == nil)
        #expect(CleanupGuard.rejection(raw: "it is not ready, no, it is ready now", cleaned: "It is ready now.") == nil)
    }

    @Test func anUnspokenDictionaryEntryAtTheEndIsRefused() {
        #expect(CleanupGuard.rejection(
            raw: "please send the report tomorrow", cleaned: "Please send the report tomorrow. Nachiketh",
            vocabulary: ["Nachiketh"]) != nil)
        #expect(CleanupGuard.rejection(
            raw: "please ask Nachiketh", cleaned: "Please ask Nachiketh.",
            vocabulary: ["Nachiketh"]) == nil)
    }

    @Test func browserDomainsMatchOnLabelBoundaries() {
        var settings = DictationSettings()
        settings.appRules = [AppRule(kind: .website, match: "example.org", label: "Example", styleID: "formal")]
        #expect(StyleResolver.style(bundleID: "com.google.Chrome", windowTitle: nil,
            websiteHost: "docs.example.org", settings: settings).id == "formal")
        #expect(StyleResolver.style(bundleID: "com.google.Chrome", windowTitle: "example.org",
            websiteHost: "otherexample.org", settings: settings).id == settings.defaultStyleID)
    }

    private func tone(_ level: Float, seconds: Double) -> [Float] {
        (0..<Int(seconds * 16_000)).map { $0 % 2 == 0 ? level : -level }
    }

    @MainActor @Test func aPauseIsFoundInANoisyRoom() {
        let speech = tone(0.2, seconds: 6)
        #expect(LiveTranscription.isPause(tone(0.015, seconds: 0.5), after: speech))
        #expect(LiveTranscription.isPause(tone(0, seconds: 0.5), after: speech))
        #expect(!LiveTranscription.isPause(tone(0.2, seconds: 0.5), after: speech))
        // One soft word among silence is not a pause.
        #expect(!LiveTranscription.isPause(tone(0, seconds: 0.4) + tone(0.08, seconds: 0.1), after: speech))
    }

    @MainActor @Test func softSpeechIsNotMistakenForQuiet() {
        #expect(!LiveTranscription.isPause(tone(0.04, seconds: 0.5), after: tone(0.5, seconds: 6)))
    }
}

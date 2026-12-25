import CoreAudio
import Foundation
import Testing
@testable import Dictation

private let ordinary: Set<String> = [
    "we", "use", "on", "the", "server", "meet", "tomorrow", "send", "it", "to", "cat", "dog", "please", "i", "love",
    "cooper", "netties", "mike", "mic", "nice", "report", "and", "a", "with", "fluid", "audio", "thanks", "see", "you",
]

private func corrections(_ inserted: String, _ edited: String) -> [Correction] {
    CorrectionLearner.corrections(inserted: inserted, edited: edited) { ordinary.contains($0.lowercased()) }
}

struct CorrectionLearnerTests {
    @Test func learnsAMisheardName() {
        #expect(corrections("Send it to aravint tomorrow.", "Send it to Aravinth tomorrow.")
            == [Correction(heard: "aravint", corrected: "Aravinth")])
    }

    @Test func learnsTwoWordsBecomingOneTermInsideALargerDocument() {
        let found = corrections("We use cooper netties on the server.", "Notes from Monday\n\nWe use Kubernetes on the server. More below.")
        #expect(found == [Correction(heard: "cooper netties", corrected: "Kubernetes")])
    }

    @Test func learnsAMergedTermTheSpellingCheckerKnows() {
        let found = CorrectionLearner.corrections(inserted: "Please check cooper netties today.", edited: "Please check Kubernetes today.") { _ in true }
        #expect(found == [Correction(heard: "cooper netties", corrected: "Kubernetes")])
    }

    @Test func learnsCapitalsInsideAWord() {
        #expect(corrections("We love fluidaudio.", "We love FluidAudio.") == [Correction(heard: "fluidaudio", corrected: "FluidAudio")])
    }

    @Test func learnsAChangeToTheFirstOrLastWord() {
        #expect(corrections("aravint sent it.", "Aravinth sent it.").first?.corrected == "Aravinth")
        #expect(corrections("Send it to aravint.", "Send it to Aravinth.").first?.corrected == "Aravinth")
    }

    @Test func ignoresRewordingAndUnrelatedText() {
        #expect(corrections("Please send the report tomorrow.", "Please send the dog tomorrow.").isEmpty)
        #expect(corrections("Please send the report tomorrow.", "Something else entirely was typed here").isEmpty)
        #expect(corrections("meet tomorrow", "Meet tomorrow").isEmpty)
        #expect(corrections("Please send the report.", "Please send the report. Thanks, see you Zorblat.").isEmpty)
    }

    @Test func aFixToANameJoinsAtOnceAndCanBeUndone() throws {
        var settings = DictationSettings()
        let fix = Correction(heard: "aravint", corrected: "Aravinth")
        let known: (String) -> Bool = { ordinary.contains($0) }
        let outcome = settings.learn([fix], isOrdinaryWord: known)
        #expect(settings.dictionary.first?.soundsLike == ["aravint"])
        let change = try #require(outcome.added.first)
        settings.undo(change)
        #expect(settings.dictionary.isEmpty)
        #expect(settings.learn([fix], isOrdinaryWord: known).added.isEmpty, "undone means not relearned")
        settings.add(change.correction)
        #expect(settings.dictionary.first?.term == "Aravinth")
    }

    @Test func undoKeepsAWordThatWasAlreadyThere() {
        var settings = DictationSettings()
        settings.addToDictionary("Aravinth")
        let outcome = settings.learn([Correction(heard: "aravint", corrected: "Aravinth")]) { ordinary.contains($0) }
        settings.undo(outcome.added[0])
        #expect(settings.dictionary.map(\.term) == ["Aravinth"])
        #expect(settings.dictionary[0].soundsLike.isEmpty)
    }

    @Test func anOrdinaryWordIsOnlySuggestedAndDismissalSticks() {
        var settings = DictationSettings()
        let fix = Correction(heard: "mike", corrected: "Mik")
        let known: (String) -> Bool = { ordinary.contains($0) }
        settings.learn([fix], isOrdinaryWord: known)
        #expect(settings.dictionary.isEmpty && settings.suggestions.count == 1)
        settings.dismiss(CorrectionLearner.key(fix))
        settings.learn([fix], isOrdinaryWord: known)
        #expect(settings.suggestions.isEmpty)
    }
}

struct MicrophoneSelectionTests {
    private let built = Microphone(id: "built", name: "MacBook", kind: .builtIn)
    private let teams = Microphone(id: "teams", name: "Teams", kind: .virtual)
    private let phone = Microphone(id: "phone", name: "iPhone", kind: .continuity)
    private let usb = Microphone(id: "usb", name: "USB", kind: .usb)
    private let pods = Microphone(id: "pods", name: "AirPods", kind: .bluetooth)

    private func resolve(_ choice: String, _ devices: [Microphone], system: String, order: [String] = []) -> String? {
        MicrophoneSelection.resolve(choice, in: MicrophoneSnapshot(devices: devices, systemDefault: system, connectionOrder: order))?.id
    }

    @Test func automaticTakesTheNewestRealMicrophone() {
        let all = [built, teams, usb, pods]
        #expect(resolve("auto", all, system: "built", order: ["built", "teams", "usb", "pods"]) == "pods")
        #expect(resolve("auto", all, system: "built", order: ["built", "teams", "pods", "usb"]) == "usb")
    }

    @Test func automaticNeverPicksAVirtualDeviceOrAPhoneByItself() {
        #expect(resolve("auto", [built, teams, phone], system: "teams") == "built")
        #expect(resolve("auto", [built, phone], system: "built") == "built")
    }

    @Test func explicitChoicesAndFallbacks() {
        #expect(resolve("", [built, pods], system: "built") == "built")
        #expect(resolve("teams", [built, teams, pods], system: "built") == "teams")
        #expect(resolve("gone", [built, pods], system: "built") == "pods")
    }

    @Test func nextCyclesRealDevicesThenAutomatic() {
        let snapshot = MicrophoneSnapshot(devices: [built, teams, pods], systemDefault: "built", connectionOrder: ["built", "pods"])
        #expect(MicrophoneSelection.next(after: "auto", in: snapshot) == "built")
        #expect(MicrophoneSelection.next(after: "built", in: snapshot) == "pods")
        #expect(MicrophoneSelection.next(after: "pods", in: snapshot) == "auto")
    }
}

struct ResamplerTests {
    /// Feeds a 440 Hz tone in device-sized buffers and counts what comes out.
    @Test(arguments: [(48_000.0, 1), (48_000.0, 2), (24_000.0, 1), (44_100.0, 2)])
    func turnsDeviceBuffersInto16kMono(rate: Double, channels: Int) throws {
        let resampler = try Resampler(sampleRate: rate)
        var output: [Float] = []
        let size = 512
        for chunk in 0..<Int(rate) / size {
            var data = [Float](repeating: 0, count: size * channels)
            for frame in 0..<size {
                let value = Float(sin(2 * Double.pi * 440 * Double(chunk * size + frame) / rate)) * 0.5
                for channel in 0..<channels { data[frame * channels + channel] = value }
            }
            data.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
                )
                output += resampler.convert(&list) ?? []
            }
        }
        let expected = Double(Int(rate) / size * size) / rate * 16_000
        #expect(abs(Double(output.count) - expected) < 200)
        let crossings = zip(output, output.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        #expect(abs(Double(crossings) / (Double(output.count) / 16_000) - 440) < 8)
        #expect(abs((output.max() ?? 0) - 0.5) < 0.05)
    }
}

struct AudioModelHelperTests {
    @Test func silenceEndsAreTrimmedWithRoomToSpare() {
        let samples = [Float](repeating: 1, count: 16_000 * 4)
        #expect(SileroDetector.trimmed(samples, to: []) == .silence)
        guard case .speech(let kept) = SileroDetector.trimmed(samples, to: [(1.0, 1.5), (2.0, 2.5)]) else {
            Issue.record("expected speech")
            return
        }
        #expect(kept.count == 32_000)
    }

    @Test func gentleNoiseRemovalKeepsHalfTheOriginal() {
        #expect(LocalNoiseRemover.blend([1, 1], [0, 0], strength: 0.5) == [0.5, 0.5])
        #expect(LocalNoiseRemover.blend([1], [0], strength: 9) == [0])
    }

    @Test func s1ControlLinesUseOnlyTrainedValues() {
        #expect(S1Mini.controlLine(for: .natural) == "[Styling: semi-formal] [Structure: prose] [Context: general]")
        #expect(S1Mini.controlLine(for: .email) == "[Styling: semi-formal] [Structure: prose] [Context: email]")
        #expect(S1Mini.controlLine(for: .notes) == "[Styling: semi-formal] [Structure: lists] [Context: general]")
        #expect(S1Mini.controlLine(for: .veryCasual) == "[Styling: casual] [Structure: prose] [Context: general]")
        #expect(S1Mini.prompt("hi", style: .natural).hasSuffix("<think>\n\n</think>\n\n"))
    }
}

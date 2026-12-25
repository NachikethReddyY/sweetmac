import Foundation
import Testing
@testable import Dictation

private final class PacedRecorder: AudioRecording {
    var audio: [Float] = []
    var level: Float { 0 }
    var seconds: Double { Double(audio.count) / 16_000 }
    func samples(in range: Range<Int>) -> [Float]? { Array(audio[range]) }
    func start(microphoneID: String) throws {}
    func stop() -> [Float] { audio }
}

private actor SegmentEngine: DictationEngine {
    var lengths = [Int]()
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {}
    func unload() async {}
    func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String {
        lengths.append(samples.count)
        return lengths.count == 1 ? "First." : "Second."
    }
}

private actor BufferEngine: StreamingSpeechEngine {
    var received: [Float] = []
    var fail = false
    func failStream() { fail = true }
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {}
    func unload() async {}
    func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String { "Whole recording" }
    func transcribe(_ chunks: AsyncStream<[Float]>, vocabulary: [String]) async throws -> String {
        for await chunk in chunks { received += chunk }
        if fail { throw DictationError("Streaming interrupted") }
        return "Streamed recording"
    }
}

@MainActor
struct LiveTranscriptionTests {
    @Test(arguments: [true, false])
    func continuousStreamFlushesTheLastBufferAndRecoversIfInterrupted(fails: Bool) async throws {
        let engine = BufferEngine()
        if fails { await engine.failStream() }
        var settings = DictationSettings()
        settings.engine = .apple
        let recognition = SpeechRecognition(engine: engine, detector: nil, denoiser: nil, settings: settings)
        let stream = try #require(LiveTranscription(recognition))
        let recorder = PacedRecorder()
        for value: Float in [0.1, 0.2, 0.3, 0.4] {
            recorder.audio += Array(repeating: value, count: 4_000)
            stream.poll(recorder)
        }
        recorder.audio += [0.5, 0.6]
        let progress = stream.finish(recorder.audio)
        let result = try await recognition.finish(recorder.audio, progress: progress, hints: [], checkSpeech: true)
        #expect(result == (fails ? "Whole recording" : "Streamed recording"))
        let received = await engine.received
        #expect(received.elementsEqual(SpeechAudio.padded(recorder.audio)))
    }

    @Test func pausesCommitOnlyCompletedAudioAndFinishTranscribesTheTail() async throws {
        let recorder = PacedRecorder()
        let engine = SegmentEngine()
        let recognition = SpeechRecognition(engine: engine, detector: nil, denoiser: nil, settings: .init())
        let stream = try #require(LiveTranscription(recognition))
        recorder.audio = Array(repeating: 0.1, count: 96_000)
        stream.poll(recorder)
        #expect(!stream.isBusy)
        recorder.audio += Array(repeating: 0, count: 8_000)
        stream.poll(recorder)
        while stream.isBusy { await Task.yield() }
        #expect(stream.prefix.end == 100_000)
        recorder.audio += Array(repeating: 0.1, count: 16_000)
        let text = try await recognition.finish(recorder.audio, progress: stream.finish(recorder.audio), hints: [], checkSpeech: true)
        #expect(text == "First. Second.")
        #expect(await engine.lengths == [100_000, 20_000])
    }

    @Test func incompatibleOptionsAlwaysUseWholeRecordings() {
        var options = DictationSettings()
        func available() -> Bool {
            SpeechRecognition(engine: SegmentEngine(), detector: nil, denoiser: nil, settings: options).canStream
        }
        options.engine = .cloud
        #expect(!available())
        options.engine = .apple
        #expect(available())
        options.wordsOnScreen = true
        #expect(!available())
        options.wordsOnScreen = false
        options.noiseRemoval = .gentle
        #expect(!available())
        options.noiseRemoval = .off
        options.transcribeWhileRecording = false
        #expect(!available())
    }

    @Test func emptyTailFallbackRechecksTheFullTake() async throws {
        let engine = SegmentEngine()
        let recognition = SpeechRecognition(engine: engine, detector: nil, denoiser: nil, settings: .init())
        let prefix = TranscriptPrefix(end: 16_000, text: "Previous.")
        let audio = [Float](repeating: 0.1, count: 17_000)
        _ = try await recognition.finish(audio, progress: .segments(prefix), hints: [], checkSpeech: true)
        #expect(await engine.lengths == [17_000])
    }

    /// Opt-in real-time replay. Uses synthetic input, never opens the microphone or pastes text.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SWEETMAC_LIVE_BENCH"] == "1"))
    func pacedLocalBenchmark() async throws {
        try #require(ParakeetEngine.isDownloaded(.parakeetV3))
        try await replay(engine: ParakeetEngine(kind: .parakeetV3), kind: .parakeetV3)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SWEETMAC_APPLE_BENCH"] == "1"))
    func pacedAppleBenchmark() async throws {
        guard #available(macOS 26.0, *) else { return }
        try await replay(engine: AppleSpeechEngine(language: "en-US"), kind: .apple)
    }

    private func replay(engine: any DictationEngine, kind: SpeechEngineKind) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let voice = Process()
        voice.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        voice.arguments = ["-o", url.path, "-r", "145",
            "Please bring the quarterly report to the meeting on Wednesday. We will discuss the updated schedule after lunch."]
        try voice.run()
        voice.waitUntilExit()
        try #require(voice.terminationStatus == 0)
        let line = try AudioConvert.readFile(url)
        let pause = [Float](repeating: 0, count: 19_200)
        let audio = line + pause + line + pause + line
        var settings = DictationSettings()
        settings.engine = kind
        try await engine.prepare { _ in }
        let detector = SileroDetector()
        await detector.prepare()
        let recognition = SpeechRecognition(engine: engine, detector: detector, denoiser: nil, settings: settings)
        let stream = try #require(LiveTranscription(recognition))
        let recorder = PacedRecorder()
        _ = try await recognition.recognize(line)
        let start = ContinuousClock.now
        for i in stride(from: 0, to: audio.count, by: 3_200) {
            let end = min(i + 3_200, audio.count)
            try await Task.sleep(until: start + .seconds(Double(end) / 16_000), clock: .continuous)
            recorder.audio += audio[i..<end]
            stream.poll(recorder)
        }
        let progress = stream.finish(audio)
        try #require(progress != nil)
        let release = ContinuousClock.now
        let text = try await recognition.finish(audio, progress: progress, hints: [], checkSpeech: true)
        let live = ContinuousClock.now - release
        let baseline = ContinuousClock.now
        let full = try await recognition.recognize(audio)
        print("BENCH \(kind) seconds=\(recorder.seconds) tail=\(live) whole=\(ContinuousClock.now - baseline)")
        // Compare recognition with the same engine on the complete recording.
        // Apple sometimes hears "quarterly record" in both modes.
        func words(_ value: String) -> [Substring] { value.lowercased().split { !$0.isLetter } }
        #expect(words(text) == words(full))
        for transcript in [text, full] {
            for word in ["quarterly", "Wednesday", "lunch"] {
                #expect(transcript.lowercased().components(separatedBy: word.lowercased()).count == 4)
            }
        }
        await engine.unload()
    }
}

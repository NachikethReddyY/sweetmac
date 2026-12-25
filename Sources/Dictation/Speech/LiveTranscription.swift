import Foundation

protocol StreamingSpeechEngine: DictationEngine {
    func transcribe(_ chunks: AsyncStream<[Float]>, vocabulary: [String]) async throws -> String
}

enum RecordingProgress: Sendable {
    case segments(TranscriptPrefix)
    case stream(Task<String, Error>)
}

/// One recognition configuration for a recording. Cloud audio always goes through
/// the whole-recording path, as do retries and requests for noise removal.
struct SpeechRecognition: Sendable {
    let engine: any DictationEngine
    let detector: (any SpeechDetecting)?
    let denoiser: (any NoiseRemoving)?
    let settings: DictationSettings

    var canStream: Bool {
        settings.transcribeWhileRecording && settings.engine != .cloud
            && settings.noiseRemoval == .off && !settings.wordsOnScreen
    }

    func recognize(_ samples: [Float], hints: [String] = [], checkSpeech: Bool = true) async throws -> String {
        var audio = samples
        if checkSpeech, settings.noiseRemoval != .off, let denoiser,
           let cleaned = await denoiser.clean(samples, strength: settings.noiseRemoval.strength) {
            audio = cleaned
        }
        if checkSpeech, settings.voiceDetection, settings.engine != .apple, let detector {
            switch await detector.check(audio) {
            case .silence: return ""
            case .speech(let trimmed): audio = trimmed
            case .unavailable: break
            }
        }
        try Task.checkCancellation()
        return try await engine.transcribe(audio, vocabulary: settings.dictionary.map(\.term) + hints)
    }

    /// A failed or empty tail must not silently discard the end of a sentence.
    func finish(_ samples: [Float], progress: RecordingProgress?, hints: [String], checkSpeech: Bool) async throws -> String {
        if case .stream(let result) = progress {
            defer { result.cancel() }
            if let text = try? await DictationPipeline.withDeadline(.now + .seconds(3), { try await result.value }),
               !text.isEmpty { return text }
        }
        if case .segments(let prefix) = progress, canStream, checkSpeech,
           prefix.end <= samples.count, !prefix.text.isEmpty {
            let tail = Array(samples.dropFirst(prefix.end))
            if tail.allSatisfy({ abs($0) <= 0.0001 }) { return prefix.text }
            if SpeechAudio.canTranscribe(tail),
               let rest = try? await recognize(tail), !rest.isEmpty {
                return prefix.text + " " + rest
            }
        }
        try Task.checkCancellation()
        return try await recognize(samples, hints: hints, checkSpeech: checkSpeech)
    }
}

struct TranscriptPrefix: Sendable {
    var end = 0
    var text = ""
}

/// Feed continuous engines as buffers arrive. For offline Parakeet, split only
/// in a quiet gap. Never insert partial text into another app.
@MainActor
final class LiveTranscription {
    nonisolated private static let rate = SpeechAudio.sampleRate
    private let recognition: SpeechRecognition
    private var nextCheck = 6 * rate
    private var pending: Task<Void, Never>?
    private var input: AsyncStream<[Float]>.Continuation?
    private var streaming: Task<String, Error>?
    private var sent = 0
    private(set) var prefix = TranscriptPrefix()
    var isBusy: Bool { pending != nil }

    init?(_ recognition: SpeechRecognition) {
        guard recognition.canStream else { return nil }
        self.recognition = recognition
    }

    func poll(_ recorder: any AudioRecording) {
        guard pending == nil else { return }
        let end = Int(recorder.seconds * Double(Self.rate))
        if let engine = recognition.engine as? any StreamingSpeechEngine {
            guard end - sent >= Self.rate / 5, let audio = recorder.samples(in: sent..<end) else { return }
            if input == nil {
                let (chunks, sink) = AsyncStream<[Float]>.makeStream()
                input = sink
                let vocabulary = recognition.settings.dictionary.map(\.term)
                streaming = Task { try await engine.transcribe(chunks, vocabulary: vocabulary) }
                sink.yield(Array(repeating: 0, count: Self.rate / 4))
            }
            input?.yield(audio)
            sent = end
            return
        }
        guard end >= nextCheck else { return }
        nextCheck = end + Self.rate / 5
        let gap = Self.rate / 2
        guard let pause = recorder.samples(in: (end - gap)..<end),
              let spoken = recorder.samples(in: prefix.end..<(end - gap)),
              Self.isPause(pause, after: spoken) else { return }
        let cut = end - gap / 2
        guard let audio = recorder.samples(in: prefix.end..<cut) else { return }
        nextCheck = end + 6 * Self.rate
        pending = Task { [weak self, recognition] in
            defer { self?.pending = nil }
            guard SpeechAudio.canTranscribe(audio),
                  let text = try? await recognition.recognize(audio),
                  !Task.isCancelled, !text.isEmpty, let self else { return }
            if !self.prefix.text.isEmpty { self.prefix.text += " " }
            self.prefix.text += text
            self.prefix.end = cut
        }
    }

    /// Quiet compared with what was just said, so a fan or a busy room does not hide every
    /// pause. Each tenth of a second must be quiet: one soft word in the gap is still speech.
    nonisolated static func isPause(_ gap: [Float], after speech: [Float]) -> Bool {
        func loudness(_ samples: ArraySlice<Float>) -> Float {
            (samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))).squareRoot()
        }
        // Never so high that soft speech counts as quiet.
        let quiet = min(max(0.005, loudness(speech[...]) * 0.2), 0.03)
        return stride(from: 0, to: gap.count, by: rate / 10).allSatisfy {
            loudness(gap[$0..<min($0 + rate / 10, gap.count)]) < quiet
        }
    }

    /// Flush the last buffer even if the key was released between two polls.
    func finish(_ samples: [Float]) -> RecordingProgress? {
        if let streaming, let input, sent <= samples.count {
            if sent < samples.count { input.yield(Array(samples.dropFirst(sent))) }
            if samples.count < Self.rate { input.yield(Array(repeating: 0, count: Self.rate - samples.count)) }
            input.finish()
            return .stream(streaming)
        }
        cancel()
        return prefix.end > 0 ? .segments(prefix) : nil
    }

    func cancel() {
        pending?.cancel()
        streaming?.cancel()
        input?.finish()
    }
}

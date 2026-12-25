@preconcurrency import AVFoundation
import Foundation
import Speech

/// The speech model that ships with macOS 26 and later. macOS holds and updates
/// the model, so the app carries no weights of its own.
@available(macOS 26.0, *)
public actor AppleSpeechEngine: DictationEngine, StreamingSpeechEngine {
    private let language: String

    public init(language: String) {
        self.language = language
    }

    private func locale() async throws -> Locale {
        let wanted = language.isEmpty ? Locale.current : Locale(identifier: language)
        if let match = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) { return match }
        if language.isEmpty, let english = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US")) {
            return english
        }
        throw DictationError("Apple speech does not support the language \(wanted.identifier). Choose another engine.")
    }

    private func transcriber() async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable else {
            throw DictationError("Apple's speech model is not available on this Mac. Choose another engine.")
        }
        return SpeechTranscriber(locale: try await locale(), preset: .transcription)
    }

    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        let module = try await transcriber()
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            progress(0.1)
            try await request.downloadAndInstall()
        }
        progress(1)
    }

    public func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String {
        let stream = AsyncStream<[Float]> { input in
            input.yield(SpeechAudio.padded(samples))
            input.finish()
        }
        return try await transcribe(stream, vocabulary: vocabulary)
    }

    func transcribe(_ chunks: AsyncStream<[Float]>, vocabulary: [String]) async throws -> String {
        let module = try await transcriber()
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        if !vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = vocabulary
            try await analyzer.setContext(context)
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw DictationError("Apple speech offered no usable audio format.")
        }
        let stream = chunks.map { @Sendable samples in
            try Task.checkCancellation()
            return AnalyzerInput(buffer: try Self.convert(samples, to: format))
        }

        async let text = module.results.reduce(into: "") { partial, result in
            if result.isFinal { partial += String(result.text.characters) }
        }
        do {
            if let last = try await analyzer.analyzeSequence(stream) {
                try Task.checkCancellation()
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    private static func convert(_ samples: [Float], to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        guard let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = input.floatChannelData?[0]
        else { throw DictationError("Could not prepare the recording.") }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
        if source == format { return input }
        return try AudioConvert.convert(input, to: format)
    }

    public func unload() async {}
}

import FluidAudio
import Foundation

/// A speech-to-text model. Audio is 16 kHz mono.
public protocol DictationEngine: Sendable {
    /// Downloads if needed and loads the model. `progress` is 0...1.
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws
    func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String
    /// Releases the model's memory.
    func unload() async
}

public enum SpeechAudio {
    public static let sampleRate = 16_000
    /// Shorter recordings are treated as an accidental press.
    public static let minimumSamples = 4_800

    /// Rejects only recordings that cannot hold speech: too short, invalid, or
    /// digital silence. Quiet speech is left to the recognizer.
    public static func canTranscribe(_ samples: [Float]) -> Bool {
        samples.count >= minimumSamples
            && samples.allSatisfy(\.isFinite)
            && samples.contains { abs($0) > 0.000_1 }
    }

    /// Adds a quarter second of silence in front, which keeps the first sound
    /// from being clipped, and pads very short clips to one second.
    public static func padded(_ samples: [Float]) -> [Float] {
        var result = [Float](repeating: 0, count: sampleRate / 4)
        result += samples
        if result.count < sampleRate * 5 / 4 {
            result += [Float](repeating: 0, count: sampleRate * 5 / 4 - result.count)
        }
        return result
    }
}

/// NVIDIA Parakeet through FluidAudio, on the Neural Engine.
public actor ParakeetEngine: DictationEngine {
    private let version: AsrModelVersion
    private var manager: AsrManager?
    private var loading: Task<AsrManager, Error>?
    /// Bumped by `unload`, so an older load cannot bring the model back.
    private var generation = 0

    public init(kind: SpeechEngineKind) {
        version = kind == .parakeetV2 ? .v2 : .v3
    }

    public nonisolated static func isDownloaded(_ kind: SpeechEngineKind) -> Bool {
        let version: AsrModelVersion = kind == .parakeetV2 ? .v2 : .v3
        return AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: version), version: version)
    }

    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        _ = try await loaded(progress: progress)
    }

    /// Loads once, however many callers ask at the same time.
    private func loaded(progress: @escaping @Sendable (Double) -> Void) async throws -> AsrManager {
        if let manager { return manager }
        if let loading { return try await loading.value }
        let version = version
        let task = Task {
            let models = try await AsrModels.downloadAndLoad(
                version: version,
                progressHandler: { progress($0.fractionCompleted) }
            )
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            return manager
        }
        loading = task
        let started = generation
        defer { if started == generation { loading = nil } }
        let result = try await task.value
        guard started == generation else {
            await result.cleanup()
            throw CancellationError()
        }
        manager = result
        return result
    }

    public func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String {
        let manager = try await loaded(progress: { _ in })
        var state = try TdtDecoderState(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(SpeechAudio.padded(samples), decoderState: &state)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func unload() async {
        generation += 1
        loading?.cancel()
        loading = nil
        await manager?.cleanup()
        manager = nil
    }
}

/// An OpenAI-compatible transcription endpoint.
public struct CloudEngine: DictationEngine {
    private let endpoint: CloudEndpoint
    private let language: String
    private let session = CloudSession()

    public init(endpoint: CloudEndpoint, language: String) {
        self.endpoint = endpoint
        self.language = language
    }

    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        _ = try CompatibleAPI.endpoint(endpoint, path: "audio/transcriptions")
        progress(1)
    }

    public func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String {
        let key = try APIKeychain.read(for: endpoint.baseURL)
        let request = try CompatibleAPI.transcriptionRequest(
            endpoint, key: key, samples: samples, language: language, vocabulary: vocabulary
        )
        return try CompatibleAPI.decodeTranscription(try await session.send(request))
    }

    public func unload() async {}
}

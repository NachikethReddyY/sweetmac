import FluidAudio
import Foundation

/// How much of the noise-removal model's output replaces the recording.
public enum NoiseRemovalLevel: String, Codable, CaseIterable, Sendable, Identifiable {
    case off
    case gentle
    case strong

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: "Off"
        case .gentle: "Gentle"
        case .strong: "Strong"
        }
    }

    public var strength: Float {
        switch self {
        case .off: 0
        case .gentle: 0.5
        case .strong: 1
        }
    }
}

public protocol NoiseRemoving: Sendable {
    func prepare() async
    /// The recording with background noise reduced, or nil when the model is
    /// not ready. `strength` 1 uses only the model's output.
    func clean(_ samples: [Float], strength: Float) async -> [Float]?
}

/// LocalVQE: a small neural model that removes background noise and room echo
/// from speech. Runs on this Mac; about 5 MB, downloaded once.
public actor LocalNoiseRemover: NoiseRemoving {
    private var manager: LocalVqeManager?
    private var loading = false

    public init() {}

    public func prepare() async {
        guard manager == nil, !loading else { return }
        loading = true
        defer { loading = false }
        manager = try? await LocalVqeManager(config: LocalVqeConfig(variant: .v12))
    }

    public func clean(_ samples: [Float], strength: Float) async -> [Float]? {
        guard let manager else {
            Task { await prepare() }
            return nil
        }
        guard let output = try? await manager.process(mic: samples), output.count == samples.count else { return nil }
        return Self.blend(samples, output, strength: strength)
    }

    /// Mixing some of the original back keeps the speech sounds that full
    /// filtering removes, which speech recognition needs.
    static func blend(_ original: [Float], _ filtered: [Float], strength: Float) -> [Float] {
        let amount = max(0, min(1, strength))
        return original.indices.map { original[$0] * (1 - amount) + filtered[$0] * amount }
    }
}

import FluidAudio
import Foundation

public enum SpeechCheck: Equatable, Sendable {
    /// Nobody spoke.
    case silence
    /// The recording with the silence at both ends cut away.
    case speech([Float])
    /// The detector is not ready; use the recording as it is.
    case unavailable
}

public protocol SpeechDetecting: Sendable {
    func prepare() async
    func check(_ samples: [Float]) async -> SpeechCheck
}

/// Silero voice detection through FluidAudio. A few megabytes, and it keeps
/// speech models from inventing words out of silence.
public actor SileroDetector: SpeechDetecting {
    /// Below the library's strict default, so quiet speech still counts.
    private static let threshold: Float = 0.4
    private var manager: VadManager?
    private var loading = false

    public init() {}

    public func prepare() async {
        guard manager == nil, !loading else { return }
        loading = true
        defer { loading = false }
        manager = try? await VadManager(config: VadConfig(defaultThreshold: Self.threshold))
    }

    public func check(_ samples: [Float]) async -> SpeechCheck {
        guard let manager else {
            Task { await prepare() }
            return .unavailable
        }
        // The library asserts that padding stays within the minimum duration,
        // so extra room is added in `trimmed`.
        let config = VadSegmentationConfig(minSpeechDuration: 0.1, speechPadding: 0.1)
        guard let segments = try? await manager.segmentSpeech(samples, config: config) else { return .unavailable }
        return Self.trimmed(samples, to: segments.map { ($0.startTime, $0.endTime) })
    }

    /// Cuts only the silent ends; pauses inside the speech stay.
    static func trimmed(_ samples: [Float], to segments: [(start: Double, end: Double)]) -> SpeechCheck {
        guard let first = segments.first, let last = segments.last else { return .silence }
        let rate = Double(SpeechAudio.sampleRate)
        let from = Int(first.start * rate), to = Int(last.end * rate)
        guard to > from, from < samples.count else { return .silence }
        let room = Int(rate / 4)
        let start = max(0, from - room)
        let end = min(samples.count, to + room)
        return .speech(Array(samples[start..<end]))
    }
}

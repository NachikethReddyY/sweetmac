import Foundation

/// A recording that could not be turned into text, kept so it can be retried.
public struct FailedRecording: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var reason: String
    public var seconds: Double
    public var appBundleID: String?
    public var appName: String?
}

/// Failed recordings on disk, as a WAV file each with a small description.
/// This is the only time audio is written down.
public struct FailedRecordings: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var standard: FailedRecordings {
        FailedRecordings(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sweetmac/Dictation/Failed", isDirectory: true))
    }

    public func audioURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).wav") }
    private func detailURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }

    @discardableResult
    public func save(
        _ samples: [Float], reason: String, appBundleID: String?, appName: String?, now: Date = Date()
    ) throws -> FailedRecording {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let recording = FailedRecording(
            id: UUID(), createdAt: now, reason: reason, seconds: Double(samples.count) / 16_000,
            appBundleID: appBundleID, appName: appName
        )
        try CompatibleAPI.wav(samples).write(to: audioURL(recording.id), options: .atomic)
        try JSONEncoder().encode(recording).write(to: detailURL(recording.id), options: .atomic)
        return recording
    }

    /// Newest first.
    public func all() -> [FailedRecording] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(FailedRecording.self, from: Data(contentsOf: $0)) }
            .filter { FileManager.default.fileExists(atPath: audioURL($0.id).path) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public func samples(_ id: UUID) throws -> [Float] {
        try AudioConvert.readFile(audioURL(id))
    }

    public func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: audioURL(id))
        try? FileManager.default.removeItem(at: detailURL(id))
    }

    public func prune(days: Int, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(max(1, days)) * 86_400)
        for recording in all() where recording.createdAt < cutoff { delete(recording.id) }
    }
}

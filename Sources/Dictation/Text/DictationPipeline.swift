import FluidAudio
import Foundation

/// A cleanup model.
public protocol TextRefiner: Sendable {
    /// Loads the model ahead of the request, so it is ready when speech ends.
    func prewarm(instructions: String, style: DictationStyle) async
    func refine(_ text: String, instructions: String, style: DictationStyle) async throws -> String
    /// Applies a spoken instruction to selected text.
    func edit(selection: String, instruction: String) async throws -> String
}

public struct PipelineResult: Equatable, Sendable {
    public var raw: String
    public var text: String
    public var styleName: String
    public var usedModel: Bool
    /// Why the model's version was not used, when it was meant to be.
    public var note: String?
}

public enum RefinerTimeout: LocalizedError {
    case timedOut
    public var errorDescription: String? { "The cleanup model took too long." }
}

/// Turns a raw transcript into the text to insert. Never loses text: any model
/// failure falls back to the basic-rules version.
public struct DictationPipeline: Sendable {
    public var settings: DictationSettings
    public var refiner: (any TextRefiner)?
    /// An explicit deadline budget, or nil to wait until completion or cancellation.
    public var timeout: Duration?
    /// Spellings that apply to this dictation only.
    public var hints: [String] = []
    /// What is around the cursor. Only sent to models on this Mac.
    public var context: CleanupContext?

    public init(settings: DictationSettings, refiner: (any TextRefiner)?, remoteTimeout: Duration = .seconds(10)) {
        self.init(settings: settings, refiner: refiner, timeout: settings.usesRemoteCleanup ? remoteTimeout : nil)
    }

    /// Explicit override for callers that need a deadline even for a local model.
    public init(settings: DictationSettings, refiner: (any TextRefiner)?, timeout: Duration?) {
        self.settings = settings
        self.refiner = refiner
        self.timeout = timeout
    }

    public func process(_ raw: String, style: DictationStyle, appName: String? = nil) async -> PipelineResult {
        let spoken = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = PipelineResult(raw: spoken, text: "", styleName: style.name, usedModel: false, note: nil)
        guard !spoken.isEmpty else { return result }
        if let expansion = PhraseReplacer.wholeSnippet(spoken, settings.snippets) {
            result.text = expansion
            return result
        }
        if settings.cleanup == .off {
            result.text = PhraseReplacer.applyVocabulary(spoken, settings.dictionary)
            return result
        }

        var text = spoken
        if style.id != DictationStyle.verbatim.id {
            if settings.spokenCommands { text = TextRules.applySpokenCommands(text) }
            if settings.spokenSymbols { text = SpokenSymbols.apply(text) }
            if settings.removeFillers { text = TextRules.removeFillers(text) }
        }

        // Judged on what was heard, so a removed "um" still counts as speech
        // worth a closer look.
        let clean = settings.skipCleanSentences && !settings.neutralVoice
            && CleanupNeed.canSkipModel(spoken, style: style)
        // A model could only damage a web address.
        let isAddress = text.contains("://")
        if let refiner, style.useModel, !clean, !isAddress, settings.cleanup != .rules, CleanupGuard.words(text).count >= 3 {
            let instructions = Self.instructions(settings: settings, style: style, appName: appName, hints: hints, context: context)
            // Lines made by spoken commands are cleaned one at a time, so the
            // model cannot merge them back together.
            var lines = text.components(separatedBy: "\n")
            let deadline = timeout.map { ContinuousClock.now + $0 }
            for index in lines.indices where CleanupGuard.words(lines[index]).count >= 3 {
                var cleaned: [String] = []
                for chunk in TextRules.chunks(lines[index]) {
                    guard !Task.isCancelled else {
                        cleaned.append(chunk)
                        continue
                    }
                    do {
                        let output = try await Self.withDeadline(deadline) {
                            try await refiner.refine(chunk, instructions: instructions, style: style)
                        }
                        let unwrapped = CleanupPrompt.unwrap(output, original: chunk)
                        if let reason = CleanupGuard.rejection(
                            raw: chunk, cleaned: unwrapped, allowRewrite: style.allowRewrite || settings.neutralVoice,
                            vocabulary: settings.dictionary.map(\.term) + hints
                        ) {
                            result.note = reason
                            cleaned.append(chunk)
                        } else if settings.spokenSymbols, SpokenSymbols.lost(from: chunk, in: unwrapped) {
                            result.note = "The model dropped a symbol you said."
                            cleaned.append(chunk)
                        } else {
                            result.usedModel = true
                            cleaned.append(unwrapped)
                        }
                    } catch {
                        if !Task.isCancelled { result.note = error.localizedDescription }
                        cleaned.append(chunk)
                    }
                }
                lines[index] = cleaned.joined(separator: cleaned.contains { $0.contains("\n") } ? "\n" : " ")
            }
            text = lines.joined(separator: "\n")
        }

        if settings.numbersAsDigits {
            text = text.components(separatedBy: "\n")
                .map { $0.isEmpty ? $0 : TextNormalizer.shared.normalizeSentence($0) }
                .joined(separator: "\n")
        }
        text = TextRules.apply(style: style, to: text)
        // Dictionary spellings and snippets go last so no style can undo them.
        text = PhraseReplacer.applyVocabulary(text, settings.dictionary)
        text = PhraseReplacer.applyInlineSnippets(text, settings.snippets)
        result.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    /// The cleanup model's instructions for these settings.
    static func instructions(
        settings: DictationSettings, style: DictationStyle, appName: String?,
        hints: [String] = [], context: CleanupContext? = nil
    ) -> String {
        let onDevice = settings.cleanup == .apple || settings.cleanup == .s1Apple
        return CleanupPrompt.instructions(
            systemPrompt: settings.systemPrompt, style: style,
            vocabulary: settings.dictionary + hints.map { VocabularyEntry(term: $0) }, appName: appName,
            fixMisheard: settings.fixMisheard, neutralVoice: settings.neutralVoice,
            context: onDevice && settings.fixMisheard ? context : nil
        )
    }

    /// Even without a deadline, Skip and Cancel must be able to return while
    /// a model is inside a synchronous load or ignores cancellation.
    static func withDeadline<T: Sendable>(
        _ deadline: ContinuousClock.Instant?,
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        if let deadline, ContinuousClock.now >= deadline { throw RefinerTimeout.timedOut }
        let gate = ResumeOnce<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.install(continuation)
                let task = Task {
                    do { gate.resume(.success(try await work())) }
                    catch { gate.resume(.failure(error)) }
                }
                let timer = deadline.map { deadline in
                    Task {
                        try? await Task.sleep(until: deadline, clock: .continuous)
                        guard !Task.isCancelled else { return }
                        gate.resume(.failure(RefinerTimeout.timedOut))
                    }
                }
                gate.onResume { timer?.cancel(); task.cancel() }
            }
        } onCancel: {
            gate.resume(.failure(CancellationError()))
        }
    }
}

/// Resumes a continuation exactly once, whoever finishes first.
final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var early: Result<T, Error>?
    private var cleanup: (@Sendable () -> Void)?
    private var done = false

    func install(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        if let early {
            lock.unlock()
            continuation.resume(with: early)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func onResume(_ action: @escaping @Sendable () -> Void) {
        lock.lock()
        if done { lock.unlock(); action(); return }
        cleanup = action
        lock.unlock()
    }

    func resume(_ result: Result<T, Error>) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        done = true
        let waiting = continuation
        let action = cleanup
        continuation = nil
        cleanup = nil
        if waiting == nil { early = result }
        lock.unlock()
        waiting?.resume(with: result)
        action?()
    }
}

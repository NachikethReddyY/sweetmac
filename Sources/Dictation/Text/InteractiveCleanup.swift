import Foundation

/// Owns only the polishing task. Skip lets the rules finish. Cancelling the
/// recording invalidates insertion separately in DictationController.
@MainActor
final class InteractiveCleanup {
    private var current: Task<PipelineResult, Never>?

    func skip() { current?.cancel() }

    func polish(_ text: String, settings: DictationSettings, style: DictationStyle,
                refiner: (any TextRefiner)?, hints: [String], context: CleanupContext?,
                appName: String?) async -> PipelineResult {
        // Give a cold local model time to load, while keeping ordinary dictation responsive.
        // An explicit rewrite still waits because basic rules can't perform that request.
        let localBudget: Duration? = style.allowRewrite ? nil : .seconds(6)
        let timeout = settings.interactiveTimeout(for: text, style: style) ?? localBudget
        var pipeline = DictationPipeline(settings: settings, refiner: refiner, timeout: timeout)
        pipeline.hints = hints
        pipeline.context = context
        let task = Task { [pipeline] in
            await pipeline.process(text, style: style, appName: appName)
        }
        current = task
        defer { if current == task { current = nil } }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: { task.cancel() }
    }

    func edit(_ selection: String, instruction: String, refiner: any TextRefiner,
              settings: DictationSettings) async throws -> PipelineResult {
        let deadline = settings.usesRemoteCleanup ? ContinuousClock.now + .seconds(45) : nil
        let output = try await DictationPipeline.withDeadline(deadline) {
            try await refiner.edit(selection: selection, instruction: instruction)
        }
        let edited = CleanupPrompt.unwrap(output, original: selection)
        guard !edited.isEmpty else { throw DictationError("The model returned nothing.") }
        return PipelineResult(raw: instruction, text: edited, styleName: "Edit selection", usedModel: true, note: nil)
    }
}

import AppKit
import SwiftUI

/// A place to clean up any text: paste it or take the last dictation, run it
/// through a model, compare models, fix the result and teach the dictionary.
struct DictationCleanupView: View {
    let controller: DictationController

    @State private var input = ""
    @State private var styleID = DictationStyle.natural.id
    @State private var model: CleanupKind?
    @State private var result = ""
    @State private var original = ""
    @State private var summary: String?
    @State private var comparison: [Run] = []
    @State private var previewTask: Task<Void, Never>?
    @State private var learned: String?

    private struct Run: Identifiable {
        let kind: CleanupKind
        let text: String
        let seconds: Double
        let note: String?
        var id: String { kind.rawValue }
    }

    private var store: DictationSettingsStore { controller.settings }

    var body: some View {
        Form {
            CleanupSection(controller: controller)
            Section {
                editor($input, label: "Text to clean up", height: 90)
                HStack {
                    Button("Paste") { input = NSPasteboard.general.string(forType: .string) ?? input }
                    Button("Use Last Dictation") { input = controller.lastRawText ?? input }
                        .disabled(controller.lastRawText == nil)
                    Spacer()
                    Button("Clear") { clear() }.disabled(input.isEmpty && result.isEmpty)
                }
                Picker("Style", selection: $styleID) {
                    ForEach(store.value.styles) { Text($0.name).tag($0.id) }
                }
                Picker("Model", selection: $model) {
                    Text("Same as Above").tag(CleanupKind?.none)
                    Text("S1-mini, then Apple Intelligence").tag(CleanupKind?.some(.s1Apple))
                    Text("Apple Intelligence").tag(CleanupKind?.some(.apple))
                    Text(S1Mini.displayName).tag(CleanupKind?.some(.s1mini))
                    Text("Cloud or Local Server").tag(CleanupKind?.some(.cloud))
                    Text("Basic Rules Only").tag(CleanupKind?.some(.rules))
                }
                HStack {
                    if previewTask != nil {
                        ProgressView().controlSize(.small)
                        Button("Cancel", action: cancelPreview)
                    }
                    Spacer()
                    Button("Compare Models") { compare() }
                        .disabled(previewTask != nil || input.isEmpty)
                        .help("Runs every model on this Mac on the same text")
                    Button("Clean Up") { clean() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(previewTask != nil || input.isEmpty)
                }
            } header: {
                Text("Try It")
            }
            if !result.isEmpty || summary != nil {
                Section {
                    editor($result, label: "Result", height: 90)
                    HStack {
                        if let summary { Text(summary).font(.subheadline).foregroundStyle(.secondary) }
                        Spacer()
                        Button("Learn My Edits") { learn() }
                            .disabled(result == original)
                            .help("Fix a word in the result, then add it to the dictionary")
                        Button("Copy") { controller.copy(result) }
                    }
                    if let learned { Text(learned).foregroundStyle(.secondary) }
                } header: {
                    Text("Result")
                }
            }
            if !comparison.isEmpty {
                Section("Comparison") {
                    ForEach(comparison) { run in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(name(run.kind)).font(.headline)
                                Text(String(format: "%.2f s", run.seconds)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                Spacer()
                                Button("Copy") { controller.copy(run.text) }
                                Button(store.value.cleanup == run.kind ? "In Use" : "Use") {
                                    store.value.cleanup = run.kind
                                }
                                .disabled(store.value.cleanup == run.kind)
                                .accessibilityLabel("Use \(name(run.kind))")
                            }
                            Text(run.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            if let note = run.note { Text(note).font(.subheadline).foregroundStyle(.orange) }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            Section {
                DisclosureGroup("Edit System Prompt") {
                    editor(store.binding(\.systemPrompt), label: "System prompt", height: 150, monospaced: true)
                    Button("Restore Default Prompt") { store.value.systemPrompt = CleanupPrompt.defaultSystemPrompt }
                        .disabled(store.value.systemPrompt == CleanupPrompt.defaultSystemPrompt)
                }
            } header: {
                Text("System Prompt")
            } footer: {
                Text("Used by Apple Intelligence and cloud models, before the style’s instructions. S1-mini has a fixed prompt.")
            }
        }
        .formStyle(.grouped)
        .onAppear { controller.refreshModelState() }
        .onDisappear(perform: cancelPreview)
    }

    private func editor(_ text: Binding<String>, label: String, height: CGFloat, monospaced: Bool = false) -> some View {
        TextEditor(text: text)
            .font(monospaced ? .system(.callout, design: .monospaced) : .body)
            .frame(minHeight: height)
            .accessibilityLabel(label)
    }

    private var style: DictationStyle {
        store.value.styles.first { $0.id == styleID } ?? .natural
    }

    private func name(_ kind: CleanupKind) -> String {
        switch kind {
        case .apple: "Apple Intelligence"
        case .s1Apple: "S1-mini, then Apple Intelligence"
        case .s1mini: S1Mini.displayName
        case .cloud: "Cloud"
        case .rules: "Basic rules"
        case .off: "Off"
        }
    }

    private func cancelPreview() {
        previewTask?.cancel()
        previewTask = nil
    }

    private func clear() {
        cancelPreview()
        input = ""
        result = ""
        original = ""
        summary = nil
        comparison = []
        learned = nil
    }

    private func clean() {
        learned = nil
        let kind = model ?? store.value.cleanup
        previewTask = Task { [input, style] in
            let start = ContinuousClock.now
            let output = await controller.preview(input, style: style, cleanup: kind)
            guard !Task.isCancelled else { return }
            let seconds = (ContinuousClock.now - start) / .seconds(1)
            result = output.text
            original = output.text
            summary = output.note.map { "Basic rules used: \($0)" }
                ?? "\(name(output.usedModel ? kind : .rules)) · \(String(format: "%.2f s", seconds))"
            previewTask = nil
        }
    }

    private func compare() {
        comparison = []
        var kinds: [CleanupKind] = [.rules]
        if LocalModelStatus.current == .available { kinds.append(.apple) }
        if controller.s1State == .ready {
            kinds.append(.s1mini)
            if LocalModelStatus.current == .available { kinds.append(.s1Apple) }
        }
        previewTask = Task { [input, style] in
            for kind in kinds {
                let start = ContinuousClock.now
                let output = await controller.preview(input, style: style, cleanup: kind)
                guard !Task.isCancelled else { return }
                comparison.append(Run(kind: kind, text: output.text, seconds: (ContinuousClock.now - start) / .seconds(1), note: output.note))
            }
            previewTask = nil
        }
    }

    private func learn() {
        let found = controller.learn(from: original, to: result)
        original = result
        learned = found.isEmpty
            ? "No new spellings found. Only fixes to names and terms are learned."
            : "Learned: " + found.map { "\($0.heard) → \($0.corrected)" }.joined(separator: ", ")
    }
}

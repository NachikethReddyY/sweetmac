import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Words to spell your way, spellings suggested from corrections, and
/// snippets. Both lists are two-column tables, like Text Replacements in
/// System Settings.
struct DictationDictionaryView: View {
    let store: DictationSettingsStore

    @State private var words = ""
    @State private var selectedWords: Set<UUID> = []
    @State private var selectedSnippets: Set<UUID> = []
    @State private var trigger = ""
    @State private var expansion = ""
    @State private var status: String?

    var body: some View {
        Form {
            wordSection
            suggestionSection
            Section("Learning") {
                Toggle(isOn: store.binding(\.learnCorrections)) {
                    Text("Learn from my corrections")
                    Text("Fix a word after dictating and it is suggested here. Read on this Mac only.")
                }
                Toggle(isOn: store.binding(\.autoAddCorrections)) {
                    Text("Add names and terms automatically")
                    Text("A message offers Undo.")
                }
                .disabled(!store.value.learnCorrections)
            }
            snippetSection
        }
        .formStyle(.grouped)
    }

    // MARK: Words

    private var wordSection: some View {
        let entries = store.value.dictionary
        return Section {
            HStack {
                TextField("New words", text: $words, prompt: Text("Names and terms, separated by commas"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addWords)
                Button("Add", action: addWords)
                    .disabled(words.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !entries.isEmpty {
                Table(entries, selection: $selectedWords) {
                    TableColumn("Word") { entry in
                        CommitField(title: "Word", value: entry.term, prompt: "Word") { rename(entry.id, to: $0) }
                    }
                    TableColumn("Often Heard As") { entry in
                        CommitField(
                            title: "Often heard as", value: entry.soundsLike.joined(separator: ", "),
                            prompt: "Add misheard spellings"
                        ) { setAliases(entry.id, $0) }
                    }
                }
                .frame(height: Self.tableHeight(entries.count))
                .onDeleteCommand { removeWords(selectedWords) }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    Button("Delete") { removeWords(ids) }.disabled(ids.isEmpty)
                }
            }
            HStack {
                Button("Delete") { removeWords(selectedWords) }
                    .disabled(selectedWords.isEmpty)
                Spacer()
                Button("Import…", action: importFile)
                Button("Export…", action: exportFile).disabled(entries.isEmpty)
            }
        } header: {
            Text("Words")
        } footer: {
            Text(status ?? "Saved on this Mac. Files are CSV, with a word per row and, optionally, how it gets misheard.")
        }
    }

    @ViewBuilder
    private var suggestionSection: some View {
        if !store.value.suggestions.isEmpty {
            Section("Suggestions") {
                ForEach(store.value.suggestions) { suggestion in
                    LabeledContent {
                        Button("Dismiss") { store.value.dismiss(suggestion.id) }
                        Button("Add") { store.value.accept(suggestion.id) }
                    } label: {
                        Text(suggestion.correction.corrected)
                        Text("You changed “\(suggestion.correction.heard)”\(suggestion.count > 1 ? " \(suggestion.count) times" : "").")
                    }
                }
            }
        }
    }

    // MARK: Snippets

    private var snippetSection: some View {
        let snippets = store.value.snippets
        return Section {
            if !snippets.isEmpty {
                Table(snippets, selection: $selectedSnippets) {
                    TableColumn("When You Say") { snippet in Text(snippet.trigger) }
                    TableColumn("Insert") { snippet in Text(snippet.expansion).lineLimit(1).help(snippet.expansion) }
                }
                .frame(height: Self.tableHeight(snippets.count))
                .onDeleteCommand { removeSnippets(selectedSnippets) }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    Button("Delete") { removeSnippets(ids) }.disabled(ids.isEmpty)
                }
                HStack {
                    Button("Delete") { removeSnippets(selectedSnippets) }
                        .disabled(selectedSnippets.isEmpty)
                    Spacer()
                }
            }
            TextField("When you say", text: $trigger, prompt: Text("my calendar link"))
            TextField("Insert", text: $expansion, prompt: Text("The text to insert"), axis: .vertical)
                .lineLimit(1...6)
            HStack {
                Spacer()
                Button("Add Snippet", action: addSnippet)
                    .disabled(trigger.trimmingCharacters(in: .whitespaces).isEmpty || expansion.isEmpty)
            }
        } header: {
            Text("Snippets")
        }
    }

    // MARK: Changes

    private static func tableHeight(_ rows: Int) -> CGFloat {
        min(max(CGFloat(rows) * 28 + 36, 100), 280)
    }

    private func addWords() {
        for word in words.split(separator: ",") { store.value.addToDictionary(String(word)) }
        words = ""
    }

    private func rename(_ id: UUID, to term: String) {
        let term = term.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty, let index = store.value.dictionary.firstIndex(where: { $0.id == id }),
              store.value.dictionary[index].term != term else { return }
        store.value.dictionary[index].term = term
    }

    private func setAliases(_ id: UUID, _ text: String) {
        let aliases = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let index = store.value.dictionary.firstIndex(where: { $0.id == id }),
              store.value.dictionary[index].soundsLike != aliases else { return }
        store.value.dictionary[index].soundsLike = aliases
    }

    private func removeWords(_ ids: Set<UUID>) {
        store.value.dictionary.removeAll { ids.contains($0.id) }
        selectedWords = []
    }

    private func addSnippet() {
        store.value.snippets.append(Snippet(trigger: trigger.trimmingCharacters(in: .whitespaces), expansion: expansion))
        trigger = ""
        expansion = ""
    }

    private func removeSnippets(_ ids: Set<UUID>) {
        store.value.snippets.removeAll { ids.contains($0.id) }
        selectedSnippets = []
    }

    private func exportFile() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "vocabulary.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try VocabularyCSV.export(store.value.dictionary).write(to: url, atomically: true, encoding: .utf8)
            status = "Exported \(store.value.dictionary.count) words."
        } catch {
            status = error.localizedDescription
        }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText, .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let entries = url.pathExtension.lowercased() == "json"
                ? try JSONDecoder().decode([VocabularyEntry].self, from: Data(text.utf8))
                : VocabularyCSV.entries(from: text)
            guard !entries.isEmpty else { throw DictationError("No words were found in that file.") }
            var settings = store.value
            for entry in entries {
                settings.addToDictionary(entry.term)
                for alias in entry.soundsLike { settings.addToDictionary(entry.term, heardAs: alias) }
            }
            store.value = settings
            status = "Imported \(entries.count) words."
        } catch {
            status = error.localizedDescription
        }
    }
}

/// A table cell that saves when you press Return or move away, so a comma or
/// a half-typed word is not rewritten under the cursor.
struct CommitField: View {
    let title: String
    let value: String
    let prompt: String
    let commit: (String) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt))
            .labelsHidden()
            .textFieldStyle(.plain)
            .focused($focused)
            .onAppear { text = value }
            .onChange(of: value) { if !focused { text = value } }
            .onSubmit { commit(text) }
            .onChange(of: focused) { if !focused { commit(text) } }
    }
}

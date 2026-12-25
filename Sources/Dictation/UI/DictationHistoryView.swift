import AppKit
import Charts
import SwiftUI

/// What was dictated lately, with statistics, failed recordings to retry, and
/// ways to fix an entry so the same mistake is not made again.
struct DictationHistoryView: View {
    let controller: DictationController

    @State private var query = ""
    @State private var starredOnly = false
    @State private var showingRaw: Set<String> = []
    @State private var retrying: UUID?
    @State private var fixing: String?
    @State private var fixText = ""
    @State private var wording: String?
    @State private var word = ""
    @State private var retryStatus: String?
    // Loaded off the main thread when something changes, never inside `body`.
    // The page shows at once, then fills in a screenful at a time as you scroll.
    @State private var entries: [DictationEntry] = []
    @State private var weekStats: DictationStats?
    @State private var hasMore = false
    @State private var isLoading = true
    @State private var target = DictationHistoryView.pageSize
    @State private var generation = 0

    private static let pageSize = 15

    /// Fetches the first `target` entries and the statistics in the background.
    /// A newer request makes an older one that is still running be ignored.
    private func reload() {
        generation += 1
        let current = generation
        let search = query, starred = starredOnly, count = target
        guard let history = controller.history else {
            entries = []; hasMore = false; isLoading = false
            return
        }
        isLoading = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                (
                    (try? history.entries(matching: search, starredOnly: starred, limit: count + 1)) ?? [],
                    try? history.stats()
                )
            }.value
            guard current == generation else { return }
            hasMore = result.0.count > count
            entries = Array(result.0.prefix(count))
            weekStats = result.1
            isLoading = false
        }
    }

    private func loadMore() {
        guard hasMore, !isLoading else { return }
        target += Self.pageSize
        reload()
    }

    private func resetAndReload() {
        target = Self.pageSize
        reload()
    }

    var body: some View {
        let failed = controller.failedRecordings
        let shown = entries
        let filtering = starredOnly || !query.isEmpty

        Group {
            if isLoading, shown.isEmpty {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if shown.isEmpty, failed.isEmpty {
                empty(filtering: filtering)
            } else {
                Form {
                    if !filtering { statistics }
                    if !failed.isEmpty, !filtering {
                        Section("Failed Recordings") {
                            ForEach(failed) { failedRow($0) }
                            if let retryStatus { Text(retryStatus).foregroundStyle(.secondary) }
                        }
                    }
                    ForEach(grouped(shown), id: \.day) { group in
                        Section(Self.title(of: group.day)) {
                            ForEach(group.entries) { row($0) }
                        }
                    }
                    if hasMore {
                        // Scrolling to the end asks for the next few. Recreated
                        // after each load, so a short list keeps filling.
                        HStack(spacing: Look.Space.small) {
                            ProgressView().controlSize(.small)
                            Text("Loading more…").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .id(entries.count)
                        .modifier(WhenScrolledTo(action: loadMore))
                    }
                    if shown.isEmpty, filtering {
                        Text("No matching dictations.").foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
            }
        }
        .onAppear(perform: reload)
        .onChange(of: controller.historyRevision) { reload() }
        .onChange(of: controller.failedRevision) { reload() }
        .onChange(of: query) { resetAndReload() }
        .onChange(of: starredOnly) { resetAndReload() }
        .searchable(text: $query, placement: .toolbar, prompt: "Search")
        .toolbar {
            ToolbarItem {
                Toggle(isOn: $starredOnly) {
                    Label("Show Starred Only", systemImage: starredOnly ? "star.fill" : "star")
                }
                .help("Show starred only")
            }
        }
    }

    @ViewBuilder
    private func empty(filtering: Bool) -> some View {
        if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if starredOnly {
            ContentUnavailableView("No Starred Dictations", systemImage: "star", description: Text("Star one to keep it."))
        } else {
            ContentUnavailableView(
                "No Dictations Yet", systemImage: "clock",
                description: Text(controller.history == nil
                    ? "Turn Dictation on to keep a history."
                    : "What you dictate appears here.")
            )
        }
    }

    private static func title(of day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(date: .abbreviated, time: .omitted)
    }

    // MARK: Statistics

    @ViewBuilder
    private var statistics: some View {
        if let stats = weekStats, stats.dictations > 0 {
            Section("Statistics") {
                LabeledContent("Words today", value: stats.wordsToday.formatted())
                LabeledContent("Words this week", value: stats.wordsThisWeek.formatted())
                LabeledContent(
                    "Words in all",
                    value: "\(stats.words.formatted()) in \(stats.dictations.formatted()) \(stats.dictations == 1 ? "dictation" : "dictations")"
                )
                LabeledContent("Speaking speed", value: "\(stats.wordsPerMinute) words a minute")
                LabeledContent("Time saved over typing", value: "\(stats.minutesSaved) minutes")
                if let busiest = stats.busiestHour {
                    LabeledContent("Busiest time", value: "Around \(Self.hour(busiest))")
                }
                chart(stats.lastDays)
            }
        }
    }

    /// Words on each of the last days, oldest first.
    private func chart(_ words: [Int]) -> some View {
        let today = Calendar.current.startOfDay(for: Date())
        let days = words.enumerated().map { index, count in
            (day: Calendar.current.date(byAdding: .day, value: index - (words.count - 1), to: today) ?? today, words: count)
        }
        return Chart(days, id: \.day) { item in
            BarMark(x: .value("Day", item.day, unit: .day), y: .value("Words", item.words))
                .accessibilityLabel(item.day.formatted(date: .abbreviated, time: .omitted))
                .accessibilityValue("\(item.words) words")
        }
        .frame(height: 100)
        .accessibilityLabel("Words per day over the last two weeks")
    }

    private static func hour(_ value: Int) -> String {
        Calendar.current.date(bySettingHour: value, minute: 0, second: 0, of: Date())?
            .formatted(date: .omitted, time: .shortened) ?? "\(value):00"
    }

    // MARK: Failed recordings

    private func failedRow(_ recording: FailedRecording) -> some View {
        LabeledContent {
            if retrying == recording.id {
                ProgressView().controlSize(.small)
            } else {
                Button("Retry") { retry(recording) }.disabled(retrying != nil)
            }
            moreMenu("Options for this recording") { failedOptions(recording) }
        } label: {
            Text(recording.reason)
            Text("\(recording.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(Int(recording.seconds.rounded())) s · \(recording.appName ?? "Unknown app")")
        }
        .contextMenu {
            Button("Retry") { retry(recording) }.disabled(retrying != nil)
            failedOptions(recording)
        }
    }

    @ViewBuilder
    private func failedOptions(_ recording: FailedRecording) -> some View {
        Button("Play Recording") {
            if let url = controller.failedRecordingURL(recording.id) { NSSound(contentsOf: url, byReference: false)?.play() }
        }
        Button("Delete Recording", role: .destructive) { controller.deleteFailedRecording(recording.id) }
    }

    private func retry(_ recording: FailedRecording) {
        retrying = recording.id
        retryStatus = nil
        Task {
            do {
                _ = try await controller.retrySaved(recording)
                retryStatus = "Done. The text is on the clipboard and in the list below."
            } catch {
                retryStatus = error.localizedDescription
            }
            retrying = nil
        }
    }

    // MARK: Entries

    private func grouped(_ entries: [DictationEntry]) -> [(day: Date, entries: [DictationEntry])] {
        Dictionary(grouping: entries) { Calendar.current.startOfDay(for: $0.createdAt) }
            .map { (day: $0.key, entries: $0.value) }
            .sorted { $0.day > $1.day }
    }

    private func row(_ entry: DictationEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if fixing == entry.id {
                TextEditor(text: $fixText)
                    .font(.body)
                    .frame(minHeight: 60)
                    .accessibilityLabel("Corrected text")
                HStack {
                    Spacer()
                    Button("Cancel") { fixing = nil }
                        .keyboardShortcut(.cancelAction)
                    Button("Save and Learn") {
                        controller.fixHistoryEntry(entry, text: fixText)
                        fixing = nil
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                }
            } else {
                Text(entry.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            if wording == entry.id {
                HStack {
                    TextField("Word to remember", text: $word, prompt: Text("A name or term, spelled your way"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveWord)
                    Button("Cancel") { wording = nil }
                    Button("Add", action: saveWord).disabled(word.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            if showingRaw.contains(entry.id) {
                Text("Heard: \(entry.raw)").foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack(spacing: 8) {
                if entry.starred {
                    Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityLabel("Starred")
                }
                Text("\(entry.createdAt.formatted(date: .omitted, time: .shortened)) · \(entry.appName ?? "Unknown app") · \(entry.styleName) · \(entry.words) words")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    controller.copy(entry.text)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy")
                .accessibilityLabel("Copy")
                moreMenu("Options for this dictation") { options(entry) }
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Copy") { controller.copy(entry.text) }
            options(entry)
        }
    }

    @ViewBuilder
    private func options(_ entry: DictationEntry) -> some View {
        if let menu = Dictation.shared.textMenu { menu(entry.text) }
        Button(entry.starred ? "Remove Star" : "Add Star") { controller.setStarred(entry.id, !entry.starred) }
        Button("Fix and Learn…") {
            fixText = entry.text
            fixing = entry.id
        }
        Button("Add Word to Dictionary…") {
            word = ""
            wording = entry.id
        }
        Button(showingRaw.contains(entry.id) ? "Hide What Was Heard" : "Show What Was Heard") {
            if showingRaw.remove(entry.id) == nil { showingRaw.insert(entry.id) }
        }
        Divider()
        Button("Delete", role: .destructive) { controller.deleteHistoryEntry(entry.id) }
    }

    private func moreMenu(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        Menu(content: content) {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel(label)
    }

    private func saveWord() {
        controller.addVocabulary(word)
        wording = nil
    }
}

/// Runs when the row scrolls into view. macOS 14 can only say when it is made.
private struct WhenScrolledTo: ViewModifier {
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollVisibilityChange(threshold: 0.1) { if $0 { action() } }
        } else {
            content.onAppear(perform: action)
        }
    }
}

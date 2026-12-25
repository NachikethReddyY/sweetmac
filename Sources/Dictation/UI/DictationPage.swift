import AVFoundation
import AppKit
import ApplicationServices
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// The Dictation feature's panel: its pages, switched at the top.
struct DictationFeatureView: View {
    let model: DictationPageModel
    let controller: DictationController

    var body: some View {
        page
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top) {
                sectionPicker.pickerStyle(.segmented).labelsHidden().fixedSize()
                    .padding(.vertical, 6).frame(maxWidth: .infinity)
            }
    }

    private var sectionPicker: some View {
        Picker("Page", selection: Binding(
            get: { model.section }, set: { model.section = $0 }
        )) {
            ForEach(DictationSection.allCases, id: \.self) { Text($0.title).tag($0) }
        }
    }

    @ViewBuilder
    private var page: some View {
        switch model.section {
        case .overview: DictationHomeView(model: model, controller: controller)
        case .history: DictationHistoryView(controller: controller)
        case .dictionary: DictationDictionaryView(store: controller.settings)
        case .styles: DictationStylesView(controller: controller)
        case .cleanup: DictationCleanupView(controller: controller)
        case .settings: DictationSettingsView(model: model, controller: controller)
        }
    }
}

extension DictationSettingsStore {
    /// A SwiftUI binding to one setting.
    func binding<T>(_ path: WritableKeyPath<DictationSettings, T>) -> Binding<T> {
        Binding(get: { self.value[keyPath: path] }, set: { self.value[keyPath: path] = $0 })
    }
}

// MARK: - Home

struct DictationHomeView: View {
    let model: DictationPageModel
    let controller: DictationController

    // Read once and refreshed on a timer, never inside `body`: each of these is
    // a system call or a database read, and body runs on every change.
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var trusted = AXIsProcessTrusted()
    @State private var fnKeyFree = true
    @State private var intelligence = LocalModelStatus.available
    @State private var weekStats: DictationStats?
    @State private var practice = ""
    @State private var fileStatus: String?
    @State private var fileText: String?

    private let refresh = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                hero
                if !isSetUp { setup }
                Group {
                    practiceSection
                    stats
                    audioFile
                }
                // The rest of the page rests while the feature is off.
                .disabled(!isOn)
                .opacity(isOn ? 1 : 0.5)
            }
            .padding(32)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            controller.refreshModelState()
            refreshSystemState()
            refreshStats()
        }
        .onReceive(refresh) { _ in refreshSystemState() }
        .onChange(of: controller.historyRevision) { refreshStats() }
    }

    private func refreshSystemState() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic != microphone { microphone = mic }
        let ax = AXIsProcessTrusted()
        if ax != trusted { trusted = ax }
        let fn = Self.fnKeyDoesNothing
        if fn != fnKeyFree { fnKeyFree = fn }
        let status = LocalModelStatus.current
        if status != intelligence { intelligence = status }
    }

    private func refreshStats() {
        let fresh = try? controller.history?.stats()
        if fresh?.dictations != weekStats?.dictations || fresh?.wordsThisWeek != weekStats?.wordsThisWeek
            || fresh?.minutesSaved != weekStats?.minutesSaved {
            weekStats = fresh
        }
    }

    // MARK: Hero

    private var isOn: Bool { model.isOn.wrappedValue }

    private var hero: some View {
        VStack(alignment: .leading, spacing: Look.Space.medium) {
            heroHeader
            Text(usage)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var heroHeader: some View {
        Label(statusText, systemImage: statusSymbol)
            .font(.headline)
            .foregroundStyle(statusColor)
    }

    private var statusText: String {
        if !isOn { return "Off" }
        return isSetUp ? "Ready" : "Needs setup"
    }

    private var statusSymbol: String {
        if !isOn { return "power" }
        return isSetUp ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
    }

    private var statusColor: Color {
        if !isOn { return .secondary }
        return isSetUp ? .green : .orange
    }

    // MARK: Setup

    private var isSetUp: Bool {
        microphone == .authorized && trusted && controller.modelState == .ready && !needsIntelligence
            && (!controller.settings.value.usesFn || fnKeyFree)
    }

    private var needsIntelligence: Bool {
        controller.settings.value.cleanup == .apple && intelligence != .available
    }

    private var setup: some View {
        DictationBlock("Finish Setting Up") {
            VStack(spacing: 0) {
                let steps = setupSteps
                ForEach(Array(steps.enumerated()), id: \.offset) { index, item in
                    if index > 0 { Divider().padding(.leading, 46) }
                    item
                }
            }
        }
    }

    private var setupSteps: [AnyView] {
        var items: [AnyView] = []
        if microphone != .authorized {
            items.append(AnyView(step("mic", "Microphone", "Lets Dictation hear you.") {
                Button(PermissionKind.microphone.requestTitle) { PermissionKind.microphone.request() }
                    .accessibilityLabel("Allow microphone access")
            }))
        }
        if !trusted {
            items.append(AnyView(step("hand.raised", "Accessibility", "Needed for the dictation key and for typing into other apps. If it is already on, remove Sweetmac from the list and add it again.") {
                Button(PermissionKind.accessibility.requestTitle) { PermissionKind.accessibility.request() }
                    .accessibilityLabel("Allow Accessibility access")
            }))
        }
        if controller.modelState != .ready {
            items.append(AnyView(step("waveform", "Speech model", modelDetail) { SpeechModelControl(controller: controller) }))
        }
        if needsIntelligence {
            items.append(AnyView(step("sparkles", "Apple Intelligence", intelligence.cleanupMessage) {
                Button("Open System Settings…") { open("x-apple.systempreferences:com.apple.Siri-Settings.extension") }
            }))
        }
        if controller.settings.value.usesFn, !fnKeyFree {
            items.append(AnyView(step("globe", "🌐 key", "Set “Press 🌐 key to” to “Do Nothing”, so macOS does not also react.") {
                Button("Open Keyboard Settings…") { open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension") }
            }))
        }
        return items
    }

    private func step(_ symbol: String, _ title: String, _ detail: String, @ViewBuilder fix: () -> some View) -> some View {
        HStack(alignment: .center, spacing: Look.Space.medium) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.orange)
                .frame(width: 30, height: 30)
                .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: Look.Radius.row, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Look.Space.medium)
            fix()
        }
        .padding(.horizontal, Look.Space.medium)
        .padding(.vertical, 10)
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    // MARK: Practice

    private var practiceSection: some View {
        DictationBlock(
            "Practice",
            footer: "Click in the box, then use \(controller.settings.value.enabledTriggers.isEmpty ? "your shortcut" : "a dictation key"). Inside Sweetmac the text appears on a card to copy."
        ) {
            VStack(alignment: .leading, spacing: Look.Space.medium) {
                TextEditor(text: $practice)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(Look.Space.small)
                    .frame(minHeight: 96)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: Look.Radius.tile, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        if practice.isEmpty {
                            Text("Click here and start talking…")
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: Look.Radius.tile, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 1)
                    }
                    .accessibilityLabel("Practice dictation here")
                if let result = controller.lastResult {
                    VStack(alignment: .leading, spacing: Look.Space.small) {
                        resultLine("Heard", result.raw)
                        resultLine("Written", result.text)
                        if let note = result.note {
                            Label("Basic rules were used: \(note)", systemImage: "exclamationmark.triangle")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(Look.Space.medium)
        }
    }

    private func resultLine(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            Text(text).textSelection(.enabled)
        }
    }

    // MARK: Audio file

    private var audioFile: some View {
        DictationBlock("Audio File") {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Look.Space.medium) {
                    Image(systemName: "waveform.badge.mic")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.blue)
                        .frame(width: 30, height: 30)
                        .background(Color.blue.opacity(0.15), in: RoundedRectangle(cornerRadius: Look.Radius.row, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Transcribe a recording").font(.body.weight(.semibold))
                        Text(fileStatus ?? "Turn an audio or video file into text.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: Look.Space.medium)
                    Button("Transcribe File…", action: chooseFile)
                }
                .padding(.horizontal, Look.Space.medium)
                .padding(.vertical, 10)
                if let fileText {
                    Divider()
                    ScrollView {
                        Text(fileText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                    .padding(Look.Space.medium)
                    Divider()
                    HStack {
                        Spacer()
                        Button("Copy") { controller.copy(fileText) }
                    }
                    .padding(Look.Space.small)
                }
            }
        }
    }

    private static var fnKeyDoesNothing: Bool {
        // "Press 🌐 key to": 0 is Do Nothing.
        UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleFnUsageType") as? Int == 0
    }

    private var usage: String {
        let settings = controller.settings.value
        let keys = settings.enabledTriggers.map(\.input.title)
        if keys.isEmpty {
            return "Add a dictation key or record a shortcut under Settings above."
        }
        var text = "Hold \(keys.formatted(.list(type: .or))), speak, and let go."
        if settings.doubleTapHandsFree { text += " Press it twice to talk hands-free, then once to insert." }
        text += " Escape cancels."
        if controller.isRunning, !controller.isKeyArmed { text += " Dictation keys work once Accessibility is allowed." }
        return text
    }

    private var modelDetail: String {
        switch controller.modelState {
        case .needsDownload: "\(controller.settings.value.engine.title): download it once to dictate offline."
        case .preparing(let fraction): "Getting the model ready: \(Int(fraction * 100))%. The first time can take a few minutes."
        case .ready: controller.settings.value.engine.title
        case .failed(let reason): reason
        }
    }

    @ViewBuilder
    private var stats: some View {
        if let stats = weekStats, stats.dictations > 0 {
            DictationBlock("This Week", trailing: {
                Button("Show History") { model.section = .history }
                    .buttonStyle(.link)
            }) {
                let tiles = [
                    (stats.wordsThisWeek.formatted(), "words dictated", "text.word.spacing"),
                    ("\(stats.wordsPerMinute)", "words a minute", "gauge.with.dots.needle.67percent"),
                    ("\(stats.minutesSaved)", "minutes saved over typing", "clock"),
                ]
                // Side by side when they fit; stacked at large text sizes (Dynamic Type).
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        ForEach(tiles.indices, id: \.self) { index in
                            if index > 0 { Divider().padding(.vertical, Look.Space.medium) }
                            statTile(tiles[index].0, tiles[index].1, tiles[index].2)
                        }
                    }
                    VStack(spacing: 0) {
                        ForEach(tiles.indices, id: \.self) { index in
                            if index > 0 { Divider() }
                            statTile(tiles[index].0, tiles[index].1, tiles[index].2)
                        }
                    }
                }
            }
        }
    }

    private func statTile(_ value: String, _ label: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.tight) {
            Image(systemName: symbol).foregroundStyle(.tint).accessibilityHidden(true)
            Text(value)
                .font(.system(.title, design: .rounded, weight: .bold))
                .monospacedDigit()
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Look.Space.large)
        .accessibilityElement(children: .combine)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        fileStatus = "Transcribing \(url.lastPathComponent)…"
        fileText = nil
        Task {
            do {
                fileText = try await controller.transcribeFile(url).text
                fileStatus = url.lastPathComponent
            } catch {
                fileStatus = error.localizedDescription
            }
        }
    }
}

/// A titled group on a feature page: a heading above a rounded card.
struct DictationBlock<Content: View, Trailing: View>: View {
    let title: String
    let footer: String?
    let trailing: Trailing
    let content: Content

    init(_ title: String, footer: String? = nil, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.small) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                trailing
            }
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: Look.Radius.tile + 2, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Look.Radius.tile + 2, style: .continuous)
                        .strokeBorder(.separator.opacity(0.6), lineWidth: 1)
                }
            if let footer {
                Text(footer).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension DictationBlock where Trailing == EmptyView {
    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, footer: footer, trailing: { EmptyView() }, content: content)
    }
}

struct SpeechModelControl: View {
    let controller: DictationController

    var body: some View {
        switch controller.modelState {
        case .needsDownload:
            Button("Download") { controller.prepareModel() }
                .disabled(!controller.isRunning)
                .help(controller.isRunning ? "" : "Turn dictation on first.")
        case .preparing(let fraction):
            ProgressView(value: fraction).frame(width: 110)
        case .ready:
            Label("Ready", systemImage: "checkmark").foregroundStyle(.green)
        case .failed:
            Button("Try Again") { controller.prepareModel() }.disabled(!controller.isRunning)
        }
    }
}

struct MicrophonePicker: View {
    let controller: DictationController

    var body: some View {
        let choice = Binding(
            get: { controller.settings.value.microphoneID },
            set: { controller.selectMicrophone($0) }
        )
        Picker(selection: choice) {
            MicrophoneOptions(controller: controller)
        } label: {
            SettingLabel("Microphone", detail)
        }
        .onAppear { controller.refreshMicrophones() }
    }

    private var detail: String {
        guard let active = controller.activeMicrophone else { return "No microphone found." }
        var text = "Using \(active.name). ⌃⌥M switches."
        if active.kind == .bluetooth {
            text += " A Bluetooth mic takes a moment to start, and lowers the headset’s playback quality while it records."
        }
        return text
    }
}

/// The microphones to choose from.
struct MicrophoneOptions: View {
    let controller: DictationController

    var body: some View {
        let selected = controller.settings.value.microphoneID
        Text("Automatic (Newest Connected)").tag(MicrophoneSelection.automatic)
        Text("Same as macOS").tag(MicrophoneSelection.systemDefault)
        Divider()
        ForEach(controller.microphones.devices) { device in
            Label(device.kind == .virtual ? "\(device.name) (virtual)" : device.name, systemImage: device.kind.symbol)
                .tag(device.id)
        }
        if selected != MicrophoneSelection.automatic, selected != MicrophoneSelection.systemDefault,
           !controller.microphones.devices.contains(where: { $0.id == selected }) {
            Text("Chosen Microphone Not Connected").tag(selected)
        }
    }
}

/// Address, model and key for an OpenAI-compatible provider.
struct CloudEndpointFields: View {
    @Binding var endpoint: CloudEndpoint
    @State private var key = ""
    @State private var status: String?

    private static let presets: [(String, String)] = [
        ("Groq", "https://api.groq.com/openai/v1"),
        ("OpenAI", "https://api.openai.com/v1"),
        ("OpenRouter", "https://openrouter.ai/api/v1"),
        ("Ollama (this Mac)", "http://localhost:11434/v1"),
        ("LM Studio (this Mac)", "http://localhost:1234/v1"),
    ]

    var body: some View {
        HStack {
            TextField("API address", text: $endpoint.baseURL)
            Menu("Presets") {
                ForEach(Self.presets, id: \.1) { preset in
                    Button(preset.0) { endpoint.baseURL = preset.1 }
                }
            }
            .fixedSize()
        }
        TextField("Model name", text: $endpoint.model)
        HStack {
            SecureField("API key", text: $key, prompt: Text(status ?? "Stored in your Keychain"))
            Button("Save Key") {
                do {
                    try APIKeychain.save(key, for: endpoint.baseURL)
                    status = key.isEmpty ? "Key removed" : "Key saved"
                    key = ""
                } catch {
                    status = error.localizedDescription
                }
            }
        }
        .onAppear(perform: readStatus)
        .onChange(of: endpoint.baseURL) { readStatus() }
    }

    private func readStatus() {
        status = ((try? APIKeychain.read(for: endpoint.baseURL)) ?? "").isEmpty ? "No key saved" : "A key is saved"
    }
}

// MARK: - Dictation keys

/// How dictation starts and where its text goes.
struct DictationKeySection: View {
    let store: DictationSettingsStore

    @State private var addingKey = false

    var body: some View {
        Section {
            if store.value.triggers.isEmpty {
                Text("No dictation keys").foregroundStyle(.secondary)
            }
            ForEach(store.value.triggers) { binding in
                TriggerRow(store: store, binding: binding)
            }
            Button("Add Key…") { addingKey = true }
                .sheet(isPresented: $addingKey) { AddTriggerSheet(store: store) }
            Toggle("Press twice for hands-free", isOn: store.binding(\.doubleTapHandsFree))
                .disabled(store.value.enabledTriggers.isEmpty)
            Toggle("Play start and stop sounds", isOn: store.binding(\.sounds))
        } header: {
            Text("Dictation Keys")
        } footer: {
            Text("Use fn/🌐 on the built-in keyboard and a spare key such as F13 on another keyboard. Keyboards with layers (QMK, VIA) can send F13–F20 from any layer.")
        }
        Section("Inserting Text") {
            Picker("Insert by", selection: store.binding(\.insertion)) {
                ForEach(InsertionMethod.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Restore the clipboard after pasting", isOn: store.binding(\.restoreClipboard))
            Toggle("Match spacing and capitals around the cursor", isOn: store.binding(\.smartSpacing))
            Toggle(isOn: store.binding(\.pasteWhereYouAre)) {
                Text("Insert where you are")
                Text("If you move while dictating, the text goes to the field you are in. With no field, it is copied.")
            }
        }
    }
}

/// One dictation key: what it does, whether it is on, and its removal.
private struct TriggerRow: View {
    let store: DictationSettingsStore
    let binding: TriggerBinding

    private func value<T>(_ path: WritableKeyPath<TriggerBinding, T>) -> Binding<T> {
        Binding(
            get: { (store.value.triggers.first { $0.id == binding.id } ?? binding)[keyPath: path] },
            set: { new in
                guard let index = store.value.triggers.firstIndex(where: { $0.id == binding.id }) else { return }
                store.value.triggers[index][keyPath: path] = new
            }
        )
    }

    private var missingStyle: Bool {
        guard let id = binding.layer.styleID else { return false }
        return !store.value.styles.contains { $0.id == id }
    }

    var body: some View {
        HStack {
            Text(binding.input.title)
            Spacer()
            Picker("Action for \(binding.input.title)", selection: value(\.layer)) {
                Text("Dictate").tag(TriggerLayer.dictate)
                ForEach(store.value.styles) { style in
                    Text("Dictate as \(style.name)").tag(TriggerLayer.style(id: style.id))
                }
                if missingStyle { Text("Dictate (Style Removed)").tag(binding.layer) }
                Text("Edit Selection by Voice").tag(TriggerLayer.editSelection)
            }
            .labelsHidden()
            .fixedSize()
            Toggle("Use \(binding.input.title)", isOn: value(\.isEnabled))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            Menu {
                removeButton
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More for \(binding.input.title)")
        }
        .contentShape(Rectangle())
        .contextMenu { removeButton }
    }

    private var removeButton: some View {
        Button("Remove") { store.value.triggers.removeAll { $0.id == binding.id } }
    }
}

/// Waits for the key to add. The dictation keys are not listened to meanwhile.
private struct AddTriggerSheet: View {
    let store: DictationSettingsStore

    @Environment(\.dismiss) private var dismiss
    @State private var captured: TriggerInput?
    @State private var refused = false
    @State private var monitor: Any?

    /// Escape, Return, keypad Enter, Tab and Space still work the sheet.
    private static let sheetKeys: Set<UInt16> = [53, 36, 76, 48, 49]

    private var isTaken: Bool {
        store.value.triggers.contains { $0.input == captured }
    }

    private var note: String {
        if refused { return "That key can’t be used. Try fn / 🌐, a right-hand ⌘, ⌥ or ⌃, or a key such as F13." }
        if isTaken { return "Already used for dictation" }
        return "fn / 🌐, a right-hand ⌘, ⌥ or ⌃, or a function key."
    }

    var body: some View {
        VStack(spacing: 12) {
            Text("Press the key you want to use").font(.headline)
            Text(captured?.title ?? "Waiting for a key…")
                .font(.title2)
                .foregroundStyle(captured == nil ? .secondary : .primary)
            Text(note)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") {
                    if let captured { store.value.triggers.append(TriggerBinding(input: captured)) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(captured == nil || isTaken)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear(perform: listen)
        .onDisappear(perform: stopListening)
    }

    private func listen() {
        stopListening()
        store.isCapturingKey = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
            if event.type == .flagsChanged {
                if let input = TriggerInput.pressedModifier(keyCode: event.keyCode, flags: UInt64(event.modifierFlags.rawValue)) {
                    captured = input
                    refused = false
                }
                return event
            }
            if Self.sheetKeys.contains(event.keyCode) { return event }
            let input = TriggerInput.key(keyCode: event.keyCode)
            refused = !input.isAllowedPlainKey
            captured = refused ? nil : input
            return nil
        }
    }

    private func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        store.isCapturingKey = false
    }
}

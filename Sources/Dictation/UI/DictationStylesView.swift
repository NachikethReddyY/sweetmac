import AppKit
import SwiftUI

/// Styles and which apps use them.
struct DictationStylesView: View {
    let controller: DictationController

    @State private var expanded: String?
    @State private var website = ""

    private var store: DictationSettingsStore { controller.settings }

    var body: some View {
        let settings = store.value
        Form {
            Section {
                ForEach(settings.styles) { style in
                    DisclosureGroup(isExpanded: Binding(
                        get: { expanded == style.id },
                        set: { expanded = $0 ? style.id : nil }
                    )) {
                        editor(style)
                    } label: {
                        Text(style.name)
                    }
                }
                HStack {
                    Button("Restore Built-in Styles") {
                        let custom = store.value.styles.filter { s in !DictationStyle.builtIns.contains { $0.id == s.id } }
                        store.value.styles = DictationStyle.builtIns + custom
                    }
                    Spacer()
                    Button("New Style") {
                        let style = DictationStyle(name: "My Style")
                        store.value.styles.append(style)
                        expanded = style.id
                    }
                }
            } header: {
                Text("Styles")
            }

            Section {
                stylePicker("All other apps", selection: store.binding(\.defaultStyleID))
                LabeledContent("Add an app") {
                    Menu("Running Apps") {
                        ForEach(runningApps(), id: \.bundleIdentifier) { app in
                            Button(app.localizedName ?? app.bundleIdentifier ?? "App") { add(app) }
                        }
                    }
                    .fixedSize()
                }
                HStack {
                    TextField("Add a website", text: $website, prompt: Text("Domain or window title"))
                        .onSubmit(addWebsite)
                    Button("Add", action: addWebsite).disabled(website.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                LabeledContent("Built-in apps") {
                    Button("Restore List…", action: restoreApps)
                }
            } header: {
                Text("Apps and Websites")
            } footer: {
                Text("Website rules take priority over app rules. Domain matching uses the address when the browser exposes it. Window title rules also work.")
            }

            Section {
                ForEach(settings.appRules.filter { rule in
                    rule.kind == .website
                        || NSWorkspace.shared.urlForApplication(withBundleIdentifier: rule.match) != nil
                }) { rule in
                    LabeledContent {
                        stylePicker("Style for \(rule.label)", selection: ruleStyle(rule.id)).labelsHidden().frame(maxWidth: 190, alignment: .trailing)
                        Button {
                            removeRule(rule.id)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove")
                        .accessibilityLabel("Remove \(rule.label)")
                    } label: {
                        Label(rule.label, systemImage: rule.kind == .app ? "macwindow" : "globe")
                    }
                    .contextMenu { Button("Remove") { removeRule(rule.id) } }
                }
            } header: {
                Text("Rules")
            }

        }
        .formStyle(.grouped)
    }

    private func removeRule(_ id: UUID) {
        store.value.appRules.removeAll { $0.id == id }
    }

    private func restoreApps() {
        guard Confirm.destructive(
            "Restore the built-in app list?", "Rules you added are removed.", action: "Restore"
        ) else { return }
        store.value.appRules = AppRule.builtIns
    }

    private func stylePicker(_ title: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            ForEach(store.value.styles) { Text($0.name).tag($0.id) }
        }
    }

    private func ruleStyle(_ id: UUID) -> Binding<String> {
        Binding(
            get: { store.value.appRules.first { $0.id == id }?.styleID ?? DictationStyle.natural.id },
            set: { value in
                if let index = store.value.appRules.firstIndex(where: { $0.id == id }) {
                    store.value.appRules[index].styleID = value
                }
            }
        )
    }

    private func styleBinding<T>(_ id: String, _ path: WritableKeyPath<DictationStyle, T>, _ fallback: T) -> Binding<T> {
        Binding(
            get: { store.value.styles.first { $0.id == id }?[keyPath: path] ?? fallback },
            set: { value in
                if let index = store.value.styles.firstIndex(where: { $0.id == id }) {
                    store.value.styles[index][keyPath: path] = value
                }
            }
        )
    }

    @ViewBuilder
    private func editor(_ style: DictationStyle) -> some View {
        TextField("Name", text: styleBinding(style.id, \.name, ""))
        Toggle("Use the cleanup model", isOn: styleBinding(style.id, \.useModel, true))
        if style.useModel {
            TextField("Instructions", text: styleBinding(style.id, \.instructions, ""), axis: .vertical).lineLimit(2...8)
            Toggle("Allow heavy rewriting (for example, translation)", isOn: styleBinding(style.id, \.allowRewrite, false))
        }
        Toggle("All lowercase", isOn: styleBinding(style.id, \.lowercase, false))
        Toggle("No period at the end", isOn: styleBinding(style.id, \.dropFinalPeriod, false))
        Toggle("Keep on one line", isOn: styleBinding(style.id, \.singleLine, false))
        if !DictationStyle.builtIns.contains(where: { $0.id == style.id }) {
            Button("Delete Style", role: .destructive) {
                store.value.appRules.removeAll { $0.styleID == style.id }
                if store.value.defaultStyleID == style.id { store.value.defaultStyleID = DictationStyle.natural.id }
                store.value.styles.removeAll { $0.id == style.id }
            }
        }
    }

    private func runningApps() -> [NSRunningApplication] {
        let known = Set(store.value.appRules.filter { $0.kind == .app }.map(\.match))
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !known.contains($0.bundleIdentifier ?? "") && $0.bundleIdentifier != nil }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    private func add(_ app: NSRunningApplication) {
        guard let bundle = app.bundleIdentifier else { return }
        store.value.appRules.insert(
            AppRule(kind: .app, match: bundle, label: app.localizedName ?? bundle, styleID: store.value.defaultStyleID),
            at: 0
        )
    }

    private func addWebsite() {
        let name = website.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        store.value.appRules.insert(AppRule(kind: .website, match: name, label: name, styleID: store.value.defaultStyleID), at: 0)
        website = ""
    }

}

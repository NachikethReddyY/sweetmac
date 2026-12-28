import SwiftUI

struct StudioView: View {
  private enum Part: String, CaseIterable { case layout = "Layout", plugins = "Plugins", build = "Build" }
  @AppStorage("studioPart") private var part = Part.layout.rawValue
  @ObservedObject private var store = PluginStore.shared
  @State private var reviewing: Plugin?
  @State private var target: String?
  var inIslandSettings = false

  var body: some View {
    VStack(spacing: 12) {
      Picker("Studio", selection: $part) {
        ForEach(Part.allCases.filter { !inIslandSettings || $0 != .layout }, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
      }.pickerStyle(.segmented).labelsHidden().fixedSize()
      switch (inIslandSettings && part == Part.layout.rawValue) ? .plugins : Part(rawValue: part) ?? .layout {
      case .layout:
        NotchLayoutEditor()
      case .plugins:
        PluginLibraryView(
          store: store, review: { reviewing = $0 },
          change: { plugin in
            target = plugin.id
            part = Part.build.rawValue
          })
      case .build:
        BuildView(store: store, target: $target, review: { reviewing = $0 })
      }
    }
    .onAppear {
      if inIslandSettings && part == Part.layout.rawValue { part = Part.plugins.rawValue }
      store.reload()
    }
    .sheet(item: $reviewing) { plugin in PluginReview(store: store, plugin: plugin) }
  }
}

private struct PluginLibraryView: View {
  @ObservedObject var store: PluginStore
  let review: (Plugin) -> Void
  let change: (Plugin) -> Void
  @State private var deleting: Plugin?

  var body: some View {
    Form {
      Section("On this Mac") {
        if store.plugins.isEmpty {
          Text("No plugins yet. Add one below, or describe your own under Build.").foregroundStyle(.secondary)
        }
        ForEach(store.plugins) { plugin in
          HStack(spacing: 10) {
            Image(systemName: plugin.manifest.symbol ?? "puzzlepiece.extension").frame(width: 24).font(.title3)
            VStack(alignment: .leading) {
              Text(plugin.manifest.name)
              Text(store.changed(plugin) ? "Changed since you allowed it. Read it again." : plugin.manifest.summary ?? "")
                .font(.caption).foregroundStyle(store.changed(plugin) ? .orange : .secondary)
            }
            Spacer()
            if store.isOn(plugin) {
              Button("Turn Off") { store.turnOff(plugin) }
            } else {
              Button("Review & Turn On") { review(plugin) }
            }
            Menu {
              Button("Read the Code") { review(plugin) }
              Button("Change with an Agent") { change(plugin) }
              Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([plugin.folder]) }
              Divider()
              Button("Move to Trash…", role: .destructive) { deleting = plugin }
            } label: {
              Image(systemName: "ellipsis")
            }.menuStyle(.button).menuIndicator(.hidden).fixedSize()
          }
        }
      }
      let more = PluginStarter.all.filter { starter in !store.plugins.contains { $0.id == starter.id } }
      if !more.isEmpty {
        Section("Library") {
          ForEach(more) { starter in
            HStack(spacing: 10) {
              Image(systemName: starter.manifest.symbol ?? "puzzlepiece.extension").frame(width: 24).font(.title3)
              VStack(alignment: .leading) {
                Text(starter.manifest.name)
                Text(starter.manifest.summary ?? "").font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              Button("Add") { store.add(starter) }
            }
          }
        }
      }
    }
    .formStyle(.grouped)
    .confirmationDialog(
      "Move \(deleting?.manifest.name ?? "plugin") to the Trash?",
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    ) {
      Button("Move to Trash", role: .destructive) { if let deleting { store.delete(deleting) } }
    }
  }
}

/// The whole of a plugin's code, and the only way to turn it on.
private struct PluginReview: View {
  @ObservedObject var store: PluginStore
  let plugin: Plugin
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(plugin.manifest.name).font(.title3.weight(.semibold))
      Text("Once on, this runs on your Mac with the same access you have. Turn it on only if you’re happy with what it does.")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          ForEach(PluginStore.files(plugin.folder) ?? [], id: \.self) { path in
            VStack(alignment: .leading, spacing: 4) {
              Text(path).font(.caption.weight(.bold)).foregroundStyle(.secondary)
              Text((try? String(contentsOf: plugin.folder.appendingPathComponent(path), encoding: .utf8)) ?? "Not text.")
                .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            }
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
      }
      .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
      HStack {
        Spacer()
        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        if !store.isOn(plugin) {
          Button("Turn On") {
            store.turnOn(plugin)
            dismiss()
          }.buttonStyle(.borderedProminent)
        }
      }
    }
    .padding(20).frame(width: 600, height: 480)
  }
}

private struct BuildView: View {
  @ObservedObject var store: PluginStore
  @Binding var target: String?
  let review: (Plugin) -> Void
  @ObservedObject private var builder = PluginBuilder.shared
  @AppStorage("studioHarness") private var chosen = Harness.claude.rawValue
  @AppStorage("studioRequest") private var request = ""
  private let installed = Harness.installed

  private var harness: Harness? { installed.first { $0.rawValue == chosen } ?? installed.first }

  var body: some View {
    Form {
      if let harness {
        Section {
          LabeledContent("Agent") {
            HStack(spacing: 6) {
              ForEach(installed) { option in
                Button { chosen = option.rawValue } label: {
                  HStack(spacing: 6) {
                    AgentLogo(mark: option.mark, side: 14)
                    Text(option.rawValue)
                  }
                  .padding(.horizontal, 10).frame(height: 28)
                  .background(
                    option == harness ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05), in: Capsule())
                  .contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityAddTraits(option == harness ? .isSelected : [])
              }
            }
          }
          Picker("Work on", selection: $target) {
            Text("A new plugin").tag(String?.none)
            ForEach(store.plugins) { Text($0.manifest.name).tag(String?.some($0.id)) }
          }
          TextField(
            "What should it do?", text: $request,
            prompt: Text(target == nil ? "Show my next three GitHub review requests" : "What should change?"),
            axis: .vertical
          ).lineLimit(3...6)
          HStack {
            Spacer()
            if builder.running {
              ProgressView().controlSize(.small)
              Button("Stop", role: .destructive) { builder.stop() }
            } else {
              Button(target == nil ? "Build" : "Change") {
                builder.start(harness, request: request, plugin: target)
              }
              .buttonStyle(.borderedProminent)
              .disabled(request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
          }
        } footer: {
          Text(harness.limits + " It uses your own account with that agent, and your prompt goes to its provider.")
        }
      } else {
        Text("Install Claude Code, Codex or OpenCode to build plugins here.").foregroundStyle(.secondary)
      }
      if !builder.log.isEmpty {
        Section("Progress") {
          ScrollViewReader { scroll in
            ScrollView {
              Text(builder.log.joined(separator: "\n")).font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).id("log")
            }
            .frame(height: 170)
            .onChange(of: builder.log) { scroll.scrollTo("log", anchor: .bottom) }
          }
          if let plugin = store.plugins.first(where: { $0.id == builder.made }), !store.isOn(plugin) {
            Button("Review & Turn On \(plugin.manifest.name)") { review(plugin) }.buttonStyle(.borderedProminent)
          }
        }
      }
    }.formStyle(.grouped)
  }
}

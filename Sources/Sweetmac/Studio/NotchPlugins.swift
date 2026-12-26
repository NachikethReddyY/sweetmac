import SwiftUI

/// The notch's page of plugin cards, side by side.
struct PluginsPage: View {
  @ObservedObject private var store = PluginStore.shared

  var body: some View {
    if store.on.isEmpty {
      VStack(spacing: 8) {
        Text("No plugins are on").font(.system(size: 13, weight: .semibold))
        NotchPill(title: "Open Studio") {
          NotchController.shared.perform(NotchAction.studio)
        }
      }.frame(height: 146)
    } else {
      cards
    }
  }

  private var cards: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(alignment: .top, spacing: 8) {
        ForEach(store.on) { plugin in card(plugin) }
      }
    }.frame(height: 146)
  }

  private func card(_ plugin: Plugin) -> some View {
    let output = store.outputs[plugin.id]
    return VStack(alignment: .leading, spacing: 4) {
      Label(plugin.manifest.name, systemImage: plugin.manifest.symbol ?? "puzzlepiece.extension")
        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
      if let problem = store.problems[plugin.id] {
        Text(problem).font(.system(size: 10)).foregroundStyle(.red).lineLimit(6)
      } else if let output {
        Text(output.title).font(.system(size: 15, weight: .bold)).lineLimit(1)
        if let subtitle = output.subtitle {
          Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
        }
        ScrollView(showsIndicators: false) {
          VStack(spacing: 3) {
            ForEach(Array(output.rows.enumerated()), id: \.offset) { _, row in line(row) }
          }
        }
        if !output.actions.isEmpty {
          HStack(spacing: 4) {
            ForEach(Array(output.actions.enumerated()), id: \.offset) { _, action in
              NotchPill(title: action.title, height: 22) { store.run(plugin, argument: action.arg) }
            }
          }
        }
      } else {
        ProgressView().controlSize(.small)
      }
      Spacer(minLength: 0)
    }
    .padding(10).frame(width: 194, height: 146, alignment: .topLeading)
    .background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }

  private func line(_ row: PluginOutput.Row) -> some View {
    Button {
      // Web links only: a plugin's card shouldn't launch files or other apps' actions.
      if let url = row.url.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme) {
        NSWorkspace.shared.open(url)
      }
    } label: {
      HStack(spacing: 5) {
        if let symbol = row.symbol { Image(systemName: symbol).foregroundStyle(.secondary) }
        Text(row.label).lineLimit(1)
        Spacer(minLength: 4)
        if let value = row.value { Text(value).foregroundStyle(.secondary).monospacedDigit().lineLimit(1) }
      }.font(.system(size: 11)).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}

import SwiftUI

/// Sections for the Settings page.
struct HiddenIconsSettings: View {
  @ObservedObject var icons = HiddenIcons.shared

  var body: some View {
    Section("Hidden Menu Bar Icons") {
      Toggle(isOn: Binding(get: { icons.on }, set: icons.set)) {
        Text("Hide menu bar icons")
        Text("Adds a line and a chevron to the menu bar. Icons left of the line stay hidden until you click the chevron.")
      }
      if icons.on {
        if let problem = icons.problem {
          Label {
            Text(problem.title)
            Text(problem.fix).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          }
        }
        VStack(alignment: .leading, spacing: 10) {
          MenuBarSketch()
          Text("Hold ⌘ and drag an icon to the left of the line to hide it, or to the right of the chevron to keep it.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Picker("Hide again after", selection: $icons.hideAfter) {
          ForEach(HiddenIcons.delays, id: \.self) { Text($0 == 0 ? "Off" : "\($0) seconds").tag($0) }
        }
        Toggle("Start hidden", isOn: $icons.startHidden)
        LabeledContent(icons.hidden ? "Icons are hidden" : "Icons are shown") {
          Button(icons.hidden ? "Show Icons" : "Hide Icons", action: icons.toggle)
        }
        if HiddenIcons.inPieces {
          Text("On macOS 27, hidden icons move to the « button in the menu bar. Keep the line directly beside the chevron.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }
}

/// What goes on which side.
private struct MenuBarSketch: View {
  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      side("Hidden", ["cloud", "printer", "headphones"]).foregroundStyle(.secondary)
      Capsule().fill(.secondary).frame(width: 2, height: 18)
      Image(systemName: "chevron.right").fontWeight(.semibold).frame(height: 18)
      side("Always shown", ["wifi", "battery.75percent", "magnifyingglass"])
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
    .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Hidden icons, then the line, then the chevron, then icons that are always shown")
  }

  private func side(_ title: String, _ symbols: [String]) -> some View {
    VStack(spacing: 6) {
      HStack(spacing: 12) { ForEach(symbols, id: \.self) { Image(systemName: $0) } }.frame(height: 18)
      Text(title).font(.caption).foregroundStyle(.secondary)
    }
  }
}

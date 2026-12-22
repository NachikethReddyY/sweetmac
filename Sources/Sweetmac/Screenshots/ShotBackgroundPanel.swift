import SwiftUI

/// The sidebar that puts a capture on a background.
struct ShotBackgroundPanel: View {
  @ObservedObject var session: ShotSession
  @ObservedObject var presets = ShotBackdropPresets.shared
  @State private var isNaming = false
  @State private var name = ""
  @State private var isSliding = false

  private var backdrop: ShotBackdrop { session.document.backdrop }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        presetRow
        Button { session.setBackground(nil) } label: {
          Text("None")
            .font(.callout.weight(.medium))
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            .overlay(ring(backdrop.background == nil, radius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(backdrop.background == nil ? .isSelected : [])

        section("Gradients") {
          LazyVGrid(columns: columns(5), spacing: 7) {
            ForEach(ShotBackground.gradients) { item in
              swatch(item.id, title: item.name, radius: 7) {
                if let image = item.texture(side: 48) {
                  Image(decorative: image, scale: 1).resizable()
                }
              }
              .aspectRatio(1, contentMode: .fit)
            }
          }
        }
        section("Colors") {
          LazyVGrid(columns: columns(8), spacing: 6) {
            ForEach(ShotBackground.plain, id: \.self) { id in
              swatch(id, title: id == "clear" ? "Transparent" : id, radius: 10) {
                if let color = ShotBackground.color(id) {
                  Color(cgColor: color)
                } else {
                  Image(systemName: "circle.slash").resizable().foregroundStyle(.secondary)
                }
              }
              .aspectRatio(1, contentMode: .fit)
            }
          }
        }

        Divider()
        VStack(alignment: .leading, spacing: 10) {
          slider("Padding", \.padding, in: ShotBackdrop.paddingRange) { "\(Int($0.rounded()))" }
          slider("Shadow", \.shadow, in: 0...1) { "\(Int(($0 * 100).rounded()))%" }
          slider("Corners", \.corners, in: ShotBackdrop.cornerRange) { "\(Int($0.rounded()))" }
          Picker("Style", selection: binding(\.frame)) {
            ForEach(ShotBackdrop.Frame.allCases) { Text($0.title).tag($0) }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .help("Border style")
          Picker("Canvas", selection: binding(\.ratio)) {
            ForEach(ShotBackdrop.Ratio.allCases) { Text($0.rawValue).tag($0) }
          }
        }
        .font(.callout)
        .controlSize(.small)
        .disabled(backdrop.background == nil)
      }
      .padding(14)
    }
    .frame(width: 228)
    .background(.background)
  }

  private var presetRow: some View {
    HStack(spacing: 6) {
      Menu {
        if presets.items.isEmpty { Text("No saved presets") }
        ForEach(presets.items) { preset in
          Button(preset.name) { session.setBackdrop(preset.backdrop) }
        }
        if !presets.items.isEmpty {
          Divider()
          Menu("Delete Preset") {
            ForEach(presets.items) { preset in
              Button(preset.name, role: .destructive) { presets.delete(preset.id) }
            }
          }
        }
      } label: {
        Text(presets.items.first { $0.backdrop == backdrop }?.name ?? "Presets")
      }
      Button {
        name = ""
        isNaming = true
      } label: {
        Image(systemName: "plus")
      }
      .buttonStyle(.borderless)
      .help("Save as preset")
      .accessibilityLabel("Save as preset")
      .disabled(backdrop.background == nil)
      .popover(isPresented: $isNaming, arrowEdge: .bottom) {
        HStack {
          TextField("Preset name", text: $name).frame(width: 150).onSubmit(savePreset)
          Button("Save", action: savePreset)
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(12)
      }
    }
  }

  private func savePreset() {
    presets.save(backdrop, name: name)
    isNaming = false
  }

  private func columns(_ count: Int) -> [GridItem] {
    Array(repeating: GridItem(.flexible(), spacing: 7), count: count)
  }

  private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      content()
    }
  }

  private func ring(_ isOn: Bool, radius: CGFloat) -> some View {
    RoundedRectangle(cornerRadius: radius + 2, style: .continuous)
      .strokeBorder(Color.accentColor, lineWidth: 2)
      .padding(-3)
      .opacity(isOn ? 1 : 0)
  }

  private func swatch(
    _ id: String, title: String, radius: CGFloat, @ViewBuilder fill: () -> some View
  ) -> some View {
    let isOn = backdrop.background == id
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return Button { session.setBackground(id) } label: {
      fill()
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.15), lineWidth: 0.5))
        .overlay(ring(isOn, radius: radius))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(title)
    .accessibilityLabel(title)
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }

  private func binding<Value>(_ path: WritableKeyPath<ShotBackdrop, Value>) -> Binding<Value> {
    Binding {
      backdrop[keyPath: path]
    } set: { value in
      var next = backdrop
      next[keyPath: path] = value
      session.setBackdrop(next, live: isSliding)
    }
  }

  private func slider(
    _ title: String, _ path: WritableKeyPath<ShotBackdrop, CGFloat>,
    in range: ClosedRange<CGFloat>, label: (CGFloat) -> String
  ) -> some View {
    VStack(spacing: 2) {
      HStack {
        Text(title)
        Spacer()
        Text(label(backdrop[keyPath: path])).monospacedDigit().foregroundStyle(.secondary)
      }
      Slider(value: binding(path), in: range) {
        Text(title)
      } onEditingChanged: { editing in
        // One drag is one undo step.
        isSliding = editing
        if !editing { session.commitDraft() }
      }
      .labelsHidden()
    }
  }
}

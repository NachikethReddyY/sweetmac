import SwiftUI

struct DockShelfSettings: View {
  @ObservedObject var store: DockShelfStore = .shared
  @AppStorage(DockPeek.windowsKey) private var peekWindows = true
  @AppStorage(DockPeek.foldersKey) private var peekFolders = true
  @AppStorage(DockPeek.hideKey) private var clickHides = false

  var body: some View {
    Form {
      ForEach(DockSide.allCases, id: \.self) { side in
        Section {
          ForEach(store.config[side]) { widget in DockWidgetRow(store: store, side: side, widget: widget) }
          Menu("Add Widget") {
            ForEach(DockWidgetKind.offered) { kind in
              Button(kind.title, systemImage: kind.symbol) {
                store.config[side].append(DockWidget(kind: kind))
              }
            }
          }
        } header: {
          Text(side == .left ? "Left of the Dock" : "Right of the Dock")
        }
      }
      PlayerSettings(store: store)
      if store.config.hasStack { StackSettings(store: store) }
      if store.config.hasDesktops { DesktopSettings() }
      Section {
        Toggle("Window previews on Dock icons", isOn: $peekWindows)
        Toggle("File list on Dock folders", isOn: $peekFolders)
        Toggle("Click the front app’s icon to hide it", isOn: $clickHides)
      } header: {
        Text("Pointing at the Dock")
      } footer: {
        Text("Needs Accessibility. Previews also need Screen Recording for pictures; without it they list window names.")
      }
      Section("Life Stats") {
        Toggle(
          "Show age and life progress",
          isOn: Binding(
            get: { store.config.birthday != nil },
            set: { store.config.birthday = $0 ? Calendar.current.date(byAdding: .year, value: -25, to: Date()) : nil }))
        if let birthday = store.config.birthday {
          DatePicker(
            "Birthday", selection: Binding(get: { birthday }, set: { store.config.birthday = $0 }),
            in: ...Date(), displayedComponents: .date)
          Stepper("Life expectancy: \(store.config.lifeYears) years", value: $store.config.lifeYears, in: 40...120)
        }
      }
      Section {
        Toggle(
          "Separate sections",
          isOn: Binding(get: { store.config.separate ?? true }, set: { store.config.separate = $0 }))
        LabeledContent("Space beside the Dock") {
          Slider(value: $store.config.gap, in: 0...120).frame(width: 200)
        }
        Button("Restore Default Layout") {
          store.config.left = DockConfig().left
          store.config.right = DockConfig().right
        }
      } header: {
        Text("Layout")
      } footer: {
        Text("Allow Accessibility in Permissions so Sweetmac can measure the Dock. Without it the width is estimated.")
      }
    }.formStyle(.grouped)
  }
}

private struct DockWidgetRow: View {
  @ObservedObject var store: DockShelfStore
  let side: DockSide
  let widget: DockWidget
  /// Only applied on Return or Apply, so a half-typed command never runs.
  @State private var command: String

  init(store: DockShelfStore, side: DockSide, widget: DockWidget) {
    self.store = store
    self.side = side
    self.widget = widget
    _command = State(initialValue: widget.command ?? "")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label(widget.kind.title, systemImage: widget.kind.symbol)
        Spacer()
        button("chevron.up", "Move left") { move(-1) }.disabled(index == 0)
        button("chevron.down", "Move right") { move(1) }.disabled(index == store.config[side].count - 1)
        button("arrow.left.arrow.right", "Move to the other side") {
          let other: DockSide = side == .left ? .right : .left
          store.config[side].removeAll { $0.id == widget.id }
          store.config[other].append(widget)
        }
        button("trash", "Remove widget") { store.config[side].removeAll { $0.id == widget.id } }
      }
      if widget.kind == .folder {
        HStack {
          Text(widget.folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "No folder chosen")
            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          Spacer()
          Button("Choose…", action: chooseFolder)
        }
      }
      if widget.kind == .system {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), alignment: .leading)], alignment: .leading, spacing: 6) {
          ForEach(SystemMetric.allCases) { metric in
            Toggle(
              metric.rawValue,
              isOn: Binding(
                get: { widget.hiddenMetrics?.contains(metric.rawValue) != true },
                set: { on in
                  update {
                    var hidden = Set($0.hiddenMetrics ?? [])
                    if on { hidden.remove(metric.rawValue) } else { hidden.insert(metric.rawValue) }
                    $0.hiddenMetrics = hidden.sorted()
                  }
                })
            ).toggleStyle(.checkbox)
          }
        }
        Text("One dial has CPU on top, GPU below and memory inside. The other has battery on top and disk below; battery turns green when plugged in. Swap appears only when in use. Click a figure to see which apps are using it.")
          .font(.caption).foregroundStyle(.secondary)
      }
      if widget.kind == .command {
        HStack {
          TextField("Command", text: $command, prompt: Text("uptime"))
            .font(.body.monospaced()).labelsHidden().onSubmit(apply)
          Button("Apply", action: apply).disabled(command == (widget.command ?? ""))
        }
        Picker("Run every", selection: Binding(get: { widget.interval ?? 30 }, set: { value in update { $0.interval = value } })) {
          Text("5 seconds").tag(5)
          Text("30 seconds").tag(30)
          Text("5 minutes").tag(300)
          Text("1 hour").tag(3600)
        }
        Text("Runs in zsh with your account’s access. The shelf shows the first four lines.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  private var index: Int { store.config[side].firstIndex { $0.id == widget.id } ?? 0 }

  private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
    Button(label, systemImage: symbol, action: action)
      .labelStyle(.iconOnly).buttonStyle(.borderless).help(label)
  }

  private func move(_ step: Int) {
    let target = index + step
    guard store.config[side].indices.contains(target) else { return }
    store.config[side].swapAt(index, target)
  }

  private func update(_ change: (inout DockWidget) -> Void) {
    guard store.config[side].contains(where: { $0.id == widget.id }) else { return }
    change(&store.config[side][index])
  }

  private func apply() { update { $0.command = command } }

  private func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    if panel.runModal() == .OK, let url = panel.url { update { $0.folder = url.path } }
  }
}

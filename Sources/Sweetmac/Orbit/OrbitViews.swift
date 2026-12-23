import SwiftUI
import UniformTypeIdentifiers

/// Gathers the files of a drop, including pictures that come without one.
@MainActor private func files(from providers: [NSItemProvider], _ done: @escaping @MainActor ([URL]) -> Void) {
  Task {
    var urls: [URL] = []
    for provider in providers {
      if let url = await DockDrop.file(from: provider) { urls.append(url) }
    }
    done(urls)
  }
}

private struct OrbitSurface<S: Shape>: ViewModifier {
  let shape: S
  let glass: Bool
  let targeted: Bool

  func body(content: Content) -> some View {
    Group {
      if glass {
        content.widgetGlass(shape)
      } else {
        content.background(Color(white: 0.11), in: shape)
      }
    }
    .overlay(shape.fill(Color.accentColor.opacity(targeted ? 0.45 : 0)).allowsHitTesting(false))
    .overlay(shape.stroke(.white.opacity(targeted ? 0.7 : 0.16), lineWidth: 1).allowsHitTesting(false))
    .shadow(color: .black.opacity(0.35), radius: 9, y: 4)
  }
}

private struct OrbitTile: View {
  let item: OrbitItem
  let number: Int
  let glass: Bool
  let controller: OrbitController
  @State private var targeted = false
  @State private var hovering = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
    Button {
      controller.open(item, paste: NSEvent.modifierFlags.contains(.command))
    } label: {
      VStack(spacing: 4) {
        Image(nsImage: item.image).resizable().scaledToFit().frame(width: 38, height: 38)
        Text(item.name).font(.system(size: 10, weight: .medium)).lineLimit(1).truncationMode(.middle)
          .padding(.horizontal, 5)
      }
      .frame(width: OrbitGeometry.tile, height: OrbitGeometry.tile)
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .modifier(OrbitSurface(shape: shape, glass: glass, targeted: targeted))
    .scaleEffect(targeted || hovering ? 1.08 : 1)
    .animation(.spring(duration: 0.18), value: targeted || hovering)
    .onHover { hovering = $0 }
    .help(number <= 9 ? "\(item.name) — press \(number), ⌘ to paste" : item.name)
    .contextMenu {
      Button("Paste Clipboard Here") { controller.open(item, paste: true) }
      if !item.path.isEmpty, item.kind != .shortcut {
        Button("Show in Finder") {
          controller.hide()
          NSWorkspace.shared.activateFileViewerSelecting([item.url])
        }
      }
      Button("Remove from Orbit") {
        controller.store.remove(item.id)
        controller.hide()
      }
    }
    .onDrop(of: DockDrop.types, isTargeted: $targeted) { providers in
      let copy = NSEvent.modifierFlags.contains(.option)
      files(from: providers) { controller.deliver($0, to: item, copy: copy) }
      return true
    }
  }
}

/// The middle: set files down here, then drag them all out together.
private struct OrbitHold: View {
  @ObservedObject var store: OrbitStore
  let glass: Bool
  let close: () -> Void
  @State private var targeted = false
  private let id = UUID()

  var body: some View {
    VStack(spacing: 3) {
      if let first = store.hold.first {
        Image(nsImage: NSWorkspace.shared.icon(forFile: first.path)).resizable().scaledToFit()
          .frame(width: 40, height: 40)
        Text(OrbitController.count(store.hold.count)).font(.system(size: 11, weight: .semibold))
        Text("Drag out").font(.system(size: 9)).foregroundStyle(.secondary)
      } else {
        Image(systemName: "tray.and.arrow.down").font(.system(size: 22, weight: .medium))
        Text("Hold").font(.system(size: 11, weight: .semibold))
      }
    }
    .frame(width: 102, height: 102)
    .overlay {
      if !store.hold.isEmpty {
        FileDrag(
          urls: store.hold, id: id, dragType: "com.sweetmac.orbit", select: {},
          copy: {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(store.hold as [NSURL])
            close()
          }, currentURLs: { store.hold },
          picture: {
            let image = NSWorkspace.shared.icon(forFile: store.hold.first?.path ?? "/")
            image.size = NSSize(width: 56, height: 56)
            return image
          }, keepsWindow: true)
      }
    }
    .modifier(OrbitSurface(shape: Circle(), glass: glass, targeted: targeted))
    .help("Drop files to hold them. Double-click to copy them.")
    .contextMenu {
      if !store.hold.isEmpty {
        ForEach(store.hold, id: \.self) { url in
          Button("Remove \(url.lastPathComponent)") { store.hold.removeAll { $0 == url } }
        }
        Divider()
        Button("Show in Finder") {
          close()
          NSWorkspace.shared.activateFileViewerSelecting(store.hold)
        }
        Button("Empty the Hold") { store.hold = [] }
      }
    }
    .onDrop(of: DockDrop.types, isTargeted: $targeted) { providers in
      files(from: providers) { store.keep($0) }
      return true
    }
  }
}

struct OrbitDial: View {
  let controller: OrbitController
  @ObservedObject var store: OrbitStore
  let scale: CGFloat
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var open = false

  var body: some View {
    let count = store.items.count
    ZStack {
      ForEach(Array(store.items.enumerated()), id: \.element.id) { index, item in
        OrbitTile(item: item, number: index + 1, glass: controller.glass, controller: controller)
          .offset(open || reduceMotion ? OrbitGeometry.offset(index, of: count) : .zero)
      }
      OrbitHold(store: store, glass: controller.glass, close: controller.hide)
    }
    .opacity(open || reduceMotion ? 1 : 0)
    .frame(width: OrbitGeometry.side(count: count), height: OrbitGeometry.side(count: count))
    .scaleEffect(scale)
    .frame(width: OrbitGeometry.side(count: count) * scale, height: OrbitGeometry.side(count: count) * scale)
    .foregroundStyle(.white)
    .environment(\.colorScheme, .dark)
    .onAppear { withAnimation(.spring(duration: 0.26, bounce: 0.2)) { open = true } }
  }
}

struct OrbitNotice: View {
  let text: String
  let undo: (() -> Void)?

  var body: some View {
    HStack(spacing: 10) {
      Text(text).font(.system(size: 13, weight: .medium)).lineLimit(2)
      if let undo { Button("Undo", action: undo).secondaryAction().controlSize(.small) }
    }
    .padding(.horizontal, 16).padding(.vertical, 10)
    .frame(maxWidth: 420)
    .foregroundStyle(.white)
    .background(Color(white: 0.11), in: Capsule())
    .fixedSize()
  }
}

struct OrbitSettings: View {
  @ObservedObject var controller: OrbitController
  @ObservedObject var store: OrbitStore
  @State private var shortcuts: [String] = []
  @State private var targeted = false

  @MainActor init() {
    controller = .shared
    store = OrbitController.shared.store
  }

  private var full: Bool { store.items.count >= OrbitStore.limit }

  var body: some View {
    Form {
      if let problem = controller.problem {
        Section { Text(problem).foregroundStyle(.red) }
      }
      Section {
        LabeledContent("Show Orbit") {
          KeyRecorder(label: controller.shortcut.label, register: controller.register)
        }
        Picker("Shake the pointer", selection: $controller.shake) {
          ForEach(OrbitShake.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        if controller.shake != .off {
          Picker("Sensitivity", selection: $controller.sensitivity) {
            ForEach(OrbitSensitivity.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.segmented)
        }
      } header: {
        Text("Summon")
      } footer: {
        Text("A shake with one picture or film opens the converter’s wheel instead, while that is on.")
      }
      Section {
        ForEach(store.items) { item in
          HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
              .draggable(item.id.uuidString)
            Image(nsImage: item.image).resizable().scaledToFit().frame(width: 18, height: 18)
              .padding(3)
              .background(
                item.icon == nil && [.shortcut, .airdrop, .trash].contains(item.kind) ? Color.gray : .clear,
                in: .rect(cornerRadius: 6))
            TextField("Name", text: name(item.id)).labelsHidden()
            Button("Choose Icon", systemImage: "photo") { chooseIcon(item.id) }
              .labelStyle(.iconOnly).buttonStyle(.borderless).help("Choose a picture for this destination")
            Button("Remove", systemImage: "minus.circle") { store.remove(item.id) }
              .labelStyle(.iconOnly).buttonStyle(.borderless)
          }
          .dropDestination(for: String.self) { dragged, _ in store.move(dragged.first, to: item.id) }
        }
        HStack {
          Button("Add…", action: choose).disabled(full)
          Menu("Add Shortcut") {
            ForEach(shortcuts, id: \.self) { title in
              Button(title) { store.add(OrbitItem(kind: .shortcut, path: title, name: title)) }
            }
          }.disabled(full || shortcuts.isEmpty).fixedSize()
          Spacer()
          Button("AirDrop") { store.add(.airDrop) }.disabled(full)
          Button("Trash") { store.add(.trash) }.disabled(full)
        }
      } header: {
        Text("Destinations · \(store.items.count) of \(OrbitStore.limit)")
      } footer: {
        Text("Drag to reorder. Drop folders, apps or scripts here to pin them.")
      }
      .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
        files(from: providers) { $0.forEach { store.add(.pinning($0)) } }
        return true
      }
      Section("Look") {
        Picker("Style", selection: $controller.glass) {
          Text("Matte").tag(false)
          Text("Glass").tag(true)
        }.pickerStyle(.segmented)
        LabeledContent("Size") { Slider(value: $controller.scale, in: 0.8...1.35) }
      }
      Section("In Orbit") {
        LabeledContent("Open", value: "Click or 1–9")
        LabeledContent("Move files to a folder", value: "Drop them on it")
        LabeledContent("Copy instead", value: "Hold ⌥")
        LabeledContent("Paste the clipboard there", value: "⌘-click")
        LabeledContent("Gather files", value: "Drop in the middle")
      }
    }
    .formStyle(.grouped)
    .task { shortcuts = await Self.installedShortcuts() }
  }

  private func name(_ id: UUID) -> Binding<String> {
    Binding(
      get: { store.items.first { $0.id == id }?.name ?? "" },
      set: { value in
        if let index = store.items.firstIndex(where: { $0.id == id }) { store.items[index].name = value }
      })
  }

  private func choose() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = true
    panel.prompt = "Pin"
    panel.message = "Choose folders, apps, files or scripts to keep in Orbit."
    guard panel.runModal() == .OK else { return }
    panel.urls.forEach { store.add(.pinning($0)) }
  }

  private func chooseIcon(_ id: UUID) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.prompt = "Use as Icon"
    guard panel.runModal() == .OK, let url = panel.url,
      let index = store.items.firstIndex(where: { $0.id == id })
    else { return }
    store.items[index].icon = url.path
  }

  private static func installedShortcuts() async -> [String] {
    await Task.detached {
      let process = Process()
      let output = Pipe()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
      process.arguments = ["list"]
      process.standardOutput = output
      process.standardError = FileHandle.nullDevice
      guard (try? process.run()) != nil else { return [] }
      let data = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).sorted()
    }.value
  }
}

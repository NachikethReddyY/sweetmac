import SwiftUI

struct Shelf: View {
  @ObservedObject var history: History
  let choose: (Clip) -> Void
  @State private var today = Date()
  @State private var displayed = 20
  @State private var editing: String?
  @State private var target: String?
  private let dragType = "com.nachikethreddyy.sweetmac.clip"
  private var expanded: Bool { searching || !history.query.isEmpty }
  @State private var adding = false
  @State private var name = ""
  @State private var searching = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let colors: [Color] = [.red, .orange, .blue, .green, .purple]

  var body: some View {
    let results = history.visible
    let page = results.prefix(displayed)
    let prefetch = page.dropLast(5).last?.id
    VStack(spacing: 4) {
      HStack(spacing: 12) {
        SearchBar(history: history, active: $searching).zIndex(2)
        tab(nil, .clear)
        if !history.collections.isEmpty {
          ViewThatFits(in: .horizontal) {
            collectionTabs.fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal, showsIndicators: false) { collectionTabs }
          }
        }
        if !expanded {
          Button {
            editing = nil
            name = ""
            adding = true
          } label: {
            Image(systemName: "plus")
          }
          .accessibilityLabel("New collection").help("New collection")
          .popover(isPresented: $adding) {
            HStack {
              TextField("Collection name", text: $name).frame(width: 160)
              Button(editing == nil ? "Create" : "Rename") {
                let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if let editing {
                  history.editTab(editing, to: title)
                } else {
                  history.collections.append(title)
                }
                history.query = ""
                history.group = title
                adding = false
              }.keyboardShortcut(.defaultAction)
                .disabled(
                  name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || history.collections.contains(
                      name.trimmingCharacters(in: .whitespacesAndNewlines))
                )
            }.padding()
          }
        }
      }
      .font(.system(size: 13, weight: .medium)).buttonStyle(.plain).frame(height: 52)
      .frame(maxWidth:.infinity)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: history.collections)
      .zIndex(2)
      .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.1), value: expanded)
      if results.isEmpty {
        ContentUnavailableView {
          Label(
            history.query.isEmpty ? (history.group ?? "Clipboard history") : "No matches",
            systemImage: history.query.isEmpty ? "doc.on.clipboard" : "magnifyingglass")
        } description: {
          Text(
            !history.query.isEmpty
              ? "Try another search."
              : history.group != nil
                ? "Right-click a clipboard card to move it here."
                : history.paused
                  ? "Resume capture from the menu bar."
                  : "Copy text, links, images or files to see them here.")
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollViewReader { proxy in
          ScrollView(.horizontal, showsIndicators: false) {
            // Include the focus ring and shadow in each scroll target.
            LazyHStack(spacing: 0) {
              ForEach(ShelfEntry.entries(Array(page), now: today)) { entry in
                Group {
                  switch entry {
                  case .day(let date): ShelfDay(date: date)
                  case .clip(let clip):
                    clipView(clip).onAppear {
                      if clip.id == prefetch && displayed < results.count { displayed += 20 }
                    }
                  }
                }
                .padding(.horizontal, 11)
              }
              if displayed < results.count {
                ProgressView("Loading history…")
                  .frame(width: 166, height: 236)
                  .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
                  .padding(.horizontal, 11)
                  .task(id: displayed) {
                    if displayed < results.count { displayed += 20 }
                  }
              }
            }
          }
          .padding(.horizontal, 11)
          .onChange(of: history.selected) { _, id in
            if let id {
              if let index = results.firstIndex(where: { $0.id == id }), index >= displayed {
                displayed = index + 20
              }
              withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { proxy.scrollTo(ShelfEntry.ID.clip(id)) }
            }
          }
        }
      }
    }
    .padding(.bottom, 14)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26))
    .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(.white.opacity(0.35)))
    .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = Date() }
    .onChange(of: history.group) { _, _ in displayed = 20 }
    .onChange(of: history.query) { _, _ in displayed = 20 }
    .onChange(of: results.map(\.id)) { _, ids in
      history.selection.reconcile(ids)
    }

  }

  private func clipView(_ clip: Clip) -> some View {
    let batch = history.batch(for: clip)
    let count = batch.count
    return Card(clip: clip)
      .overlay {
        if history.selection.ids.contains(clip.id) {
          RoundedRectangle(cornerRadius: 18).inset(by: -4)
            .stroke(Color.blue, lineWidth: 3)
        }
      }
      .modifier(ClipDrag(clip: clip, batch: batch, dragType: dragType, reduceMotion: reduceMotion,
                         select: { history.select(clip.id, modifiers: NSEvent.modifierFlags) }, copy: { choose(clip) }))
      .contextMenu {
        Button(count == 1 ? "Copy" : "Copy \(count) Items") { choose(clip) }
        if count == 1, let index = clip.index, !index.text.isEmpty {
          Button("Copy Recognized Text") {
            choose(
              Clip(payload: .text(index.text), source: clip.source, icon: clip.icon))
          }
        }
        Menu("Move to Collection") {
          ForEach(history.collections, id: \.self) { title in
            Button(title) { assign(clip, title) }
          }
          if batch.contains(where: { $0.collection != nil }) {
            Button("Remove from Collection") { assign(clip, nil) }
          }
        }
        Button(count == 1 ? "Delete" : "Delete \(count) Items", role: .destructive) {
          let ids = Set(batch.map(\.id))
          history.clips.removeAll { ids.contains($0.id) }
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(
        history.selection.ids.contains(clip.id) ? [.isButton, .isSelected] : .isButton
      )
      .accessibilityHint("Copy to the clipboard")
      .accessibilityAction { choose(clip) }
  }

  func assign(_ clip: Clip, _ title: String?) {
    history.assign(Set(history.batch(for: clip).map(\.id)), to: title)
  }

  private var collectionTabs: some View {
    HStack(spacing: 4) {
      ForEach(Array(history.collections.enumerated()), id: \.element) { i, title in
        tab(title, colors[(history.colors[title] ?? i) % colors.count])
          .contextMenu {
            Button("Rename…") {
              editing = title
              name = title
              adding = true
            }
            Menu("Color") {
              ForEach(
                Array(["Red", "Orange", "Blue", "Green", "Purple"].enumerated()), id: \.offset
              ) { index, color in
                Button(color) { history.colors[title] = index }
              }
            }
            Button("Move Left") { history.collections.swapAt(i, i - 1) }.disabled(i == 0)
            Button("Move Right") { history.collections.swapAt(i, i + 1) }.disabled(
              i + 1 == history.collections.count)
            Button("Remove Tab", role: .destructive) { history.editTab(title, to: nil) }
          }
      }
    }
  }

  func tab(_ title: String?, _ color: Color) -> some View {
    Button {
      history.group = title
      history.query = ""
      history.selected = history.visible.first?.id
      searching = false
    } label: {
      HStack(spacing: 5) {
        if title == nil {
          Image(systemName: "clock.arrow.circlepath")
        } else {
          Circle().fill(color).frame(width: 11, height: 11)
        }
        if !expanded { Text(title ?? "Clipboard").lineLimit(1).transition(.opacity) }
      }.padding(.horizontal, 10).padding(.vertical, 6)
        .background(.primary.opacity(history.group == title ? 0.12 : 0), in: Capsule())
    }
    .help(title ?? "Clipboard")
    .accessibilityLabel(title ?? "Clipboard")
    .scaleEffect(target != nil && target == title && !reduceMotion ? 1.12 : 1)
    .animation(reduceMotion ? nil : .spring(duration: 0.22), value: target)
    .onDrop(
      of: [dragType],
      isTargeted: Binding(
        get: { target == title && title != nil },
        set: { target = $0 ? title : nil })
    ) { providers in
      guard let provider = providers.first else { return false }
      provider.loadDataRepresentation(forTypeIdentifier: dragType) { data, _ in
        guard let data, let id = UUID(uuidString: String(decoding: data, as: UTF8.self)) else {
          return
        }
        DispatchQueue.main.async {
          if let clip = history.clips.first(where: { $0.id == id }) { assign(clip, title) }
        }
      }
      return true
    }
  }
}

extension Notification.Name { static let searchShelf = Notification.Name("SearchShelf") }

struct Card: View {
  let clip: Clip
  @State private var hovering = false

  var tint: Color {
    switch clip.label {
    case "Link": return Color(red: 0.04, green: 0.61, blue: 0.3)
    case "Image": return Color(red: 0.94, green: 0.16, blue: 0.26)
    case "Text": return Color(red: 0, green: 0.44, blue: 0.91)
    default: return .indigo
    }
  }

  var body: some View {
    let palette = IconPalette(icon: clip.icon, fallback: tint)
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 1) {
          Text(clip.label + " · " + clip.source).font(.headline).lineLimit(1)
          Text(clip.date, format: .dateTime.hour().minute()).font(.caption)
        }
        Spacer()
        if let icon = clip.icon {
          Image(nsImage: icon).resizable().frame(width: 64, height: 64).help(clip.source)
        } else {
          Image(systemName: "doc.on.clipboard").font(.title)
        }
      }.padding(.leading, 13).padding(.trailing, -6).frame(width: 236, height: 52).clipped()
        .foregroundStyle(palette.foreground).background(palette.fill)
      preview.frame(width: 236, height: 184).clipped()
    }
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 15))
    .shadow(color: .black.opacity(hovering ? 0.18 : 0.09), radius: 5, y: 3)
    .onHover { hovering = $0 }
    .help("Double-click to copy • Right-click for options")
  }

  @ViewBuilder var preview: some View {
    switch PreviewPrivacy.classify(clip) {
    case .checking:
      Label("Checking image…", systemImage: "viewfinder").foregroundStyle(.secondary)
    case .hidden:
      VStack(spacing: 10) {
        Image(systemName: "eye.slash.fill").font(.title2)
        Text("Private preview").font(.headline)
        Text("Copy or paste to use").font(.caption)
      }.foregroundStyle(.secondary)
    case .visible: contentPreview
    }
  }

  @ViewBuilder private var contentPreview: some View {
    switch clip.payload {
    case .text(let value):
      VStack(alignment: .leading, spacing: 8) {
        if clip.label == "Link", let host = URL(string: value)?.host {
          Label(host, systemImage: "link").font(.headline).lineLimit(1)
        }
        Text(String(value.prefix(600))).font(.system(size: 14)).frame(
          maxWidth: .infinity, alignment: .leading)
        Spacer(minLength: 0)
        Text("\(value.count) characters").font(.caption).foregroundStyle(.secondary).frame(
          maxWidth: .infinity)
      }.padding(13)
    case .image(let data):
      if let image = Clip.thumbnail(data, pixels: 540) {
        Image(nsImage: image).resizable().scaledToFill()
          .frame(width: 236, height: 184).clipped()
          .overlay(alignment: .bottomLeading) {
            if let labels = clip.index?.labels, !labels.isEmpty {
              Text(labels.prefix(3).joined(separator: " · ")).font(.caption).lineLimit(1)
                .padding(6).background(.regularMaterial, in: Capsule()).padding(8)
            }
          }
      }
    case .files(let urls):
      VStack {
        if let file = urls.first {
          Image(nsImage: NSWorkspace.shared.icon(forFile: file.path)).resizable().frame(
            width: 96, height: 96)
        }
        Text(clip.payload.description).lineLimit(2).multilineTextAlignment(.center)
      }.padding()
    }
  }
}

private struct ClipDrag: ViewModifier {
  let clip: Clip
  let batch: [Clip]
  let dragType: String
  let reduceMotion: Bool
  let select: () -> Void
  let copy: () -> Void

  func body(content: Content) -> some View {
    if batch.count > 1 {
      content.overlay {
        FileDrag(urls: [], id: clip.id, dragType: dragType, select: select, copy: copy, batch: batch)
      }
    } else if case .files(let urls) = clip.payload {
      content.overlay {
        FileDrag(urls: urls, id: clip.id, dragType: dragType, select: select, copy: copy)
      }
    } else {
      content
        .onTapGesture(count: 2, perform: copy)
        .onTapGesture(perform: select)
        .onDrag {
          let provider = clip.payload.dragProvider()
          provider.registerDataRepresentation(
            forTypeIdentifier: dragType, visibility: .ownProcess
          ) { completion in
            completion(Data(clip.id.uuidString.utf8), nil)
            return nil
          }
          return provider
        } preview: {
          Card(clip: clip).scaleEffect(reduceMotion ? 1 : 0.84)
            .rotationEffect(.degrees(reduceMotion ? 0 : -5))
        }
    }
  }
}

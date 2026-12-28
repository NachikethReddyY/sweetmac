import ImageIO
import SwiftUI

struct ClipboardPage: View {
  @ObservedObject var history: History
  @Binding var preferences: Bool
  @State private var query = ""
  @State private var focus = 0
  @State private var kind = ""
  @State private var deleting: Clip?
  @State private var copied: UUID?

  var body: some View {
    VStack(spacing: 0) {
      Picker("Clipboard", selection: $preferences) {
        Text("History").tag(false)
        Text("Settings").tag(true)
      }.labelsHidden().pickerStyle(.segmented).frame(width: 230).padding(.vertical, 14)
      if history.storageError {
        Label(
          "Couldn’t save all changes. Check disk space and folder permissions.",
          systemImage: "exclamationmark.triangle"
        ).foregroundStyle(.orange)
      }
      if preferences { ClipboardSettings(history: history) } else { ProtectedHistory { browser } }
    }
  }

  private var browser: some View {
    let search = ClipSearch(query, sources: history.sources)
    let results = history.clips.filter {
      (kind.isEmpty || $0.label.hasPrefix(kind)) && search.matches($0)
    }
    return VStack(spacing: 10) {
      HStack(spacing: 12) {
        SearchField(
          text: $query, prompt: "Search copies, apps or text in images", focusRequest: focus
        )
        .background {
          Button("Find") { focus += 1 }.keyboardShortcut("f").opacity(0).accessibilityHidden(true)
        }
        Picker("Type", selection: $kind) {
          Text("All Types").tag("")
          Text("Images").tag("Image")
          Text("Links").tag("Link")
          Text("Text").tag("Text")
          Text("Files").tag("File")
        }.labelsHidden().frame(width: 112)
      }
      HStack {
        Text(results.count == 1 ? "1 item" : "\(results.count) items")
        Spacer()
        if history.paused {
          Label("Capture paused", systemImage: "pause.fill")
        } else {
          Text("Newest first")
        }
      }.font(.callout).foregroundStyle(.secondary)
      if results.isEmpty {
        ContentUnavailableView(
          history.clips.isEmpty ? "No copies yet" : "No matches",
          systemImage: history.clips.isEmpty ? "doc.on.clipboard" : "magnifyingglass",
          description: Text(
            history.clips.isEmpty
              ? "Copy text, links, images or files to see them here."
              : "Try a different search or type."))
      } else {
        List(results) { clip in
          HistoryRow(
            clip: clip, copied: copied == clip.id,
            copy: {
              guard clip.availablePayload != nil else {
                NSSound.beep()
                return
              }
              NotificationCenter.default.post(name: .copySaved, object: clip)
              copied = clip.id
            }, remove: { deleting = clip })
        }.listStyle(.inset).clipShape(RoundedRectangle(cornerRadius: 14))
          .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copied = nil }
          }
      }
    }.padding(.horizontal, 26).padding(.bottom, 20)
      .alert(
        "Delete this copy?",
        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
        presenting: deleting
      ) { clip in
        Button("Cancel", role: .cancel) {}
        Button("Delete", role: .destructive) { history.clips.removeAll { $0.id == clip.id } }
      } message: { _ in
        Text("This removes it from history and its collection. Original files stay in place.")
      }
  }
}

private struct HistoryRow: View {
  let clip: Clip
  let copied: Bool
  let copy: () -> Void
  let remove: () -> Void
  @State private var reveal = false

  var body: some View {
    let privacy = PreviewPrivacy.classify(clip)
    HStack(spacing: 12) {
      Group {
        if (privacy == .visible || reveal), clip.label == "Image",
          case .image(let data) = clip.availablePayload,
          let image = Clip.thumbnail(data, pixels: 144)
        {
          Image(nsImage: image).resizable().scaledToFill()
        } else {
          Image(
            systemName: privacy != .visible
              ? "lock"
              : clip.label == "Link" ? "link" : clip.label == "Text" ? "text.alignleft" : "doc"
          )
          .font(.title2).foregroundStyle(.blue)
        }
      }.frame(width: 56, height: 44).background(.blue.opacity(0.08)).clipShape(
        RoundedRectangle(cornerRadius: 8))
      VStack(alignment: .leading, spacing: 5) {
        Text(
          privacy == .checking ? "Analyzing image…" : privacy == .hidden ? privateSummary : title
        )
        .lineLimit(1).fontWeight(.medium)
        HStack(spacing: 5) {
          if let icon = clip.icon { Image(nsImage: icon).resizable().frame(width: 14, height: 14) }
          Text(clip.source)
          Text("· " + clip.label)
          if let group = clip.collection { Text("· " + group) }
        }.lineLimit(1).font(.callout).foregroundStyle(.secondary)
      }
      Spacer()
      Text(clip.date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
        .foregroundStyle(.secondary)
      Button(
        copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc", action: copy
      )
      .labelStyle(.iconOnly).buttonStyle(.borderless).help(copied ? "Copied" : "Copy")
      Menu {
        Button("Copy", action: copy)
        if clip.label == "Image", case .image(let data) = clip.availablePayload {
          if privacy == .hidden {
            Button(reveal ? "Hide Preview" : "Reveal Preview") { reveal.toggle() }
          }
          Button("Optimize and Show in Finder…") {
            ScreenshotController.shared.optimizeClipboardImage(data)
          }
        }
        SendToMenu(kind: SendKind(clip)) { clip.availablePayload }
        Button("Delete…", role: .destructive, action: remove)
      } label: {
        Image(systemName: "ellipsis.circle")
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(
        "More actions")
    }.padding(.vertical, 7).contentShape(Rectangle()).onTapGesture(count: 2, perform: copy)
      .onDisappear { reveal = false }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
        reveal = false
      }
  }

  private var privateSummary: String {
    guard clip.label == "Image", case .image(let data) = clip.availablePayload,
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { return "Private preview" }
    let containsText = clip.index?.text.isEmpty == false
    return "Private image · \(width) × \(height)" + (containsText ? " · contains text" : "")
  }

  private var title: String {
    if let index = clip.index {
      if !index.text.isEmpty { return String(index.text.prefix(200)) }
      if !index.labels.isEmpty { return index.labels.joined(separator: ", ") }
    }
    return clip.preview
  }
}

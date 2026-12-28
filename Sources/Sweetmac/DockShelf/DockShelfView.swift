import QuickLookThumbnailing
import SwiftUI

private struct Toned: ViewModifier {
  @EnvironmentObject private var hover: DockHover

  func body(content: Content) -> some View {
    content.foregroundStyle(hover.lightGlass ? Color.black : .white)
      .shadow(color: hover.lightGlass ? .clear : .black.opacity(0.4), radius: 1)
      .environment(\.colorScheme, hover.lightGlass ? .light : .dark)
  }
}

struct DockShelfView: View {
  let side: DockSide
  @ObservedObject var store: DockShelfStore
  var hover = DockHover()
  let customize: () -> Void

  private var separate: Bool { store.config.separate ?? true }
  @ObservedObject private var utilities = UtilityStore.shared
  @ObservedObject private var media = DockMedia.shared
  @ObservedObject private var activities = DockActivities.shared
  @ObservedObject private var stack = DockStack.shared
  @ObservedObject private var desktops = DesktopController.shared

  private func content(_ zoom: CGFloat) -> DockContent {
    DockContent(
      actions: DockAction.available(utilities).count, files: store.files.count,
      activities: activities.items.count, desktops: DesktopsWidget.width(desktops, zoom: zoom), zoom: zoom)
  }

  var body: some View {
    DockShelfFace(hover: hover) { size in
      // Everything is drawn for one height and scaled to the Dock's, as its icons are.
      let zoom = max(0.01, size.height / DockGeometry.designHeight)
      let widgets = DockLayout.shown(
        store.config[side], playing: media.audible, active: !activities.items.isEmpty,
        cards: !stack.pages.isEmpty)
      let compact = size.height < DockLayout.compactHeight
      let sections = DockLayout.sections(
        widgets, size: size, side: side, separate: separate, content: content(zoom))
      ZStack(alignment: .topLeading) {
        ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
          let shape = RoundedRectangle(
            cornerRadius: DockGeometry.cornerRadius(height: size.height), style: .continuous)
          Color.clear.modifier(DockBackground(shape: shape))
            .contentShape(shape)
            .contextMenu { shelfMenu }
            .frame(width: section.width, height: size.height)
            .offset(x: section.x)
        }
        Group {
          if separate {
            ZStack(alignment: .topLeading) {
              ForEach(Array(zip(widgets, sections)), id: \.0.id) { widget, section in
                slot(widget, width: section.width / zoom, compact: compact, zoom: zoom)
                  .modifier(Toned())
                  .contextMenu { shelfMenu(for: widget) }
                  .offset(x: section.x / zoom)
              }
            }
          } else {
            joined(widgets, compact: compact, zoom: zoom).modifier(Toned())
          }
        }
        .frame(width: size.width / zoom, height: DockGeometry.designHeight, alignment: .topLeading)
        .scaleEffect(zoom, anchor: .topLeading)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .environment(\.dockCompact, compact)
        .environment(\.dockZoom, zoom)
      }
      .animation(.spring(duration: 0.32, bounce: 0.12), value: media.audible)
      .animation(.spring(duration: 0.32, bounce: 0.12), value: stack.pages.isEmpty)
      .animation(.spring(duration: 0.32, bounce: 0.12), value: activities.items.count)
      .animation(.spring(duration: 0.32, bounce: 0.12), value: store.files.count)
      .animation(.spring(duration: 0.32, bounce: 0.12), value: content(1).desktops)
    }
    .environmentObject(hover)
    .environment(\.controlActiveState, .key)
  }

  @ViewBuilder private var shelfMenu: some View {
    Menu("Add Section") {
      ForEach(DockWidgetKind.offered) { kind in
        Button(kind.title, systemImage: kind.symbol) { store.config[side].append(DockWidget(kind: kind)) }
      }
    }
    Button("Customize Dock Shelf…", action: customize)
  }

  @ViewBuilder private func shelfMenu(for widget: DockWidget) -> some View {
    shelfMenu
    Button("Remove \(widget.kind.title)") { store.config[side].removeAll { $0.id == widget.id } }
  }

  /// One widget in the room it is given. A sized one shrinks to stay whole.
  @ViewBuilder private func slot(_ widget: DockWidget, width: CGFloat, compact: Bool, zoom: CGFloat) -> some View {
    if let natural = DockLayout.natural(widget, content: content(zoom), compact: compact) {
      DockWidgetView(widget: widget, store: store)
        .padding(.horizontal, 6)
        .frame(width: natural, height: DockGeometry.designHeight)
        .scaleEffect(min(1, width / natural))
        .frame(width: width, height: DockGeometry.designHeight)
        .contentShape(Rectangle())
    } else {
      DockWidgetView(widget: widget, store: store)
        .padding(.horizontal, 6)
        .frame(width: width, height: DockGeometry.designHeight)
        .modifier(SideClip())
        .contentShape(Rectangle())
    }
  }

  private func joined(_ widgets: [DockWidget], compact: Bool, zoom: CGFloat) -> some View {
    GeometryReader { space in
      let parts = DockLayout.sections(
        widgets.map { DockLayout.natural($0, content: content(zoom), compact: compact) }, width: space.size.width, spacing: 1,
        towardEnd: false)
      ZStack(alignment: .topLeading) {
        ForEach(Array(zip(widgets, parts).enumerated()), id: \.element.0.id) { index, pair in
          if index > 0 {
            Divider().frame(height: space.size.height - 20).offset(x: pair.1.x - 1, y: 10)
          }
          slot(pair.0, width: pair.1.width, compact: compact, zoom: zoom)
            .contextMenu { shelfMenu(for: pair.0) }
            .offset(x: pair.1.x)
        }
      }
    }
  }
}

/// The shelf sits at the bottom of its window, under the room for magnified items.
private struct DockShelfFace<Content: View>: View {
  @ObservedObject var hover: DockHover
  @ViewBuilder let content: (CGSize) -> Content

  var body: some View {
    GeometryReader { space in
      let size = CGSize(width: space.size.width, height: max(1, space.size.height - hover.headroom))
      content(size).frame(width: space.size.width, height: space.size.height, alignment: .bottom)
    }
  }
}

/// Clips at the sides but lets what is magnified rise out of the top.
private struct SideClip: ViewModifier {
  func body(content: Content) -> some View {
    content.mask(Rectangle().padding(.top, -240))
  }
}

/// macOS 26 draws the glass behind this view. Older versions get a frosted material.
private struct DockBackground: ViewModifier {
  @EnvironmentObject private var hover: DockHover
  let shape: RoundedRectangle

  func body(content: Content) -> some View {
    if #available(macOS 26, *) {
      content
    } else {
      content.background((hover.lightGlass ? Color.white : .black).opacity(0.26), in: shape)
        .background(.regularMaterial, in: shape).overlay(shape.strokeBorder(.primary.opacity(0.1)))
    }
  }
}

/// The one place that maps a widget's kind to what it draws.
struct DockWidgetView: View {
  let widget: DockWidget
  @ObservedObject var store: DockShelfStore
  @Environment(\.dockCompact) private var compact

  var body: some View {
    switch widget.kind {
    case .files: ShelvedFiles(store: store)
    case .screenshots: RecentFiles(title: "Screenshots") { DockFiles.screenshots(limit: 12) }
    case .downloads:
      RecentFiles(title: "Downloads") {
        DockFiles.recent(in: DockFiles.home.appendingPathComponent("Downloads"), limit: 12)
      }
    case .folder:
      if let path = widget.folder {
        RecentFiles(title: URL(fileURLWithPath: path).lastPathComponent) {
          DockFiles.recent(in: URL(fileURLWithPath: path), limit: 12)
        }.id(path)
      } else {
        DockHint(symbol: "folder", text: "Choose a folder in settings")
      }
    case .system:
      StatRow(hidden: Set(widget.hiddenMetrics ?? []))
    case .clock: ClockWidget()
    case .music: PlayerWidget()
    case .stack: StackWidget()
    case .calendar: CalendarWidget()
    case .actions: ActionsWidget()
    case .activities: ActivitiesWidget()
    case .desktops: DesktopsWidget()
    case .life: LifeWidget(birthday: store.config.birthday, years: store.config.lifeYears)
    case .command:
      if let command = widget.command, !command.isEmpty {
        CommandWidget(command: command, interval: widget.interval ?? 30)
          .id("\(command)\(widget.interval ?? 30)")
      } else {
        DockHint(symbol: "terminal", text: "Add a command in settings")
      }
    }
  }
}

private struct DockHint: View {
  let symbol: String
  let text: String
  var body: some View {
    Label(text, systemImage: symbol).font(.caption).foregroundStyle(.secondary).lineLimit(2)
  }
}

// MARK: - Files

private struct ShelvedFiles: View {
  @ObservedObject var store: DockShelfStore
  @State private var selection: Set<URL> = []
  @State private var targeted = false

  var body: some View {
    Group {
      if store.files.isEmpty {
        Image(systemName: "tray.and.arrow.down").font(.system(size: 20, weight: .medium))
          .foregroundStyle(.secondary)
          .help("Drop files here")
          .accessibilityLabel("File shelf, empty. Drop files here.")
      } else {
        FileStrip(
          urls: store.files, selection: $selection, remove: { store.remove($0) }, changed: { store.refresh() })
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.accentColor.opacity(targeted ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 12))
    .contentShape(Rectangle())
    .onDrop(of: DockDrop.types, isTargeted: $targeted) { providers in
      Task { @MainActor in
        var files: [URL] = []
        for provider in providers {
          if let file = await DockDrop.file(from: provider) { files.append(file) }
        }
        store.add(files)
      }
      return true
    }
    .contextMenu {
      Button("Clear Shelf") { store.clear() }.disabled(store.files.isEmpty)
    }
    .task {
      while !Task.isCancelled {
        store.refresh()
        try? await Task.sleep(for: .seconds(3))
      }
    }
  }
}

private struct RecentFiles: View {
  let title: String
  let load: @Sendable () -> [URL]
  @State private var urls: [URL] = []
  @State private var selection: Set<URL> = []

  var body: some View {
    Group {
      if urls.isEmpty {
        DockHint(symbol: "clock", text: "No \(title.lowercased()) yet")
      } else {
        FileStrip(urls: urls, selection: $selection)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .help(title)
    .task {
      while !Task.isCancelled {
        let load = load
        let found = await Task.detached(priority: .utility) { load() }.value
        if found != urls { urls = found }
        try? await Task.sleep(for: .seconds(4))
      }
    }
  }
}

/// Click selects, ⌘-click adds, double-click opens. Dragging copies; originals stay put.
private struct FileStrip: View {
  let urls: [URL]
  @Binding var selection: Set<URL>
  var remove: (([URL]) -> Void)?
  /// Looks again after a file was renamed, added or thrown away.
  var changed: () -> Void = {}
  @Environment(\.dockCompact) private var compact
  @Environment(\.dockZoom) private var zoom
  @EnvironmentObject private var hover: DockHover

  private func batch(_ url: URL) -> [URL] {
    selection.contains(url) ? urls.filter(selection.contains) : [url]
  }

  var body: some View {
    GeometryReader { space in
      let size = max(30, space.size.height - (compact ? 8 : 26))
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 4) {
          ForEach(urls, id: \.self) { url in
            let drag = FileDrag(
              urls: batch(url), id: UUID(), dragType: "com.sweetmac.dockshelf",
              select: {
                if NSEvent.modifierFlags.contains(.command) {
                  selection.formSymmetricDifference([url])
                } else {
                  selection = [url]
                }
              },
              copy: { NSWorkspace.shared.open(url) },
              currentURLs: { batch(url) },
              picture: { FileThumbnail.dragPicture(url) }, keepsWindow: true,
              menu: {
                DockFileMenu.make(
                  batch(url), remove: remove.map { take in { take($0); selection = [] } },
                  changed: changed)
              },
              ended: { selection = [] })
            VStack(spacing: 1) {
              // Only the picture grows, as in the Dock; names would run into each other.
              FileThumbnail(url: url).frame(width: size, height: size).overlay { drag }.magnified()
              if !compact {
                Text(url.lastPathComponent).font(.system(size: 10 / max(0.01, zoom))).lineLimit(1).truncationMode(.middle)
                  .overlay { drag }
              }
            }
            .frame(width: size + 18)
            .padding(.vertical, 3)
            .background(
              Color.accentColor.opacity(selection.contains(url) ? 0.25 : 0),
              in: RoundedRectangle(cornerRadius: 8))
            .help(url.lastPathComponent)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(url.lastPathComponent)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { NSWorkspace.shared.open(url) }
          }
        }.frame(minWidth: space.size.width, minHeight: space.size.height)
      }
      .scrollClipDisabled()
      // A selection is for what is about to be done here, as in the Dock, and not kept.
      .onChange(of: hover.x == nil) { _, left in if left { selection = [] } }
    }
  }
}

private struct FileThumbnail: View {
  @MainActor private static let seen = NSCache<NSURL, NSImage>()

  /// The picture of a file at a size that can be seen under the pointer.
  @MainActor static func dragPicture(_ url: URL) -> NSImage {
    let source = seen.object(forKey: url as NSURL) ?? NSWorkspace.shared.icon(forFile: url.path)
    let scale = 64 / max(1, max(source.size.width, source.size.height))
    let copy = source.copy() as? NSImage ?? source
    copy.size = NSSize(width: source.size.width * scale, height: source.size.height * scale)
    return copy
  }

  let url: URL
  @State private var image: NSImage?

  var body: some View {
    Image(nsImage: image ?? NSWorkspace.shared.icon(forFile: url.path))
      .resizable().aspectRatio(contentMode: .fit)
      .task(id: url) {
        let request = QLThumbnailGenerator.Request(
          fileAt: url, size: CGSize(width: 64, height: 64), scale: 2, representationTypes: .thumbnail)
        image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        if let image { Self.seen.setObject(image, forKey: url as NSURL) }
      }
  }
}

// MARK: - Stats

private struct Gauge: Identifiable {
  let label: String
  let value: String
  let fraction: Double
  var id: String { label }
}

/// Equal columns, dropping the later ones when the shelf is narrow.
private struct DockGauges: View {
  let items: [Gauge]

  var body: some View {
    GeometryReader { space in
      let shown = Array(items.prefix(max(1, Int(space.size.width / 52))))
      HStack(spacing: 6) {
        ForEach(shown) { item in
          VStack(spacing: 3) {
            Text(item.label).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
            Text(item.value).font(.system(size: 13, weight: .semibold, design: .rounded))
              .monospacedDigit().minimumScaleFactor(0.6)
            Capsule().fill(.primary.opacity(0.2)).frame(maxWidth: 44).frame(height: 3)
              .overlay(alignment: .leading) {
                GeometryReader { bar in
                  Capsule().fill(.primary.opacity(0.75))
                    .frame(width: bar.size.width * min(1, max(0, item.fraction)))
                }
              }
          }
          .lineLimit(1)
          .frame(maxWidth: .infinity)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("\(item.label) \(item.value)")
        }
      }.frame(width: space.size.width, height: space.size.height)
    }
  }
}

/// Brighter than the system colours, which the glass dims.
enum LoadColor {
  static let green = Color(.sRGB, red: 0.3, green: 1.0, blue: 0.5)
  static let yellow = Color(.sRGB, red: 1.0, green: 0.86, blue: 0.2)
  static let red = Color(.sRGB, red: 1.0, green: 0.36, blue: 0.34)
}

extension SystemSampler.Reading {
  var level: LoadLevel { fraction.map { LoadLevel(metric, $0) } ?? .normal }

  /// White while all is well, so colour means something. Green is for a battery on mains power.
  var tint: Color {
    if pluggedIn { return LoadColor.green }
    switch level {
    case .normal: return .primary
    case .high: return LoadColor.yellow
    case .heavy: return LoadColor.red
    }
  }

  /// Figures stay white until there is something to notice.
  var textTint: Color { tint }
}

private struct LifeWidget: View {
  let birthday: Date?
  let years: Int

  var body: some View {
    TimelineView(.periodic(from: .now, by: 60)) { context in
      DockGauges(
        items: LifeStat.stats(birthday: birthday, years: years, now: context.date)
          .map { Gauge(label: $0.label, value: $0.value, fraction: $0.progress) })
    }
  }
}

private struct CommandWidget: View {
  let command: String
  let interval: Int
  @State private var output = "…"

  var body: some View {
    Text(output).font(.system(size: 11, design: .monospaced)).lineLimit(4)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .help(command)
      .task {
        while !Task.isCancelled {
          let command = command
          // The command blocks its thread, so keep it off Swift's small shared pool.
          output = await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async { done.resume(returning: DockCommand.run(command)) }
          }
          try? await Task.sleep(for: .seconds(max(2, interval)))
        }
      }
  }
}

import QuickLookThumbnailing
import SwiftUI

/// Sets text to suit what is behind the glass.
private struct Toned: ViewModifier {
  @ObservedObject var tone: DockTone

  func body(content: Content) -> some View {
    content
      .shadow(color: tone.dark ? .black.opacity(0.35) : .white.opacity(0.35), radius: 1.5)
      .environment(\.colorScheme, tone.dark ? .dark : .light)
  }
}

struct DockShelfView: View {
  let side: DockSide
  @ObservedObject var store: DockShelfStore
  var tone = DockTone()
  let customize: () -> Void

  static let cornerRadius: CGFloat = 22

  private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: DockShelfView.cornerRadius, style: .continuous) }

  private func monitorWidth(_ widget: DockWidget) -> CGFloat? {
    guard widget.kind == .system else { return nil }
    return SystemWidget.width(hidden: Set(widget.hiddenMetrics ?? [])) + 12
  }

  var body: some View {
    GeometryReader { space in
      // The monitor shrinks to stay whole when the Dock squeezes its shelf.
      let needed = store.config[side].compactMap { monitorWidth($0) }.reduce(0, +)
      let scale = needed > 0 ? min(1, space.size.width / needed) : 1
      HStack(spacing: 0) {
        ForEach(store.config[side]) { widget in
          if widget.id != store.config[side].first?.id { Divider().padding(.vertical, 10) }
          if let width = monitorWidth(widget) {
            DockWidgetView(widget: widget, store: store)
              .padding(.horizontal, 6)
              .frame(width: width, height: space.size.height)
              .scaleEffect(scale)
              .frame(width: width * scale)
          } else {
            DockWidgetView(widget: widget, store: store)
              .padding(.horizontal, 6)
              .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
              .clipped()
          }
        }
      }
      .frame(width: space.size.width, height: space.size.height, alignment: .leading)
      .clipped()
    }
    .modifier(Toned(tone: tone))
    .modifier(DockBackground(shape: shape))
    .contentShape(shape)
    .contextMenu { Button("Customize Dock Shelf…", action: customize) }
    .environment(\.controlActiveState, .key)
  }
}

/// macOS 26 draws the glass behind this view. Older versions get a frosted material.
private struct DockBackground: ViewModifier {
  let shape: RoundedRectangle

  func body(content: Content) -> some View {
    if #available(macOS 26, *) {
      content.clipShape(shape)
    } else {
      content.background(.regularMaterial, in: shape).overlay(shape.strokeBorder(.primary.opacity(0.1)))
    }
  }
}

/// The one place that maps a widget's kind to what it draws.
struct DockWidgetView: View {
  let widget: DockWidget
  @ObservedObject var store: DockShelfStore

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
    case .system: SystemWidget(hidden: Set(widget.hiddenMetrics ?? []))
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
        DockHint(symbol: "tray.and.arrow.down", text: "Drop files here")
      } else {
        FileStrip(urls: store.files, selection: $selection, remove: { store.remove($0) })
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

  private func batch(_ url: URL) -> [URL] {
    selection.contains(url) ? urls.filter(selection.contains) : [url]
  }

  var body: some View {
    GeometryReader { space in
      let size = max(30, space.size.height - 26)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 4) {
          ForEach(urls, id: \.self) { url in
            VStack(spacing: 1) {
              FileThumbnail(url: url).frame(width: size, height: size)
              Text(url.lastPathComponent).font(.system(size: 9)).lineLimit(1).truncationMode(.middle)
            }
            .frame(width: size + 18)
            .padding(.vertical, 3)
            .background(
              Color.accentColor.opacity(selection.contains(url) ? 0.25 : 0),
              in: RoundedRectangle(cornerRadius: 8))
            .overlay {
              FileDrag(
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
                picture: { NSWorkspace.shared.icon(forFile: url.path) }, keepsWindow: true)
            }
            .help(url.lastPathComponent)
            .contextMenu { menu(url) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(url.lastPathComponent)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { NSWorkspace.shared.open(url) }
          }
        }.frame(minWidth: space.size.width, minHeight: space.size.height)
      }
    }
  }

  @ViewBuilder private func menu(_ url: URL) -> some View {
    Button("Open") { batch(url).forEach { NSWorkspace.shared.open($0) } }
    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(batch(url)) }
    Button("Copy") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.writeObjects(batch(url) as [NSURL])
    }
    if let remove {
      Button("Remove from Shelf") {
        remove(batch(url))
        selection = []
      }
    }
  }
}

private struct FileThumbnail: View {
  let url: URL
  @State private var image: NSImage?

  var body: some View {
    Image(nsImage: image ?? NSWorkspace.shared.icon(forFile: url.path))
      .resizable().aspectRatio(contentMode: .fit)
      .task(id: url) {
        let request = QLThumbnailGenerator.Request(
          fileAt: url, size: CGSize(width: 64, height: 64), scale: 2, representationTypes: .thumbnail)
        image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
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

/// One circle for two shares: the top half fills for one, the bottom half for the other.
/// Both fill from left to right.
/// Brighter than the system colours, which the glass dims.
private enum LoadColor {
  static let green = Color(.sRGB, red: 0.3, green: 1.0, blue: 0.5)
  static let yellow = Color(.sRGB, red: 1.0, green: 0.86, blue: 0.2)
  static let red = Color(.sRGB, red: 1.0, green: 0.36, blue: 0.34)
}

private extension SystemSampler.Reading {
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

/// Text that follows a circle, reading left to right both above and below its centre.
private struct ArcText: View {
  let text: String
  let radius: CGFloat
  let above: Bool
  private static let size: CGFloat = 7

  var body: some View {
    let letters = Array(text)
    // Every letter of the monospaced font is this wide.
    let step = Double(Self.size * 0.66 / radius)
    ZStack {
      ForEach(letters.indices, id: \.self) { index in
        let turn = (Double(index) - Double(letters.count - 1) / 2) * step
        Text(String(letters[index]))
          .font(.system(size: Self.size, weight: .bold, design: .monospaced))
          .offset(y: above ? -radius : radius)
          .rotationEffect(.radians(above ? turn : -turn))
      }
    }
  }
}

/// The menu bar's battery: filled to the real level, with a bolt cut through it on mains power.
private struct BatteryGlyph: View {
  let level: Double
  let onPower: Bool

  var body: some View {
    ZStack {
      HStack(spacing: 1) {
        let body = RoundedRectangle(cornerRadius: 3.5, style: .continuous)
        Rectangle().opacity(0.4)
          .overlay(alignment: .leading) { Rectangle().frame(width: 21 * min(1, max(0, level))) }
          .frame(width: 21, height: 11).clipShape(body)
        UnevenRoundedRectangle(bottomTrailingRadius: 1.5, topTrailingRadius: 1.5)
          .frame(width: 1.5, height: 4).opacity(0.4)
      }
      if onPower {
        // A wider bolt erases the gap around the drawn one.
        ForEach([-1.2, 1.2], id: \.self) { shift in bolt.offset(x: shift).blendMode(.destinationOut) }
        bolt.scaleEffect(1.15).blendMode(.destinationOut)
        bolt
      }
    }
    .compositingGroup()
    .frame(height: 16)
  }

  private var bolt: some View {
    Image(systemName: "bolt.fill").font(.system(size: 13, weight: .bold))
  }
}

/// A glass dial with two shares: the top half fills for one, the bottom half for the other,
/// each named along its own arc. Both fill from left to right.
private struct SplitRing<Center: View>: View {
  static var diameter: CGFloat { 64 }
  let top: SystemSampler.Reading?
  let topName: String
  let bottom: SystemSampler.Reading?
  let bottomName: String
  let help: String
  @ViewBuilder let center: () -> Center

  var body: some View {
    GeometryReader { space in
      let size = min(space.size.width, space.size.height - 4)
      let radius = size / 2
      ZStack {
        // A faint lens with a lit upper edge, like the rest of Liquid Glass.
        Circle().fill(.primary.opacity(0.07))
        Circle().strokeBorder(
          LinearGradient(
            colors: [.white.opacity(0.45), .white.opacity(0.06), .white.opacity(0.2)],
            startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
        // A circle's path starts at three o'clock and runs clockwise.
        if let top, let share = top.fraction {
          arc(0.53, 0.97, .primary.opacity(0.22))
          arc(0.53, 0.53 + 0.44 * clamped(share), top.tint)
          ArcText(text: "\(topName) \(top.value)", radius: radius - 10, above: true)
            .foregroundStyle(top.textTint)
        }
        if let bottom, let share = bottom.fraction {
          arc(0.03, 0.47, .primary.opacity(0.22))
          arc(0.47 - 0.44 * clamped(share), 0.47, bottom.tint)
          ArcText(text: "\(bottomName) \(bottom.value)", radius: radius - 10, above: false)
            .foregroundStyle(bottom.textTint)
        }
        center()
      }
      .frame(width: size, height: size)
      .frame(width: space.size.width, height: space.size.height)
    }
    .frame(width: Self.diameter)
    .contentShape(Circle())
    .help(help)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(help)
  }

  private func clamped(_ value: Double) -> Double { min(1, max(0, value)) }

  private func arc(_ from: Double, _ to: Double, _ color: Color) -> some View {
    Circle().inset(by: 3).trim(from: from, to: max(from, to))
      .stroke(color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
  }
}

private extension View {
  func opens(_ tab: DockTab) -> some View {
    contentShape(Rectangle())
      .onTapGesture { DockShelfController.shared.showDetail(tab) }
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { DockShelfController.shared.showDetail(tab) }
  }
}

private struct SystemWidget: View {
  let hidden: Set<String>
  @State private var readings: [SystemSampler.Reading] = []

  /// Room for each group that has something switched on.
  static func width(hidden: Set<String>) -> CGFloat {
    func shows(_ metrics: SystemMetric...) -> Bool { metrics.contains { !hidden.contains($0.rawValue) } }
    let rings = [shows(.cpu, .gpu, .memory), shows(.battery, .disk)].filter { $0 }.count
    let temperature = shows(.temperature, .swap), network = shows(.down, .up)
    let pill: CGFloat = (temperature ? 36 : 0) + (network ? 62 : 0) + (temperature && network ? 8 : 0)
    let groups = rings + (pill > 0 ? 1 : 0)
    return CGFloat(rings) * 64 + (pill > 0 ? pill + 16 : 0) + CGFloat(max(0, groups - 1)) * 6
  }

  private func reading(_ metric: SystemMetric) -> SystemSampler.Reading? {
    hidden.contains(metric.rawValue) ? nil : readings.first { $0.metric == metric }
  }

  private func summary(_ metrics: [SystemMetric]) -> String {
    metrics.compactMap(reading).map {
      "\($0.metric.rawValue) \($0.value)" + ($0.detail.isEmpty ? "" : " (\($0.detail))")
    }.joined(separator: "\n")
  }

  var body: some View {
    let cpu = reading(.cpu), gpu = reading(.gpu), memory = reading(.memory)
    let battery = reading(.battery), disk = reading(.disk)
    let temperature = reading(.temperature)
    // Swap only matters once the Mac starts using it.
    let swap = reading(.swap).flatMap { $0.value == "0 MB" ? nil : $0 }
    let down = reading(.down), up = reading(.up)

    HStack(spacing: 6) {
      if cpu != nil || gpu != nil || memory != nil {
        SplitRing(
          top: cpu, topName: "CPU", bottom: gpu, bottomName: "GPU", help: summary([.cpu, .gpu, .memory])
        ) {
          if let memory {
            VStack(spacing: -2) {
              number(memory.value.replacingOccurrences(of: "%", with: ""), size: 14)
                .foregroundStyle(memory.textTint)
              Text("RAM").font(.system(size: 6, weight: .bold)).foregroundStyle(.primary.opacity(0.7))
            }
          }
        }
        .opens(.cpu)
      }
      if battery != nil || disk != nil {
        SplitRing(
          top: battery, topName: "BAT", bottom: disk, bottomName: "SSD", help: summary([.battery, .disk])
        ) {
          if let battery {
            BatteryGlyph(level: battery.fraction ?? 0, onPower: battery.pluggedIn)
              .foregroundStyle(battery.textTint)
          } else {
            Image(systemName: "internaldrive").font(.system(size: 13))
          }
        }
        .opens(battery == nil ? .disk : .battery)
      }
      if temperature != nil || swap != nil || down != nil || up != nil {
        HStack(spacing: 8) {
          if temperature != nil || swap != nil {
            VStack(spacing: 2) {
              if let temperature {
                Image(systemName: temperature.level == .heavy ? "thermometer.high" : "thermometer.medium")
                  .font(.system(size: 14)).foregroundStyle(temperature.tint)
                number(temperature.value.replacingOccurrences(of: "C", with: ""), size: 13)
                  .foregroundStyle(temperature.textTint)
              }
              if let swap {
                Text("Swap \(swap.value)").font(.system(size: 7, weight: .medium)).foregroundStyle(.primary.opacity(0.7))
              }
            }
            .frame(width: 36).lineLimit(1).minimumScaleFactor(0.6)
            .help(summary([.temperature, .swap]))
            .opens(swap == nil ? .cpu : .memory)
          }
          if down != nil || up != nil {
            VStack(alignment: .leading, spacing: 5) {
              if let down { number("↓ \(down.value)", size: 10) }
              if let up { number("↑ \(up.value)", size: 10) }
            }
            .frame(width: 62, alignment: .leading).lineLimit(1).minimumScaleFactor(0.8)
            .help(summary([.down, .up]))
            .opens(.network)
          }
        }
        .padding(.horizontal, 8).frame(maxHeight: .infinity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task {
      var sampler = SystemSampler()
      while !Task.isCancelled {
        readings = sampler.sample()
        try? await Task.sleep(for: .seconds(2))
      }
    }
  }

  private func number(_ text: String, size: CGFloat) -> Text {
    Text(text).font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
  }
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

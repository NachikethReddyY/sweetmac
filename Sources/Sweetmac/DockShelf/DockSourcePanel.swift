import SwiftUI

/// Everything that can play, and everywhere it can be heard, in a panel above the shelf. It is not
/// a menu: macOS holds back global shortcuts while a menu is open, so it couldn't be captured.
@MainActor enum DockSourcePanel {
  private static var panel: Panel?
  private static var monitors: [Any] = []

  static var isOpen: Bool { panel != nil }

  static func toggle(_ media: DockMedia) {
    if isOpen { return close() }
    let pointer = NSEvent.mouseLocation
    let host = FirstClickHostingView(rootView: SourceList(media: media, outputs: AudioOutput.all()))
    let size = host.fittingSize
    host.sizingOptions = []
    let screen = NSScreen.screens.first { $0.frame.contains(pointer) }?.visibleFrame ?? .zero
    let bottom = (DockShelfController.shared.top(at: pointer) ?? pointer.y + 20) + 6
    let next = Panel(
      contentRect: CGRect(
        x: min(max(pointer.x - size.width / 2, screen.minX + 4), screen.maxX - size.width - 4), y: bottom,
        width: size.width, height: min(size.height, screen.maxY - bottom - 8)),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    next.isOpaque = false
    next.backgroundColor = .clear
    next.level = .popUpMenu
    next.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    next.hidesOnDeactivate = false
    next.isReleasedWhenClosed = false
    next.contentView = host
    next.orderFrontRegardless()
    panel = next
    // A click anywhere else puts it away, and so does Escape when Sweetmac has the keys.
    let outside: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
    if let monitor = NSEvent.addGlobalMonitorForEvents(matching: outside, handler: { _ in MainActor.assumeIsolated { close() } }) {
      monitors.append(monitor)
    }
    if let monitor = NSEvent.addLocalMonitorForEvents(
      matching: outside.union(.keyDown),
      handler: { event in
        MainActor.assumeIsolated {
          if event.type == .keyDown ? event.keyCode == 53 : event.window !== panel { close() }
        }
        return event
      })
    {
      monitors.append(monitor)
    }
  }

  static func close() {
    monitors.forEach(NSEvent.removeMonitor)
    monitors = []
    panel?.orderOut(nil)
    panel = nil
  }
}

private struct SourceList: View {
  @ObservedObject var media: DockMedia
  let outputs: [AudioOutput]
  @State private var speaker = AudioOutput.current

  /// Players that are installed but closed can be opened from here.
  private var closed: [(id: String, url: URL)] {
    NotchPlayer.allCases.compactMap { player in
      guard !media.sources.contains(where: { $0.app == player.rawValue }),
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.rawValue)
      else { return nil }
      return (player.rawValue, url)
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 2) {
        heading("Source")
        ForEach(media.sources) { source in
          row(source.title, source.detail, chosen: source.id == media.current?.id) {
            appIcon(source.app)
          } action: {
            media.pick(source.id)
            DockSourcePanel.close()
          }
        }
        ForEach(closed, id: \.id) { player in
          row("Open \(player.url.deletingPathExtension().lastPathComponent)", nil, chosen: false) {
            appIcon(player.id)
          } action: {
            NSWorkspace.shared.openApplication(at: player.url, configuration: NSWorkspace.OpenConfiguration())
            DockSourcePanel.close()
          }
        }
        heading("Speaker").padding(.top, 8)
        ForEach(outputs) { output in
          row(output.name, nil, chosen: output.id == speaker) {
            Image(systemName: symbol(output.name)).font(.system(size: 13)).frame(width: 22, height: 22)
          } action: {
            AudioOutput.use(output.id)
            speaker = AudioOutput.current
          }
        }
      }
      .padding(8)
    }
    .frame(width: 280)
    .fixedSize(horizontal: false, vertical: true)
    .widgetGlass(RoundedRectangle(cornerRadius: 18, style: .continuous))
  }

  private func heading(_ text: String) -> some View {
    Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 8)
  }

  private func symbol(_ name: String) -> String {
    let name = name.lowercased()
    if name.contains("airpods") { return "airpods" }
    if name.contains("headphone") { return "headphones" }
    if name.contains("speaker") { return "speaker.wave.2.fill" }
    return "hifispeaker.fill"
  }

  private func appIcon(_ app: String) -> some View {
    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app)
    return Image(nsImage: NSWorkspace.shared.icon(forFile: url?.path ?? "/Applications")).resizable()
      .frame(width: 22, height: 22)
  }

  private func row(
    _ title: String, _ detail: String?, chosen: Bool, @ViewBuilder icon: () -> some View,
    action: @escaping () -> Void
  ) -> some View {
    let image = icon()
    return HoverRow(action: action) {
      HStack(spacing: 8) {
        image
        VStack(alignment: .leading, spacing: 1) {
          Text(title).font(.system(size: 13)).lineLimit(1)
          if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
        }
        Spacer(minLength: 0)
        if chosen { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)) }
      }
    }
    .accessibilityAddTraits(chosen ? .isSelected : [])
  }
}

/// A row that lights up under the pointer.
struct HoverRow<Content: View>: View {
  let action: () -> Void
  @ViewBuilder var content: Content
  @State private var over = false

  var body: some View {
    Button(action: action) {
      content
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(over ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { over = $0 }
  }
}

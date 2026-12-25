import SwiftUI

/// Where each widget's section of a shelf sits.
struct DockSection: Equatable {
  var x: CGFloat
  var width: CGFloat
}

/// How much there is to show in the widgets that grow with it.
struct DockContent: Equatable {
  var actions = 0
  var files = 0
  var activities = 0
  var desktops: CGFloat = 120
  var zoom: CGFloat = 1

  @MainActor static func current(_ store: DockShelfStore, height: CGFloat) -> DockContent {
    let zoom = max(0.01, height / DockGeometry.designHeight)
    return DockContent(
      actions: DockAction.available().count, files: store.files.count,
      activities: DockActivities.shared.items.count, desktops: DesktopsWidget.width(zoom: zoom), zoom: zoom)
  }
}

enum DockLayout {
  /// Between sections, in the units the contents are drawn in.
  static let spacing: CGFloat = 10
  /// The least a list of files is squeezed to.
  static let narrowest: CGFloat = 84

  /// What a widget takes when it has a size of its own. Nil means it fills what is left.
  static func natural(_ widget: DockWidget, content: DockContent, compact: Bool = false) -> CGFloat? {
    switch widget.kind {
    case .system: return rowWidth(hidden: Set(widget.hiddenMetrics ?? []), zoom: content.zoom)
    case .clock: return 88 / content.zoom
    case .music: return 260 / content.zoom
    case .stack: return 276 / content.zoom
    case .calendar: return CalendarWidget.width / content.zoom
    case .actions: return CGFloat(max(1, content.actions)) * 46 + 14
    case .activities: return (CGFloat(max(1, content.activities)) * ActivitiesWidget.item + 10) / content.zoom
    case .desktops: return content.desktops
    case .files:
      // Just the icon until something is on it, then as wide as what it holds.
      guard content.files > 0 else { return 60 }
      return min(340, CGFloat(content.files) * (compact ? 78 : 60) + 16)
    case .screenshots, .downloads, .folder, .life, .command: return nil
    }
  }

  /// The width a shelf needs to show everything at full size.
  static func wanted(_ widgets: [DockWidget], content: DockContent, compact: Bool) -> CGFloat {
    let total = widgets.map { natural($0, content: content, compact: compact) ?? 220 }.reduce(0, +)
    return total + spacing * CGFloat(max(0, widgets.count - 1))
  }

  /// Sized widgets keep their size and the rest share what remains. When there is not room for
  /// that, the sized ones shrink. With nothing to fill the rest, the sections gather beside the Dock.
  static func sections(_ naturals: [CGFloat?], width: CGFloat, spacing: CGFloat, towardEnd: Bool) -> [DockSection] {
    guard !naturals.isEmpty, width > 0 else { return [] }
    let room = max(0, width - spacing * CGFloat(naturals.count - 1))
    let fixed = naturals.compactMap { $0 }.reduce(0, +)
    let flexible = naturals.filter { $0 == nil }.count
    let held = min(CGFloat(flexible) * narrowest, room)
    let shrink = fixed > 0 ? min(1, (room - held) / fixed) : 1
    let share = flexible > 0 ? (room - fixed * shrink) / CGFloat(flexible) : 0
    let widths = naturals.map { $0.map { $0 * shrink } ?? share }
    let used = widths.reduce(0, +) + spacing * CGFloat(widths.count - 1)
    var x = towardEnd ? max(0, width - used) : 0
    return widths.map { part in
      defer { x += part + spacing }
      return DockSection(x: x, width: part)
    }
  }

  /// The sections of one shelf in points, for a shelf of this size.
  static func sections(
    _ widgets: [DockWidget], size: CGSize, side: DockSide, separate: Bool, content: DockContent
  ) -> [DockSection] {
    guard separate else { return [DockSection(x: 0, width: size.width)] }
    let zoom = max(0.01, size.height / DockGeometry.designHeight)
    return sections(
      widgets.map { natural($0, content: content, compact: size.height < compactHeight) }, width: size.width / zoom, spacing: spacing,
      towardEnd: side == .left
    ).map { DockSection(x: $0.x * zoom, width: $0.width * zoom) }
  }
}

/// A button on the Actions widget.
struct DockAction: Identifiable {
  let id: String
  let symbol: String
  let run: @MainActor () -> Void

  /// The first four that the utilities turned on offer, filled up with the everyday ones.
  @MainActor static func available(_ store: UtilityStore = .shared) -> [DockAction] {
    var list: [DockAction] = []
    if store.isEnabled(.screenshot) {
      list.append(.init(id: "Capture Area", symbol: "camera.viewfinder") { ScreenshotController.shared.capture(.area) })
    }
    if store.isEnabled(.orbit) {
      list.append(.init(id: "Orbit", symbol: "circle.hexagongrid") { OrbitController.shared.show() })
    }
    if store.isEnabled(.float) {
      list.append(.init(id: "Float Window", symbol: "pip.enter") { FloatController.shared.floatFront() })
      list.append(.init(id: "Float Video", symbol: "play.rectangle") { FloatController.shared.floatVideo() })
    }
    if store.isEnabled(.focus) {
      list.append(.init(id: "Focus", symbol: "rhombus") { FocusController.shared.toggle() })
    }
    if store.isEnabled(.cleaning) {
      list.append(.init(id: "Clean Keys", symbol: "keyboard") { CleaningController.shared.start() })
    }
    list.append(
      .init(id: "Applications", symbol: "square.grid.2x2") {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications"))
      })
    list.append(.init(id: "Lock Screen", symbol: "lock") { Self.sleepDisplay() })
    return Array(list.prefix(4))
  }

  private static func sleepDisplay() {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    process.arguments = ["displaysleepnow"]
    try? process.run()
  }
}

struct ActionsWidget: View {
  @ObservedObject private var store = UtilityStore.shared

  var body: some View {
    HStack(spacing: 4) {
      ForEach(DockAction.available(store)) { action in
        Button(action: action.run) {
          Image(systemName: action.symbol).font(.system(size: 17, weight: .medium))
            .frame(width: 42, height: 42)
            .background(.primary.opacity(0.1), in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(action.id == "Lock Screen" ? "Turn the display off" : action.id)
        .accessibilityLabel(action.id)
        .magnified(limit: 1.4)
      }
    }
  }
}

struct ClockWidget: View {
  @Environment(\.dockZoom) private var zoom

  var body: some View {
    TimelineView(.everyMinute) { context in
      VStack(spacing: 0) {
        Text(context.date, format: .dateTime.hour().minute())
          .font(.system(size: 15 / zoom, weight: .semibold)).monospacedDigit()
        Text(context.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
          .font(.system(size: 11 / zoom)).opacity(0.85)
      }
      .lineLimit(1).minimumScaleFactor(0.8)
    }
    .contentShape(Rectangle())
    .onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app")) }
    .help("Open Calendar")
  }
}

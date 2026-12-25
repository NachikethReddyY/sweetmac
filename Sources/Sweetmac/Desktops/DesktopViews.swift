import SwiftUI

/// A desktop's name, apps and keys, shown while pointing at its icon.
struct DesktopLabel: View {
  let name: String
  let apps: [String]
  let keys: String?

  var body: some View {
    HStack(spacing: 8) {
      Text(name).font(.system(size: 13, weight: .medium))
      ForEach(apps.prefix(8), id: \.self) { id in
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
          Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 18, height: 18)
        }
      }
      if let keys { Text(keys).font(.system(size: 11)).foregroundStyle(.secondary) }
    }
    .fixedSize()
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
    .widgetGlass(Capsule())
    .padding(6)
  }
}

/// The desktops on the shelf as icons, and the switch for tiling.
struct DesktopsWidget: View {
  @ObservedObject private var controller = DesktopController.shared
  @ObservedObject private var tiler = WindowTiler.shared
  @ObservedObject private var alerts = ShelfAlerts.shared
  @Environment(\.dockZoom) private var zoom

  private func pt(_ size: CGFloat) -> CGFloat { size / zoom }

  /// What the widget takes, in the units the shelf is drawn in: an icon for each desktop.
  @MainActor static func width(_ controller: DesktopController? = nil, zoom: CGFloat) -> CGFloat {
    let controller = controller ?? .shared
    let count = controller.store.desktops.count
    let add: CGFloat = count < DesktopStore.limit ? 28 : 0
    return (CGFloat(count) * 38 + add + 40 + 16) / max(0.01, zoom)
  }

  var body: some View {
    let store = controller.store
    HStack(spacing: pt(4)) {
      ForEach(store.desktops) { tile($0) }
      if store.desktops.count < DesktopStore.limit {
        Button(action: controller.add) {
          Image(systemName: "plus").font(.system(size: pt(12), weight: .semibold))
            .frame(width: pt(24), height: pt(30)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("New desktop").accessibilityLabel("New desktop")
      }
      Rectangle().fill(.primary.opacity(0.25)).frame(width: pt(1), height: pt(24))
      Button(action: tiler.toggle) {
        Image(systemName: tiler.layout.symbol).font(.system(size: pt(14), weight: .medium))
          .frame(width: pt(32), height: pt(30))
          .background(
            tiler.on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear),
            in: RoundedRectangle(cornerRadius: pt(8), style: .continuous))
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(tiler.on ? "Tiling: \(tiler.layout.title). Click to put windows back." : "Tile windows")
      .accessibilityLabel("Window tiling")
      .accessibilityValue(tiler.on ? tiler.layout.title : "Off")
      .contextMenu {
        ForEach(TilingLayout.allCases) { layout in
          Button(layout.title, systemImage: layout == tiler.layout ? "checkmark" : layout.symbol) {
            tiler.layout = layout
            if !tiler.on { tiler.toggle() }
          }
        }
        Divider()
        Button(tiler.on ? "Turn Tiling Off" : "Turn Tiling On", action: tiler.toggle)
      }
    }
  }

  private func tile(_ desktop: Desktop) -> some View {
    let on = desktop.id == controller.store.current
    return Button { controller.go(to: desktop.id) } label: {
      Image(systemName: desktop.symbol ?? "square.grid.2x2.fill").font(.system(size: pt(14), weight: .semibold))
        .frame(width: pt(34), height: pt(30))
        .background(.primary.opacity(on ? 0.28 : 0.08), in: RoundedRectangle(cornerRadius: pt(8), style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: pt(8), style: .continuous)
            .strokeBorder(.primary.opacity(on ? 0.7 : 0), lineWidth: pt(1.5)))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .overlay(alignment: .topTrailing) {
      let count = alerts.count(for: desktop)
      if count > 0 {
        Button(action: alerts.toggle) {
          Text(count > 99 ? "99+" : "\(count)").font(.system(size: pt(9), weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, pt(4)).frame(minWidth: pt(15), minHeight: pt(15))
            .background(.red, in: Capsule())
        }
        .buttonStyle(.plain)
        .offset(x: pt(5), y: -pt(4))
        .accessibilityLabel("\(count) notifications")
      }
    }
    .onHover { controller.hover($0 ? desktop : nil) }
    .accessibilityLabel("Desktop \(desktop.name)")
    .accessibilityAddTraits(on ? .isSelected : [])
    .contextMenu {
      let app = controller.frontApp
      if !on && controller.hasFrontWindow {
        Button("Move This Window to \(desktop.name)") { controller.moveWindow(to: desktop.id) }
      } else if app != nil && !controller.movesWindows {
        Button("Allow Moving Single Windows…", action: controller.requestAccess)
      }
      if let app {
        let name = app.localizedName ?? "Front App"
        Button("Move \(name) to \(desktop.name)") { controller.move(app, to: desktop.id) }
        Toggle(
          "Keep \(name) on Every Desktop",
          isOn: Binding(
            get: { controller.store.everywhere.contains(app.bundleIdentifier ?? "") },
            set: { controller.setEverywhere($0, app) }))
      }
      if app != nil || controller.hasFrontWindow { Divider() }
      Toggle(
        "Show Notifications on the Shelf",
        isOn: Binding(get: { desktop.alerts == true }, set: { controller.setAlerts($0, of: desktop.id) }))
      Button("Add App…") { controller.addApp(to: desktop.id) }
      Button("Rename…") { controller.rename(desktop) }
      Menu("Icon") {
        ForEach(DesktopStore.symbols, id: \.symbol) { kind in
          Button(kind.name, systemImage: kind.symbol) { controller.store.setSymbol(kind.symbol, of: desktop.id) }
        }
      }
      if controller.store.desktops.count > 1 {
        Divider()
        Button("Delete \(desktop.name)", role: .destructive) { controller.remove(desktop.id) }
      }
    }
  }
}

/// The part of the Dock Shelf page about desktops.
struct DesktopSettings: View {
  @ObservedObject private var controller = DesktopController.shared
  @ObservedObject private var tiler = WindowTiler.shared

  var body: some View {
    Section {
      ForEach(controller.store.desktops) { desktop in
        VStack(alignment: .leading) {
        HStack {
          Picker(
            "Icon",
            selection: Binding(
              get: { controller.store.desktops.first { $0.id == desktop.id }?.symbol ?? "square.grid.2x2.fill" },
              set: { controller.store.setSymbol($0, of: desktop.id) })
          ) {
            ForEach(DesktopStore.symbols, id: \.symbol) { Image(systemName: $0.symbol).accessibilityLabel($0.name).tag($0.symbol) }
          }
          .labelsHidden().fixedSize()
          TextField(
            "Name",
            text: Binding(
              get: { controller.store.desktops.first { $0.id == desktop.id }?.name ?? "" },
              set: { controller.store.rename(desktop.id, to: $0) }))
          Button { controller.remove(desktop.id) } label: { Image(systemName: "minus.circle") }
            .buttonStyle(.borderless).disabled(controller.store.desktops.count == 1)
            .accessibilityLabel("Delete desktop \(desktop.name)")
        }
        HStack(spacing: 6) {
          ForEach(desktop.apps, id: \.self) { id in
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
              Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 18, height: 18)
                .help(url.deletingPathExtension().lastPathComponent)
            }
          }
          Button("Add App…") { controller.addApp(to: desktop.id) }.controlSize(.small)
          Spacer()
          Toggle(
            "Notifications on the shelf",
            isOn: Binding(get: { desktop.alerts == true }, set: { controller.setAlerts($0, of: desktop.id) }))
          .controlSize(.small)
        }
        }
      }
      if !controller.movesWindows {
        LabeledContent("Only whole apps can move between desktops until you allow Accessibility.") {
          Button("Allow…", action: controller.requestAccess)
        }
      }
      Toggle("Tile windows", isOn: Binding(get: { tiler.on }, set: { _ in tiler.toggle() }))
      Picker("Layout", selection: $tiler.layout) {
        ForEach(TilingLayout.allCases) { Text($0.title).tag($0) }
      }
    } header: {
      Text("Desktops")
    } footer: {
      Text(
        "Each desktop remembers the windows opened on it. Apps with none there are hidden, and if an app has windows on several, the others wait just past the edge of the screen. This needs Accessibility. Without it, or for the few windows that can’t be moved, whole apps go together. Scrolling Columns keeps every window its width on a strip that follows the focus. Tiling needs Accessibility. With notifications on the shelf, each banner from those apps is shown there and removed from Notification Center; this needs Accessibility too."
      )
    }
    Section("Shortcuts") {
      ForEach(DesktopShortcuts.help, id: \.keys) { LabeledContent($0.does, value: $0.keys) }
    }
  }
}

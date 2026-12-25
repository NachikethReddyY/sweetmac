import SwiftUI

/// The quick actions panel that hangs from the menu bar item. It is a non-activating panel, so
/// opening it or typing in it never brings Sweetmac's window forward or takes over from your app.
@MainActor final class MenuPanel {
  private unowned let app: AppDelegate
  private var panel: Panel?
  private var monitors: [Any] = []
  private var switching: NSObjectProtocol?
  /// The panel's top center, just under the menu bar item. It grows downward from here.
  private var anchor = CGPoint.zero
  private var screen = CGRect.zero

  init(app: AppDelegate) { self.app = app }

  var isShown: Bool { panel != nil }

  func toggle(from button: NSStatusBarButton?) {
    if isShown { return close() }
    guard let item = button?.window else { return }
    anchor = CGPoint(x: item.frame.midX, y: item.frame.minY - 4)
    screen = (item.screen ?? NSScreen.main)?.visibleFrame ?? item.frame

    let panel = Panel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    let host = FirstClickHostingView(
      rootView: MenuTools(
        app: app, close: { [weak self] in self?.close() },
        resize: { [weak self] in self?.place($0) }))
    let size = host.fittingSize
    host.sizingOptions = []
    panel.contentView = host
    self.panel = panel
    place(size)
    panel.makeKeyAndOrderFront(nil)

    let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
    // Clicks in other apps, then clicks in Sweetmac's own windows, then Escape.
    monitors = [
      NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
        MainActor.assumeIsolated { self?.close() }
      },
      NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
        MainActor.assumeIsolated {
          // The menu bar item closes the panel through its own action.
          if let self, event.window !== self.panel, event.window !== item,
            event.window?.parent !== self.panel
          { self.close() }
        }
        return event
      },
      NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard event.keyCode == 53 else { return event }
        return MainActor.assumeIsolated {
          guard let self, event.window === self.panel else { return event }
          self.close()
          return nil
        }
      },
    ].compactMap { $0 }
    switching = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
  }

  private func place(_ size: CGSize) {
    guard let panel, size.width > 0, size.height > 0 else { return }
    let x = min(max(anchor.x - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)
    panel.setFrame(
      NSRect(x: x.rounded(), y: anchor.y - size.height, width: size.width, height: size.height),
      display: true)
    panel.invalidateShadow()
  }

  func close() {
    monitors.forEach(NSEvent.removeMonitor)
    monitors = []
    if let switching { NSWorkspace.shared.notificationCenter.removeObserver(switching) }
    switching = nil
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
  }
}

struct MenuTools: View {
  let app: AppDelegate
  let close: () -> Void
  var resize: (CGSize) -> Void = { _ in }
  @State var timers = false
  @ObservedObject private var store = UtilityStore.shared
  @ObservedObject private var reminders = RemindersController.shared
  @ObservedObject private var focus = FocusController.shared
  @ObservedObject private var recorder = ShotRecorder.shared

  private struct Action: Identifiable {
    let title: String
    let symbol: String
    let tool: SuitePage
    var shortcut = ""
    let run: @MainActor () -> Void
    var id: String { title }
  }

  private var actions: [Action] {
    var list: [Action] = []
    if store.isEnabled(.clipboard) {
      list.append(.init(title: "Clipboard", symbol: "doc.on.clipboard", tool: .clipboard, shortcut: ClipboardShortcut.shared.key.label) {
        app.toggle()
      })
    }
    if store.isEnabled(.screenshot) {
      let keys = ShotShortcuts.shared.keys
      func shot(_ title: String, _ symbol: String, _ command: ShotCommand) {
        list.append(.init(title: title, symbol: symbol, tool: .screenshot, shortcut: keys[command]?.label ?? "") {
          ScreenshotController.shared.run(command)
        })
      }
      shot("Capture Area", "rectangle.dashed", .area)
      shot("Window", "macwindow", .window)
      shot("Full Screen", "display", .display)
      shot(recorder.isActive ? "Stop" : "Record", recorder.isActive ? "stop.circle.fill" : "record.circle", .record)
      shot("Copy Text", "text.viewfinder", .text)
      shot("Captures", "photo.stack", .history)
    }
    if store.isEnabled(.notes) {
      list.append(.init(title: "Quick Note", symbol: "note.text", tool: .notes,
        shortcut: NotesController.shared.shortcut.label) { app.showNotes() })
    }
    if store.isEnabled(.reminders) {
      list.append(.init(title: "New Timer", symbol: "plus.circle", tool: .reminders,
        shortcut: reminders.shortcut.label) { reminders.newReminder() })
    }
    if store.isEnabled(.cleaning) {
      list.append(.init(title: "Clean Keys", symbol: "keyboard", tool: .cleaning) {
        CleaningController.shared.start()
        // A refusal is explained on the page.
        if !CleaningController.shared.locked {
          NotificationCenter.default.post(name: .openPage, object: SuitePage.cleaning)
        }
      })
    }
    if store.isEnabled(.float) {
      list.append(.init(title: "Float Window", symbol: "pip.enter", tool: .float,
        shortcut: FloatController.shared.shortcuts[0].label) { FloatController.shared.floatFront() })
      list.append(.init(title: "Float Video", symbol: "play.rectangle", tool: .float,
        shortcut: FloatController.shared.shortcuts[2].label) { FloatController.shared.floatVideo() })
      list.append(.init(title: "Float Screen", symbol: "display", tool: .float,
        shortcut: FloatController.shared.shortcuts[3].label) { FloatController.shared.floatScreen() })
    }
    if store.isEnabled(.orbit) {
      list.append(.init(title: "Orbit", symbol: "circle.hexagongrid", tool: .orbit,
        shortcut: OrbitController.shared.shortcut.label) { OrbitController.shared.show() })
    }
    if store.isEnabled(.video) {
      list.append(.init(title: "Get Video", symbol: "arrow.down.circle", tool: .video) {
        // A copied link starts straight away; the page shows how it is going.
        if let link = VideoController.copiedLink(), VideoCommand.isYouTube(link) {
          VideoController.shared.download(link.absoluteString)
        }
        NotificationCenter.default.post(name: .openPage, object: SuitePage.video)
      })
    }
    if store.isEnabled(.converter) {
      list.append(.init(title: "Convert", symbol: "arrow.triangle.2.circlepath", tool: .converter) {
        NotificationCenter.default.post(name: .openPage, object: SuitePage.converter)
      })
    }
    if store.isEnabled(.dockshelf) {
      list.append(.init(title: "Dock Shelf", symbol: "dock.rectangle", tool: .dockshelf) {
        NotificationCenter.default.post(name: .openPage, object: SuitePage.dockshelf)
      })
    }
    if store.isEnabled(.care) {
      list.append(.init(title: "Mac Care", symbol: "sparkles", tool: .care) { app.openCare() })
    }
    return list
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 4) {
        Text("Sweetmac").font(.headline)
        Spacer()
        icon("macwindow", "Open Sweetmac") { run { app.openSuite() } }
        icon("gearshape", "Settings") { run { app.settings() } }
        icon("power", "Quit Sweetmac") { app.quit() }
      }.padding(.leading, 4)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
        ForEach(actions) { action in
          MenuTile(title: action.title, symbol: action.symbol, tint: action.tool.gradient[1], shortcut: action.shortcut) {
            run(action.run)
          }
        }
      }
      if actions.isEmpty {
        Text("Turn on a utility in Sweetmac to see its actions here.")
          .font(.callout).foregroundStyle(.secondary)
      }
      if store.isEnabled(.switches) {
        Divider()
        SwitchGrid()
      }
      if store.isEnabled(.focus) {
        Divider()
        FocusTimerView(controller: focus, compact: true).padding(.horizontal, 4)
      }
      if store.isEnabled(.reminders) {
        Divider()
        Button {
          timers.toggle()
        } label: {
          HStack(spacing: 8) {
            UtilityIcon(tool: .reminders, size: 22)
            Text("Timers").fontWeight(.medium)
            Spacer()
            Text(reminders.menuTitle ?? "").monospacedDigit().foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
              .rotationEffect(.degrees(timers ? 90 : 0))
          }.padding(.horizontal, 4).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityValue(timers ? "Expanded" : "Collapsed")
        if timers { ReminderMenu(controller: reminders) }
      }
    }
    .padding(12).frame(width: 300)
    .fixedSize(horizontal: false, vertical: true)
    .background(.regularMaterial, in: shape)
    .overlay(shape.strokeBorder(.primary.opacity(0.1)))
    .onGeometryChange(for: CGSize.self) { $0.size } action: { resize($0) }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    // The panel has the keyboard without the app being active, so draw controls as usable.
    .environment(\.controlActiveState, .key)
  }

  private func icon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).frame(width: 26, height: 24).contentShape(Rectangle())
    }.buttonStyle(.plain).foregroundStyle(.secondary).help(label).accessibilityLabel(label)
  }

  /// Lets the panel leave the screen first, so it isn't captured or pasted into.
  private func run(_ action: @escaping @MainActor () -> Void) {
    close()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { action() }
  }
}

private struct MenuTile: View {
  let title: String
  let symbol: String
  let tint: Color
  let shortcut: String
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      VStack(spacing: 5) {
        Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(tint)
          .frame(height: 20)
        Text(title).font(.system(size: 11)).lineLimit(1)
      }
      .frame(maxWidth: .infinity).frame(height: 54)
      .background(.primary.opacity(hovering ? 0.12 : 0.055), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .help(shortcut.isEmpty ? title : "\(title)  \(shortcut)")
  }
}

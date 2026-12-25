import SwiftUI

/// What the pointer or the arrow keys are on, and an event being written.
@MainActor final class CalendarPanelModel: ObservableObject {
  enum Row: Hashable { case event(String, Date), new, open, options }

  @Published var selected: Row?
  @Published var draft: EventDraft?
  @Published var problem: String?
  @Published var saving = false

  static func rows(_ agenda: CalendarAgenda, running: Bool) -> [Row] {
    guard running else { return [.open, .options] }
    return agenda.days.flatMap { day in day.events.map { .event($0.id, day.date) } } + [.new, .open, .options]
  }

  /// Round and round, as menus go.
  func step(_ by: Int, in rows: [Row]) {
    guard !rows.isEmpty else { return }
    guard let at = selected.flatMap(rows.firstIndex) else { return selected = by > 0 ? rows.first : rows.last }
    selected = rows[(at + by + rows.count) % rows.count]
  }
}

/// The window that hangs from the menu bar item or stands on the Dock Shelf. It never activates
/// Sweetmac, and is thrown away when closed.
@MainActor final class CalendarPanel {
  enum Edge { case below(CGPoint), above(CGPoint) }

  private unowned let controller: CalendarController
  private var panel: Panel?
  private var model = CalendarPanelModel()
  private var monitors: [Any] = []
  private var switching: NSObjectProtocol?

  init(controller: CalendarController) { self.controller = controller }

  func toggle(_ edge: Edge, from source: NSWindow?) {
    if panel != nil { close() } else { open(edge, from: source) }
  }

  func open(_ edge: Edge, from source: NSWindow?, composing: Bool = false) {
    close()
    controller.checkAccess()
    let point = switch edge { case .below(let point), .above(let point): point }
    let screen = (NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(point) } ?? NSScreen.main)?.visibleFrame
      ?? CGRect(origin: point, size: .zero)
    let model = CalendarPanelModel()
    self.model = model

    let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.title = "Calendar"
    let place: (CGSize) -> Void = { [weak panel] size in
      guard let panel, size.width > 0, size.height > 0 else { return }
      let x = min(max(point.x - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)
      let anchoredY = switch edge { case .below: point.y - size.height; case .above: point.y }
      let y = max(screen.minY + 8, min(anchoredY, screen.maxY - size.height - 8))
      panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height), display: true)
      panel.invalidateShadow()
    }
    let host = FirstClickHostingView(
      rootView: CalendarPanelView(
        controller: controller, model: model, close: { [weak self] in self?.close() },
        compose: { [weak self] in self?.compose() }, options: { [weak self] in self?.showOptions() }, resize: place))
    let size = host.fittingSize
    host.sizingOptions = []
    panel.contentView = host
    self.panel = panel
    place(size)
    panel.makeKeyAndOrderFront(nil)
    if composing { compose() }

    let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
    monitors = [
      NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in MainActor.assumeIsolated { self?.leave() } },
      NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
        MainActor.assumeIsolated {
          // What opened the panel also closes it, through its own action.
          if let self, event.window !== self.panel, source == nil || event.window !== source { self.leave() }
        }
        return event
      },
      NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        MainActor.assumeIsolated {
          guard let self, event.window === self.panel else { return event }
          return self.press(event) ? nil : event
        }
      },
    ].compactMap { $0 }
    switching = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.leave() } }
  }

  /// A half-written event stays when you click elsewhere, to copy a detail for it, say.
  private func leave() { if model.draft == nil { close() } }

  func close() {
    guard panel != nil else { return }
    monitors.forEach(NSEvent.removeMonitor)
    monitors = []
    switching.map(NSWorkspace.shared.notificationCenter.removeObserver)
    switching = nil
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
  }

  private func compose() {
    guard controller.running, controller.calendars.contains(where: \.canAdd) else { return controller.openCalendar() }
    Task { [controller, model] in model.draft = await controller.draft() }
  }

  /// Beside the panel, as a submenu would be.
  private func showOptions() {
    guard let panel else { return }
    let menu = controller.options()
    let room = panel.screen?.visibleFrame.maxX ?? .greatestFiniteMagnitude
    let x = panel.frame.maxX + menu.size.width <= room ? panel.frame.maxX - 2 : panel.frame.minX - menu.size.width + 2
    menu.popUp(positioning: nil, at: CGPoint(x: x, y: panel.frame.minY + 34), in: nil)
  }

  private func press(_ event: NSEvent) -> Bool {
    if event.keyCode == 53 {
      if model.draft != nil { model.draft = nil } else { close() }
      return true
    }
    guard model.draft == nil else { return false }
    let command = event.modifierFlags.contains(.command)
    let events = controller.agenda.days.flatMap(\.events)
    var chosen: CalendarEvent? {
      guard case .event(let id, _) = model.selected else { return nil }
      return events.first { $0.id == id }
    }
    switch (event.charactersIgnoringModifiers, event.keyCode) {
    case ("n", _) where command: compose()
    case ("j", _) where command:
      guard let meeting = chosen ?? controller.agenda.headline, controller.clock.canJoin(meeting, now: controller.now)
      else { return true }
      controller.join(meeting)
    case (_, 125): model.step(1, in: CalendarPanelModel.rows(controller.agenda, running: controller.running))
    case (_, 126): model.step(-1, in: CalendarPanelModel.rows(controller.agenda, running: controller.running))
    case (_, 124) where model.selected == .options: showOptions()
    case (_, 36), (_, 76), (_, 49):
      switch model.selected {
      case .event: chosen.map(controller.show)
      case .new: compose()
      case .open: controller.openCalendar()
      case .options: showOptions()
      case nil: return false
      }
    default: return false
    }
    return true
  }
}

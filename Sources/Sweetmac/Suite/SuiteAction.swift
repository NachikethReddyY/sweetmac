import AppKit
import Dictation

/// Something a utility can do right away. The menu bar panel and Quick Find offer the same ones.
@MainActor struct SuiteAction: Identifiable {
  let title: String
  let symbol: String
  let tool: SuitePage
  var shortcut = ""
  /// Stays the same while the title changes with what the utility is doing.
  var stableKey: String? = nil
  var key: String { stableKey ?? title }
  let run: @MainActor () -> Void
  nonisolated var id: String { title }

  static func available(_ app: AppDelegate, store: UtilityStore = .shared) -> [SuiteAction] {
    var list: [SuiteAction] = []
    if store.isEnabled(.clipboard) {
      list.append(.init(title: "Clipboard", symbol: "doc.on.clipboard", tool: .clipboard, shortcut: GlobalShortcut.clipboard.key.label) {
        app.toggle()
      })
    }
    if store.isEnabled(.skyhigh) {
      list.append(.init(title: "Ask", symbol: "text.bubble", tool: .skyhigh, shortcut: GlobalShortcut.skyHigh.key.label) {
        SkyHigh.shared.open()
      })
    }
    if store.isEnabled(.autocomplete) {
      let complete = AutocompleteController.shared
      list.append(.init(title: complete.paused ? "Resume Autocomplete" : "Pause Autocomplete", symbol: "text.cursor",
        tool: .autocomplete, stableKey: "Autocomplete") { complete.paused.toggle() })
    }
    if store.isEnabled(.screenshot) {
      let keys = ShotShortcuts.shared.keys
      let recording = ShotRecorder.shared.isActive
      func shot(_ title: String, _ symbol: String, _ command: ShotCommand) {
        list.append(.init(
          title: title, symbol: symbol, tool: .screenshot, shortcut: keys[command]?.label ?? "",
          stableKey: command == .record ? "Record" : nil
        ) {
          ScreenshotController.shared.run(command)
        })
      }
      shot("Capture Area", "rectangle.dashed", .area)
      shot("Window", "macwindow", .window)
      shot("Full Screen", "display", .display)
      shot(recording ? "Stop" : "Record", recording ? "stop.circle.fill" : "record.circle", .record)
      shot("Copy Text", "text.viewfinder", .text)
      shot("Captures", "photo.stack", .history)
    }
    if store.isEnabled(.notes) {
      list.append(.init(title: "Quick Note", symbol: "note.text", tool: .notes,
        shortcut: NotesController.shared.shortcut.label) { app.showNotes() })
    }
    if store.isEnabled(.reminders) {
      list.append(.init(title: "New Timer", symbol: "plus.circle", tool: .reminders,
        shortcut: RemindersController.shared.shortcut.label) { RemindersController.shared.newReminder() })
    }
    if store.isEnabled(.cleaning) {
      list.append(.init(title: "Clean Keyboard", symbol: "keyboard", tool: .cleaning) {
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
    if store.isEnabled(.backdrop) {
      let backdrop = BackdropController.shared
      list.append(.init(title: backdrop.on ? "Clear Backdrop" : "Backdrop", symbol: "square.stack.3d.down.right", tool: .backdrop,
        shortcut: backdrop.shortcuts[0].keys.key.label, stableKey: "Backdrop") { backdrop.toggle() })
    }
    if store.isEnabled(.orbit) {
      list.append(.init(title: "Orbit", symbol: "circle.hexagongrid", tool: .orbit,
        shortcut: OrbitController.shared.shortcut.label) { OrbitController.shared.show() })
    }
    if store.isEnabled(.appring) {
      list.append(.init(title: "App Ring", symbol: "circle.dashed", tool: .appring,
        shortcut: GlobalShortcut.appRing.key.label) { AppRing.shared.open() })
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
    if store.isEnabled(.calendar) {
      list.append(.init(title: "Calendar", symbol: "calendar", tool: .calendar) { CalendarController.shared.togglePanel() })
      if CalendarController.shared.running {
        list.append(.init(title: "New Event", symbol: "calendar.badge.plus", tool: .calendar) { CalendarController.shared.newEvent() })
      }
    }
    if store.isEnabled(.battery) {
      list.append(.init(title: "Battery", symbol: "battery.75percent", tool: .battery) {
        BatteryController.shared.togglePanel()
      })
    }
    if store.isEnabled(.care) {
      list.append(.init(title: "Mac Care", symbol: "sparkles", tool: .care) { app.openCare() })
    }
    return list
  }

  /// What Quick Find adds: every page, the switches and what has no button in the panel.
  static func searchable(_ app: AppDelegate, store: UtilityStore = .shared) -> [SuiteAction] {
    var list = available(app, store: store)
    let complete = AutocompleteController.shared
    if store.isEnabled(.autocomplete), let front = NSWorkspace.shared.frontmostApplication,
      let id = front.bundleIdentifier, id != Bundle.main.bundleIdentifier, complete.allows(id) {
      list.append(.init(title: "Don’t Autocomplete in \(front.localizedName ?? id)", symbol: "text.cursor",
        tool: .autocomplete) { complete.exclude(id) })
    }
    func setting(_ title: String, _ symbol: String, _ tool: SuitePage, _ on: Bool, _ flip: @escaping @MainActor () -> Void) {
      list.append(.init(title: "\(title): Turn \(on ? "Off" : "On")", symbol: symbol, tool: tool, run: flip))
    }
    if store.isEnabled(.clipboard) {
      let cycling = ClipCycleController.shared
      setting("Cycle Recent Copies", "arrow.triangle.2.circlepath", .clipboard, cycling.enabled) { cycling.enabled.toggle() }
    }
    if store.isEnabled(.notch) {
      let notch = NotchController.shared
      let on = notch.arrangement.announces(.devices)
      setting("Bluetooth Device Alerts", "airpods", .notch, on) { notch.arrangement.announce(.devices, !on) }
    }
    if store.isEnabled(.skyhigh) {
      let sky = SkyHigh.shared
      setting("Speak Sky High Answers", "speaker.wave.2", .skyhigh, sky.speaksAnswers) { sky.speaksAnswers.toggle() }
      setting("Sky High Drawing", "scribble", .skyhigh, sky.draws) { sky.draws.toggle() }
    }
    if store.isEnabled(.focus) {
      let running = FocusController.shared.store.clock.running
      list.append(.init(title: running ? "Pause Focus" : "Start Focus", symbol: running ? "pause.fill" : "play.fill",
        tool: .focus, shortcut: FocusController.shared.shortcut.label) { FocusController.shared.toggle() })
    }
    if store.isEnabled(.dictation) {
      list.append(.init(title: "Paste Last Dictation", symbol: "mic", tool: .dictation, shortcut: "⌃⌥⇧Z") {
        Dictation.shared.run(.pasteLast)
      })
    }
    if store.isEnabled(.switches) {
      let switches = MacSwitches.shared
      switches.refresh()
      list += switches.available.filter { !($0 == .clean && store.isEnabled(.cleaning)) }.map { item in
        let title = item.momentary ? item.rawValue : "\(item.rawValue): Turn \(switches.on.contains(item) ? "Off" : "On")"
        return .init(title: title, symbol: item.symbol, tool: .switches) { switches.flip(item) }
      }
      let awake = KeepAwake.shared
      func keep(_ title: String, _ symbol: String, _ run: @escaping @MainActor () -> Void) {
        list.append(.init(title: title, symbol: symbol, tool: .switches, run: run))
      }
      for (name, minutes) in [("15 Minutes", 15), ("1 Hour", 60), ("2 Hours", 120), ("5 Hours", 300)] {
        keep("Keep Awake for \(name)", MacSwitch.awake.symbol) { awake.start(minutes: minutes) }
      }
      keep("Keep Awake with Lid Closed: Turn \(awake.lid == .off ? "On" : "Off")", "laptopcomputer") {
        awake.setLid(awake.lid == .off)
        // Anything refused is explained on the page.
        if awake.problem != nil { NotificationCenter.default.post(name: .openPage, object: SuitePage.switches) }
      }
      keep("Move Pointer While Away: Turn \(awake.rules.nudge ? "Off" : "On")", "cursorarrow.motionlines") {
        awake.rules.nudge.toggle()
        if awake.rules.nudge && !AXIsProcessTrusted() { Permission.accessibility.request {} }
      }
    }
    if store.isEnabled(.windows) {
      let shortcuts = WindowShortcuts.shared
      list += shortcuts.all.map { command in
        let title = shortcuts.title(for: command)
        return .init(title: title, symbol: "macwindow", tool: .windows,
          shortcut: shortcuts.shortcut(command)?.label ?? "", stableKey: "window." + command.id) {
          WindowController.shared.perform(command)
        }
      }
    }
    list += SuitePage.allCases.filter { $0 != .library && (!SuitePage.tools.contains($0) || store.isInstalled($0)) }.map { page in
      .init(title: "Open \(page.rawValue)", symbol: page.symbol, tool: page) {
        NotificationCenter.default.post(name: .openPage, object: page)
      }
    }
    return list
  }
}

import SwiftUI

/// Something that can be put on the menu bar panel.
@MainActor struct MenuControl: Identifiable {
  enum Kind {
    case action(SuiteAction)
    case toggle(MacSwitch)
    /// Related actions that share one tile.
    case group([SuiteAction])
    case focus, timers, battery, playing, volume, brightness, calendar
  }

  enum Category: String, CaseIterable {
    case live = "Live"
    case capture = "Capture"
    case tools = "Tools"
    case switches = "Switches"
  }

  let id: String
  let title: String
  let symbol: String
  let colors: [Color]
  let category: Category
  /// The first one is what it gets when added.
  let sizes: [TileSize]
  let kind: Kind

  /// Everything this Mac can put on the panel now.
  static func catalog(_ app: AppDelegate, store: UtilityStore = .shared, live: MenuLive) -> [MenuControl] {
    var list: [MenuControl] = []
    let actions = SuiteAction.available(app, store: store)
    func module(
      _ id: String, _ title: String, _ symbol: String, _ colors: [Color], _ sizes: [TileSize], _ kind: Kind,
      _ category: Category = .live
    ) {
      list.append(.init(id: id, title: title, symbol: symbol, colors: colors, category: category, sizes: sizes, kind: kind))
    }

    if store.isEnabled(.focus) {
      module("focus", "Focus", "rhombus.fill", SuitePage.focus.gradient, [.large, .wide, .small], .focus)
    }
    module("playing", "Now Playing", "music.note", [Color(red: 1, green: 0.4, blue: 0.55), Color(red: 0.85, green: 0.12, blue: 0.36)],
      [.large, .wide, .full], .playing)
    if store.isEnabled(.reminders) {
      module("timers", "Timers", "timer", SuitePage.reminders.gradient, [.wide, .small], .timers)
    }
    if store.isEnabled(.battery), BatteryReading.hasBattery {
      module("battery", "Battery", "battery.75percent", SuitePage.battery.gradient, [.wide, .small], .battery)
    }
    if store.isEnabled(.calendar) {
      module("calendar", "Next Event", "calendar", SuitePage.calendar.gradient, [.full, .wide], .calendar)
    }
    module("volume", "Volume", "speaker.wave.2.fill", SuitePage.clipboard.gradient, [.full, .wide], .volume)
    if live.hasBrightness {
      module("brightness", "Display", "sun.max.fill", [.orange, Color(red: 0.93, green: 0.42, blue: 0.05)],
        [.full, .wide], .brightness)
    }

    let shots = actions.filter { $0.tool == .screenshot }
    if !shots.isEmpty {
      module("capture", "Capture", "camera.viewfinder", SuitePage.screenshot.gradient, [.full, .wide], .group(shots), .capture)
    }
    let floats = actions.filter { $0.tool == .float }
    if !floats.isEmpty {
      module("float", "Float", "pip.fill", SuitePage.float.gradient, [.wide, .full], .group(floats), .tools)
    }
    // Battery and Calendar are live tiles above.
    for action in actions where action.tool != .battery && action.title != "Calendar" {
      module(
        "action.\(action.key.lowercased())", action.title, action.symbol, action.tool.gradient, [.small, .wide],
        .action(action), action.tool == .screenshot ? .capture : .tools)
    }
    if store.isEnabled(.switches) {
      let switches = MacSwitches.shared
      // Cleaning has its own action, so the switch would be a second button for the same thing.
      for item in switches.available where !(item == .clean && store.isEnabled(.cleaning)) {
        module("switch.\(item)", item.short, item.symbol, item.colors, [.small, .wide], .toggle(item), .switches)
      }
    }
    return list
  }
}

extension MacSwitch {
  var colors: [Color] {
    func rgb(_ red: Double, _ green: Double, _ blue: Double) -> Color { Color(red: red, green: green, blue: blue) }
    return switch self {
    case .awake: [rgb(1, 0.62, 0.25), rgb(0.85, 0.38, 0.05)]
    case .dark: [rgb(0.48, 0.45, 0.95), rgb(0.27, 0.22, 0.7)]
    case .night: [rgb(1, 0.72, 0.2), rgb(0.91, 0.5, 0.02)]
    case .mute: [rgb(1, 0.45, 0.42), rgb(0.85, 0.17, 0.18)]
    case .bright: [rgb(0.98, 0.7, 0.12), rgb(0.86, 0.46, 0)]
    case .icons, .hidden: [rgb(0.36, 0.66, 1), rgb(0.06, 0.36, 0.85)]
    case .saver: [rgb(0.3, 0.75, 0.82), rgb(0.04, 0.46, 0.58)]
    case .clean: [rgb(0.4, 0.8, 0.9), rgb(0.05, 0.5, 0.65)]
    case .focus: [rgb(0.68, 0.45, 0.95), rgb(0.45, 0.2, 0.78)]
    case .keys: [rgb(1, 0.45, 0.65), rgb(0.8, 0.15, 0.45)]
    }
  }
}

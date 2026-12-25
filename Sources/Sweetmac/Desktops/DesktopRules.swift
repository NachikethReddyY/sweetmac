import CoreGraphics
import Foundation

/// A window as the desktops know it. Frames count down from the top of the main screen, as both
/// Accessibility and the window server do.
struct DesktopWindow: Codable, Equatable {
  /// The window server's number for it. It lasts as long as the window does.
  var id: CGWindowID
  /// Zero once its app has quit. It is kept so the window can be known by its title next time.
  var pid: pid_t
  var app: String
  var title = ""
  /// Where it goes. While it is tucked away this is the place to put it back to.
  var frame: CGRect
  var desktop: UUID
  /// Past the edge of the screen. Saved before the window moves, so a crash can't strand it.
  var tucked = false
  /// Whether it was on screen when its app last was. Not so for minimised ones and tabs behind others.
  var shown = true
}

/// What desktops decide, apart from the windows themselves.
enum DesktopRules {
  // MARK: Switching

  struct App: Equatable {
    var pid: pid_t
    var id: String
    var hidden = false
  }

  struct Plan: Equatable {
    var hide: [pid_t] = []
    var show: [pid_t] = []
    var tuck: [CGWindowID] = []
    var restore: [CGWindowID] = []
  }

  /// What to do for only one desktop's windows to show. An app with windows on it stays, with its
  /// others tucked away; one without is hidden. An app whose windows aren't known goes whole.
  static func plan(
    for id: UUID, desktops: [Desktop], windows: [DesktopWindow], apps: [App], everywhere: Set<String> = []
  ) -> Plan {
    var plan = Plan()
    for app in apps {
      let mine = windows.filter { $0.pid == app.pid && $0.app == app.id }
      if everywhere.contains(app.id) {
        plan.show.append(app.pid)
        plan.restore += mine.filter(\.tucked).map(\.id)
      } else if mine.isEmpty {
        let holds = desktops.filter { $0.apps.contains(app.id) }
        if holds.contains(where: { $0.id == id }) {
          plan.show.append(app.pid)
        } else if !holds.isEmpty {
          plan.hide.append(app.pid)
        }
      } else if mine.contains(where: { $0.desktop == id }) {
        plan.show.append(app.pid)
        plan.restore += mine.filter { $0.desktop == id && $0.tucked }.map(\.id)
        // macOS brings tucked windows back on screen as it unhides an app, so those go again.
        plan.tuck += mine.filter { $0.desktop != id && ($0.tucked ? app.hidden : $0.shown) }.map(\.id)
      } else {
        plan.hide.append(app.pid)
      }
    }
    return plan
  }

  /// The desktop to go to when an app is chosen. Nil to stay, as when it has a window here.
  static func home(
    of pid: pid_t, app: String, windows: [DesktopWindow], current: UUID, last: UUID?, everywhere: Set<String> = []
  ) -> UUID? {
    let homes = windows.filter { $0.pid == pid && $0.app == app }.map(\.desktop)
    guard !everywhere.contains(app), !homes.contains(current) else { return nil }
    return homes.first { $0 == last } ?? homes.first
  }

  // MARK: Watching

  /// A window on screen, as the window server lists them, front to back.
  struct Seen: Equatable {
    var id: CGWindowID
    var pid: pid_t
    var app: String
    var frame: CGRect
    /// Only with Screen Recording allowed.
    var title: String?
  }

  enum Step: Equatable {
    case stay
    /// A window that lives on another desktop was chosen.
    case go(UUID, CGWindowID)
    /// The front app fell back to a tucked window, so one that is here should have the keyboard.
    case raise(CGWindowID)
    /// Windows are showing, or tucked away, that shouldn't be.
    case settle
    /// The front app's last window here was closed.
    case hide(pid_t)
  }

  struct Look: Equatable {
    var windows: [DesktopWindow]
    var step = Step.stay
    /// Tucked windows that something put back on screen.
    var loose: [CGWindowID] = []
  }

  /// Compares what is on screen with a second ago. Only what changed counts, so nothing done here
  /// can set itself off again.
  static func look(
    at now: [Seen], before: [Seen]?, windows: [DesktopWindow], current: UUID, front: pid_t?, hidden: Set<pid_t> = [],
    spaceChanged: Bool = false, screens: [CGRect], everywhere: Set<String> = []
  ) -> Look {
    var look = Look(windows: windows)
    let owners = Dictionary(windows.map { ($0.id, ($0.pid, $0.app)) }, uniquingKeysWith: { first, _ in first })
    // The window server can recycle an ID after the original window closes.
    let now = now.filter { seen in owners[seen.id].map { $0 == (seen.pid, seen.app) } ?? true }
    let here = Set(now.map(\.id)), were = Set((before ?? []).map(\.id))
    let gone = were.subtracting(here)
    let place = Dictionary(windows.indices.map { (windows[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
    // Another of macOS's own Spaces, or a full-screen app, takes windows away without closing them.
    if !spaceChanged {
      for id in gone {
        if let at = place[id], !hidden.contains(windows[at].pid) { look.windows[at].shown = false }
      }
    }
    for seen in now {
      guard let at = place[seen.id] else { continue }
      look.windows[at].shown = true
      if let title = seen.title, !title.isEmpty { look.windows[at].title = title }
      if look.windows[at].tucked {
        if !everywhere.contains(seen.app), look.windows[at].desktop != current, !isAway(seen.frame, from: screens) {
          look.loose.append(seen.id)
        }
      } else if !isAway(seen.frame, from: screens, slack: 2) {
        look.windows[at].frame = seen.frame
      }
    }

    let first = front.flatMap { pid in now.first { $0.pid == pid } }
    for seen in now where !were.contains(seen.id) {
      guard let at = place[seen.id], !look.windows[at].tucked, look.windows[at].desktop != current,
        !everywhere.contains(seen.app)
      else { continue }
      // Another tab of a window that is here. Each tab is a window of its own to macOS.
      let sibling = !spaceChanged && gone.contains { id in
        place[id].map { windows[$0].pid == seen.pid && windows[$0].desktop == current && isSame(windows[$0].frame, seen.frame) }
          ?? false
      }
      if sibling {
        look.windows[at].desktop = current
      } else if seen.id == first?.id, before != nil, !spaceChanged {
        look.step = .go(look.windows[at].desktop, seen.id)
      } else if look.step == .stay {
        look.step = .settle
      }
    }
    if look.step == .stay, look.windows.contains(where: { here.contains($0.id) && $0.tucked && $0.desktop == current }) {
      look.step = .settle
    }

    // The front app's own window changed to one that is tucked away.
    guard look.step == .stay, !spaceChanged, let first, let at = place[first.id], look.windows[at].tucked,
      look.windows[at].desktop != current, !everywhere.contains(first.app),
      let previous = (before ?? []).first(where: { $0.pid == first.pid }), previous.id != first.id,
      let from = place[previous.id], windows[from].desktop == current
    else { return look }
    if here.contains(previous.id) {
      look.step = .go(look.windows[at].desktop, first.id)
    } else if let next = now.first(where: { seen in
      seen.pid == first.pid && place[seen.id].map { look.windows[$0].desktop == current } ?? true
    }) {
      look.step = .raise(next.id)
    } else {
      look.step = .hide(first.pid)
    }
    return look
  }

  // MARK: Belonging

  /// Gives a window seen for the first time a desktop: the one it was on before its app quit, the
  /// one its app was put on if the app just opened, or else `current`.
  static func adopt(
    _ window: DesktopWindow, into windows: inout [DesktopWindow], current: UUID, desktops: [Desktop],
    pin: UUID? = nil, screens: [CGRect]
  ) {
    guard !windows.contains(where: { $0.id == window.id && $0.pid == window.pid }) else { return }
    var next = window
    next.desktop = current
    let known = Set(desktops.map(\.id))
    let old = windows.indices.filter {
      windows[$0].pid == 0 && windows[$0].app == window.app && windows[$0].title == window.title
        && !window.title.isEmpty && known.contains(windows[$0].desktop)
    }
    // An app that quit with its window tucked may open it out there again.
    let away = isAway(window.frame, from: screens, slack: 2)
    let atFrame = old.filter { isSame(windows[$0].frame, window.frame) }
    let match = atFrame.count == 1 ? atFrame.first : (old.count == 1 ? old.first : nil)
    if let match {
      next.desktop = windows[match].desktop
      if away { next.frame = windows[match].frame }
      windows.remove(at: match)
    } else if let pin, known.contains(pin) {
      next.desktop = pin
    }
    next.tucked = away
    // The number may be left over from a window that has gone.
    windows.removeAll { $0.id == next.id }
    windows.append(next)
  }

  /// Which records still have their window. Those of apps that quit are kept without one, up to a
  /// point; those closed in an app that is still open are forgotten.
  static func prune(_ windows: [DesktopWindow], open: [CGWindowID: pid_t], running: [pid_t: String]) -> [DesktopWindow] {
    var kept: [String: Int] = [:]
    return windows.reversed().compactMap { window -> DesktopWindow? in
      var window = window
      if window.pid != 0 {
        if open[window.id] == window.pid, running[window.pid] == window.app { return window }
        if running[window.pid] == window.app { return nil }
        window.pid = 0
        window.id = 0
        window.tucked = false
      }
      kept[window.app, default: 0] += 1
      return window.title.isEmpty || kept[window.app, default: 0] > 12 ? nil : window
    }.reversed()
  }

  /// Moves a window, along with the tabs behind it.
  static func move(_ id: CGWindowID, to desktop: UUID, in windows: inout [DesktopWindow]) {
    guard id != 0, let window = windows.first(where: { $0.id == id && $0.pid != 0 }) else { return }
    for at in windows.indices
    where windows[at].id == id
      || (windows[at].pid == window.pid && windows[at].app == window.app && !windows[at].shown && windows[at].desktop == window.desktop
        && isSame(windows[at].frame, window.frame))
    {
      windows[at].desktop = desktop
    }
  }

  // MARK: Places

  static func isSame(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
  }

  /// Whether no more than a sliver of a window shows. macOS insists on some of it.
  static func isAway(_ frame: CGRect, from screens: [CGRect], slack: CGFloat = 45) -> Bool {
    screens.allSatisfy { screen in
      let shown = screen.intersection(frame)
      return shown.isNull || min(shown.width, shown.height) <= slack
    }
  }

  /// Where a window is tucked: past a bottom corner, with one point left on screen. It is the corner
  /// of its own screen unless another screen is there, which would show it.
  static func corner(for frame: CGRect, screens: [CGRect]) -> CGPoint {
    let middle = CGPoint(x: frame.midX, y: frame.midY)
    let own = screens.filter { $0.contains(middle) } + screens.filter { !$0.contains(middle) }
    let corners = own.flatMap {
      [CGPoint(x: $0.maxX - 1, y: $0.maxY - 1), CGPoint(x: $0.minX + 1 - frame.width, y: $0.maxY - 1)]
    }
    func seen(_ corner: CGPoint) -> CGFloat {
      // macOS keeps title bars above the Dock, so it ends up a little higher than asked.
      let area = CGRect(x: corner.x, y: corner.y - 160, width: frame.width, height: frame.height + 160)
      return screens.reduce(0) { sum, screen in
        let shown = screen.intersection(area)
        return shown.isNull || shown.width <= 1 ? sum : sum + shown.width * shown.height
      }
    }
    // `min` keeps the first of equals, which is on its own screen.
    return corners.min { seen($0) < seen($1) } ?? frame.origin
  }

  /// Where to put a window back: exactly where it was if you could reach it there, or else inside the
  /// nearest screen, as when a display has been unplugged. `areas` leave out the menu bar and the Dock.
  static func reachable(_ frame: CGRect, screens: [CGRect], areas: [CGRect]) -> CGRect {
    let title = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 28)
    let found = screens.contains { screen in
      let shown = screen.intersection(title)
      return !shown.isNull && shown.width >= min(60, frame.width) && shown.height >= 10
    }
    func distance(_ area: CGRect) -> CGFloat { hypot(area.midX - frame.midX, area.midY - frame.midY) }
    guard !found, let area = areas.min(by: { distance($0) < distance($1) }) else { return frame }
    let size = CGSize(width: min(frame.width, area.width), height: min(frame.height, area.height))
    return CGRect(
      x: min(max(frame.minX, area.minX), area.maxX - size.width),
      y: min(max(frame.minY, area.minY), area.maxY - size.height), width: size.width, height: size.height)
  }
}

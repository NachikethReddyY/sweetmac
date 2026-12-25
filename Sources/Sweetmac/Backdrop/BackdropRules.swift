import CoreGraphics

/// Decides what stays clear. Everything here works on plain values, so it can be tested without
/// touching a real window.
enum BackdropRules {
  /// An ordinary window as the window server lists it. Frames count down from the top of the main screen.
  struct Seen: Equatable {
    var id: Int
    var pid: pid_t
    var app: String?
    var frame: CGRect
    var layer = 0
    /// A thumbnail in the Stage Manager strip.
    var strip = false
  }

  /// Where the cover goes: directly below `below`, with a patch over each window that sits higher
  /// up between two clear ones.
  struct Plan: Equatable {
    var below: Int
    var patches: [Int] = []
  }

  struct Options {
    var appWide = false
    var groups: [Set<String>] = []
    var ignored: Set<String> = []
    var blursStrip = false
  }

  /// Questions and permission prompts from macOS. They are never covered, even when another window
  /// has been clicked in front of them.
  static let prompts: Set<String> = [
    "com.apple.SecurityAgent", "com.apple.UserNotificationCenter", "com.apple.coreservices.uiagent",
    "com.apple.LocalAuthentication.UIAgent", "com.apple.coreautha", "com.apple.loginwindow",
    "com.apple.accessibility.universalAccessAuthWarn",
  ]

  /// Past this many patches, the windows furthest back are left to blur instead.
  static let mostPatches = 6

  /// The window in use: the highest one of the app in front. Tiny ones are only helpers.
  static func front(of pid: pid_t, in windows: [Seen]) -> Seen? {
    let own = windows.filter { $0.pid == pid && $0.layer == 0 && !$0.strip }
    return own.first { $0.frame.width >= 80 && $0.frame.height >= 60 } ?? own.first
  }

  /// `windows` run from front to back.
  static func plan(_ windows: [Seen], front: Seen, options: Options) -> Plan {
    let clear = windows.map { isClear($0, front: front, options: options, in: windows) }
    var marks = clear.indices.filter { clear[$0] }
    func patches(above last: Int) -> [Int] {
      (0..<last).filter { index in
        let window = windows[index]
        if clear[index] || (window.strip && !options.blursStrip) { return false }
        // Behind a single clear window there is nothing of it to see.
        return !(0..<index).contains { clear[$0] && windows[$0].frame.contains(window.frame) }
      }
    }
    while marks.count > 1, let last = marks.last, patches(above: last).count > mostPatches {
      // Never give up the window in use or a question from macOS.
      if windows[last].id == front.id || prompts.contains(windows[last].app ?? "") { break }
      marks.removeLast()
    }
    guard let last = marks.last else { return Plan(below: front.id) }
    return Plan(below: windows[last].id, patches: patches(above: last).prefix(mostPatches).map { windows[$0].id })
  }

  private static func isClear(_ window: Seen, front: Seen, options: Options, in windows: [Seen]) -> Bool {
    if window.id == front.id { return true }
    if window.strip { return false }
    if let app = window.app, prompts.contains(app) || options.ignored.contains(app) { return true }
    if window.pid == front.pid { return options.appWide || holds(window, front) }
    guard let app = window.app, let own = front.app else { return false }
    return options.groups.contains { $0.contains(app) && $0.contains(own) }
  }

  /// A sheet is a window of its own, centred over the one it belongs to, which has to stay clear too.
  static func holds(_ parent: Seen, _ sheet: Seen) -> Bool {
    parent.frame != sheet.frame && parent.frame.insetBy(dx: -1, dy: -1).contains(sheet.frame)
      && abs(parent.frame.midX - sheet.frame.midX) <= 2
  }

  /// Nothing behind a window this large can be seen. This is also how full screen looks from here.
  static func fills(_ window: CGRect, _ screen: CGRect, top: CGFloat) -> Bool {
    window.minX <= screen.minX + 1 && window.maxX >= screen.maxX - 1 && window.maxY >= screen.maxY - 1
      && window.minY <= screen.minY + top + 1
  }

  /// The screen most of a window is on.
  static func home(of window: CGRect, in screens: [CGRect]) -> Int? {
    let areas = screens.map { screen -> CGFloat in
      let shared = screen.intersection(window)
      return shared.isNull ? 0 : shared.width * shared.height
    }
    guard let best = areas.max(), best > 0 else { return nil }
    return areas.firstIndex(of: best)
  }

  struct Screen {
    var frame: CGRect
    /// How tall the camera housing or menu bar is, which full screen windows stop below.
    var top: CGFloat = 0
  }

  struct Cover: Equatable {
    var below: Int
    var frame: CGRect
  }

  /// What should be on screen. `covers` is keyed by the screen's place in the list.
  struct Decision: Equatable {
    var covers: [Int: Cover] = [:]
    var patches: [Int] = []
  }

  /// Nothing is covered while the app in front has no window, is ignored, or fills the screen.
  static func decide(
    _ windows: [Seen], pid: pid_t, screens: [Screen], each: Bool, options: Options
  ) -> Decision {
    guard let front = front(of: pid, in: windows), !options.ignored.contains(front.app ?? "") else { return Decision() }
    let frames = screens.map(\.frame)
    let strip = options.blursStrip ? [] : windows.filter(\.strip).map(\.frame)
    var decision = Decision()
    func cover(_ index: Int, _ plan: Plan, _ window: Seen) {
      guard !fills(window.frame, frames[index], top: screens[index].top) else { return }
      decision.covers[index] = Cover(below: plan.below, frame: trim(frames[index], around: strip))
    }
    guard each else {
      let all = plan(windows, front: front, options: options)
      for index in screens.indices { cover(index, all, front) }
      if !decision.covers.isEmpty { decision.patches = all.patches }
      return decision
    }
    let homes = windows.map { home(of: $0.frame, in: frames) }
    for index in screens.indices {
      let here = windows.indices.filter { homes[$0] == index }.map { windows[$0] }
      let top = here.contains(front) ? front : here.first {
        !$0.strip && $0.layer == 0 && $0.frame.width >= 80 && $0.frame.height >= 60
      }
      guard let top, !options.ignored.contains(top.app ?? "") else { continue }
      let own = plan(here, front: top, options: options)
      cover(index, own, top)
      if decision.covers[index] != nil { decision.patches += own.patches }
    }
    return decision
  }

  /// Leaves the side of the screen the Stage Manager strip is on uncovered.
  static func trim(_ screen: CGRect, around strip: [CGRect]) -> CGRect {
    let here = strip.filter { screen.intersects($0) && $0.width < screen.width * 0.35 }
    guard let first = here.first else { return screen }
    let all = here.dropFirst().reduce(first) { $0.union($1) }
    if all.midX < screen.midX {
      let edge = min(all.maxX + 8, screen.midX)
      return CGRect(x: edge, y: screen.minY, width: screen.maxX - edge, height: screen.height)
    }
    let edge = max(all.minX - 8, screen.midX)
    return CGRect(x: screen.minX, y: screen.minY, width: edge - screen.minX, height: screen.height)
  }

  /// Whether the cover is still right behind the window it belongs under. `order` runs front to back.
  /// Covers of other screens can lie in between.
  static func isPlaced(_ cover: Int, below window: Int, in order: [Int], covers: Set<Int>) -> Bool {
    let order = order.filter { $0 == cover || !covers.contains($0) }
    guard let at = order.firstIndex(of: window), let own = order.firstIndex(of: cover) else { return false }
    return own == at + 1
  }
}

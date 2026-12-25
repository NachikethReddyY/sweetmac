import AppKit

/// Sweetmac's own ordinary windows, such as its main one, Studio and Notes, which belong to desktops
/// like any other. Panels, the notch, the shelves and whatever floats above other apps do not.
@MainActor final class OwnWindows {
  private var homes: [ObjectIdentifier: UUID] = [:]
  /// Taken off the screen here, so they are known from ones that were closed.
  private var away: Set<ObjectIdentifier> = []

  static func isOrdinary(_ window: NSWindow) -> Bool {
    !(window is NSPanel) && window.styleMask.contains(.titled) && window.level == .normal
  }

  private var all: [NSWindow] { NSApp.windows.filter(Self.isOrdinary) }

  /// The one in use, if Sweetmac is in front.
  var front: NSWindow? {
    guard NSApp.isActive else { return nil }
    return NSApp.orderedWindows.first { Self.isOrdinary($0) && $0.isVisible }
  }

  func window(_ number: Int?) -> NSWindow? { all.first { $0.windowNumber == number } }

  /// One that has appeared, or been opened again while it was away, belongs here.
  func look(on desktop: UUID) {
    let all = all
    let known = Set(all.map(ObjectIdentifier.init))
    homes = homes.filter { known.contains($0.key) }
    away.formIntersection(known)
    for window in all where window.isVisible {
      let id = ObjectIdentifier(window)
      if away.remove(id) != nil || homes[id] == nil { homes[id] = desktop }
    }
  }

  func show(only desktop: UUID) {
    for window in all {
      let id = ObjectIdentifier(window)
      guard let home = homes[id] else { continue }
      if home == desktop {
        if away.remove(id) != nil { window.orderFront(nil) }
      } else if window.isVisible, window.attachedSheet == nil {
        away.insert(id)
        window.orderOut(nil)
      }
    }
  }

  func move(_ window: NSWindow, to desktop: UUID) { homes[ObjectIdentifier(window)] = desktop }

  func replace(_ gone: UUID, with desktop: UUID) {
    homes = homes.mapValues { $0 == gone ? desktop : $0 }
  }

  /// Where to go when Sweetmac is chosen and has nothing here. Nil if it has.
  var elsewhere: UUID? {
    let all = all
    guard !all.contains(where: \.isVisible) else { return nil }
    return all.first { away.contains(ObjectIdentifier($0)) }.flatMap { homes[ObjectIdentifier($0)] }
  }

  func stop() {
    for window in all where away.contains(ObjectIdentifier(window)) { window.orderFront(nil) }
    away = []
    homes = [:]
  }
}

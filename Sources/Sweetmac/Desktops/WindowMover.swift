import AppKit
import ApplicationServices

/// Moves other apps' windows through Accessibility, away from the main thread and every app at once,
/// so that the wait is never for more than the slowest.
enum WindowMover {
  /// One at a time, so a second switch can't overtake the first.
  static let queue = DispatchQueue(label: "Sweetmac.WindowMover", qos: .userInteractive)

  struct Move {
    let id: CGWindowID
    /// Nil until its app has been asked for it.
    let element: AXUIElement?
    let to: CGRect
    /// Past the edge of the screen, rather than back from it.
    let away: Bool
  }

  /// Everything to do in one app.
  struct Job {
    let app: NSRunningApplication
    var moves: [Move] = []
    var hide = false
    var show = false
    /// Gives the app the keyboard, in this window if it has one.
    var leads = false
    var front: (id: CGWindowID, element: AXUIElement?)?
  }

  enum Outcome { case done, failed, gone }

  // MARK: Windows by number

  private static let number: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError)? = {
    // Private, but the only way from an Accessibility window to the window server's.
    dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow").map {
      unsafeBitCast($0, to: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError).self)
    }
  }()

  /// Whether single windows can be told apart and moved.
  static var works: Bool { number != nil && AXIsProcessTrusted() }

  static func id(of window: AXUIElement) -> CGWindowID? {
    var id: CGWindowID = 0
    guard let number, number(window, &id) == .success, id != 0 else { return nil }
    return id
  }

  /// The owner of each window that still exists, on screen or not.
  static func open(_ ids: [CGWindowID]) -> [CGWindowID: (pid: pid_t, frame: CGRect, shown: Bool)] {
    guard !ids.isEmpty else { return [:] }
    var values = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
    let list = values.withUnsafeMutableBufferPointer { CFArrayCreate(nil, $0.baseAddress, $0.count, nil) }
    let found = list.flatMap { CGWindowListCreateDescriptionFromArray($0) } as? [[String: Any]] ?? []
    var open: [CGWindowID: (pid: pid_t, frame: CGRect, shown: Bool)] = [:]
    for window in found {
      guard let id = window[kCGWindowNumber as String] as? CGWindowID, let pid = window[kCGWindowOwnerPID as String] as? pid_t,
        let bounds = window[kCGWindowBounds as String], let frame = CGRect(dictionaryRepresentation: bounds as! CFDictionary)
      else { continue }
      open[id] = (pid, frame, window[kCGWindowIsOnscreen as String] as? Bool ?? false)
    }
    return open
  }

  // MARK: Moving

  /// Does every job, and says how each move went.
  static func run(_ jobs: [Job], screens: [CGRect]) -> [CGWindowID: Outcome] {
    var results = [[CGWindowID: Outcome]](repeating: [:], count: jobs.count)
    results.withUnsafeMutableBufferPointer { slots in
      let slots = Slots(slots: slots, jobs: jobs)
      DispatchQueue.concurrentPerform(iterations: slots.jobs.count) { slots.slots[$0] = run(slots.jobs[$0], screens: screens) }
    }
    return results.reduce(into: [:]) { $0.merge($1) { first, _ in first } }
  }

  /// Each job writes only its own slot.
  private struct Slots: @unchecked Sendable {
    let slots: UnsafeMutableBufferPointer<[CGWindowID: Outcome]>
    let jobs: [Job]
  }

  private static func run(_ job: Job, screens: [CGRect]) -> [CGWindowID: Outcome] {
    if job.hide {
      job.app.hide()
      return [:]
    }
    let pid = job.app.processIdentifier
    let owners = open(job.moves.map(\.id) + (job.front.map { [$0.id] } ?? []))
    var elements: [CGWindowID: AXUIElement] = [:]
    for move in job.moves where owners[move.id]?.pid == pid {
      if let element = move.element, id(of: element) == move.id { elements[move.id] = element }
    }
    if let front = job.front, elements[front.id] == nil, owners[front.id]?.pid == pid,
      let element = front.element, id(of: element) == front.id
    {
      elements[front.id] = element
    }
    if job.moves.contains(where: { owners[$0.id]?.pid == pid && elements[$0.id] == nil })
      || job.front.map({ owners[$0.id]?.pid == pid && elements[$0.id] == nil }) == true
    {
      for found in Switcher.find(pid) where found.id != 0 && elements[found.id] == nil { elements[found.id] = found.window }
    }

    var outcome: [CGWindowID: Outcome] = [:]
    for move in job.moves {
      if let owner = owners[move.id], owner.pid != pid {
        outcome[move.id] = .gone
        continue
      }
      guard let element = elements[move.id] else {
        outcome[move.id] = .failed
        continue
      }
      let result = put(element, move, screens: screens)
      outcome[move.id] = result == .success ? .done : .failed
      // An app that has stopped responding would take as long over each of the others.
      if result == .cannotComplete {
        for rest in job.moves where outcome[rest.id] == nil { outcome[rest.id] = .failed }
        break
      }
    }
    if job.show { job.app.unhide() }
    if job.leads { raise(job.front.flatMap { owners[$0.id]?.pid == pid ? elements[$0.id] : nil }, of: pid) }
    if job.show {
      hold(job.moves.filter { outcome[$0.id] == .done }, elements, owner: pid, screens: screens, outcome: &outcome)
    }
    return outcome
  }

  private static func put(_ window: AXUIElement, _ move: Move, screens: [CGRect]) -> AXError {
    AXUIElementSetMessagingTimeout(window, 0.1)
    var origin = move.to.origin
    guard let position = AXValueCreate(.cgPoint, &origin) else { return .failure }
    let result = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
    guard result == .success, !move.away else { return result }
    guard let now = frame(of: window) else { return .cannotComplete }
    // Its size only changes when the display it was on has gone.
    if abs(now.width - move.to.width) > 1 || abs(now.height - move.to.height) > 1 {
      var size = move.to.size
      if let extent = AXValueCreate(.cgSize, &size) {
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
      }
    }
    guard let last = frame(of: window) else { return .cannotComplete }
    return DesktopRules.isAway(last, from: screens, slack: 2) ? .failure : .success
  }

  /// macOS pulls windows on screen as it unhides their app, within a frame or two. This waits for
  /// that and puts them where they belong again.
  private static func hold(
    _ moves: [Move], _ elements: [CGWindowID: AXUIElement], owner: pid_t, screens: [CGRect],
    outcome: inout [CGWindowID: Outcome]
  ) {
    guard !moves.isEmpty else { return }
    let ids = moves.map(\.id)
    var steady = 0
    for _ in 0..<40 where steady < 3 {
      usleep(5000)
      let now = open(ids)
      var fine = true
      for move in moves where outcome[move.id] != .gone {
        guard let window = now[move.id] else {
          outcome[move.id] = .failed
          fine = false
          continue
        }
        guard window.pid == owner else {
          outcome[move.id] = .gone
          continue
        }
        let away = DesktopRules.isAway(window.frame, from: screens, slack: move.away ? 45 : 2)
        let right = move.away ? away : DesktopRules.isSame(window.frame, move.to)
        // Some apps enforce their own window size. A reachable restored window is still usable.
        outcome[move.id] = away == move.away ? .done : .failed
        if !right {
          fine = false
          if let element = elements[move.id], put(element, move, screens: screens) == .cannotComplete { return }
        }
      }
      steady = fine ? steady + 1 : 0
    }
  }

  static func raise(_ window: AXUIElement?, of pid: pid_t) {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.1)
    if let window { AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue) }
    // `activate()` is ignored from an app that isn't in front; this is not.
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    if let window { AXUIElementPerformAction(window, kAXRaiseAction as CFString) }
  }

  private static func frame(of window: AXUIElement) -> CGRect? {
    var answer: CFArray?, origin = CGPoint.zero, size = CGSize.zero
    guard AXUIElementCopyMultipleAttributeValues(
        window, [kAXPositionAttribute, kAXSizeAttribute] as CFArray, [], &answer) == .success,
      let values = answer as? [AnyObject], values.count == 2,
      CFGetTypeID(values[0]) == AXValueGetTypeID(), CFGetTypeID(values[1]) == AXValueGetTypeID(),
      AXValueGetValue(values[0] as! AXValue, .cgPoint, &origin), AXValueGetValue(values[1] as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: origin, size: size)
  }
}

import ApplicationServices
import Carbon.HIToolbox
import SwiftUI

/// Decides which events to hold back while the keyboard is being wiped.
struct KeyLock {
  /// Media, brightness and volume keys arrive as this type, which CGEventType doesn't name.
  static let systemDefined: UInt32 = 14
  private var pressed: Set<Int64> = []

  mutating func swallows(_ type: CGEventType, key: Int64) -> Bool {
    switch type {
    case .keyDown:
      pressed.insert(key)
      return true
    case .keyUp:
      // A key already down when the lock began must still be released.
      return pressed.remove(key) != nil
    case .flagsChanged: return true
    default: return type.rawValue == Self.systemDefined
    }
  }
}

@MainActor final class CleaningController: ObservableObject {
  static let shared = CleaningController()
  static let minuteChoices = [1, 2, 5, 10]

  private let defaults: UserDefaults
  /// The keyboard always comes back by itself, in case the screen or pointer is out of reach.
  @Published var minutes: Int { didSet { defaults.set(minutes, forKey: "cleaningMinutes") } }
  @Published var blackScreen: Bool { didSet { defaults.set(blackScreen, forKey: "cleaningBlack") } }
  @Published private(set) var until: Date?
  @Published private(set) var problem: String?

  private var port: CFMachPort?
  private var source: CFRunLoopSource?
  private var lock = KeyLock()
  private var timer: Timer?
  private var observers: [NSObjectProtocol] = []
  private var panels: [Panel] = []

  var locked: Bool { until != nil }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let saved = defaults.integer(forKey: "cleaningMinutes")
    minutes = Self.minuteChoices.contains(saved) ? saved : 2
    blackScreen = defaults.bool(forKey: "cleaningBlack")
  }

  func start() {
    guard !locked else { return }
    problem = nil
    guard AXIsProcessTrusted() else {
      problem = "Allow Sweetmac under Accessibility, then start again."
      _ = AXIsProcessTrustedWithOptions(
        [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
      return
    }
    // macOS hides typing in password fields from everyone, so it couldn't be held back.
    guard !IsSecureEventInputEnabled() else {
      problem = "A password field is active. Close it, then start again."
      return
    }
    guard installTap() else {
      problem = "Sweetmac couldn’t lock the keyboard. Check Accessibility in System Settings."
      return
    }
    lock = KeyLock()
    until = Date().addingTimeInterval(Double(minutes * 60))
    let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let until = self.until else { return }
        if Date() >= until || !AXIsProcessTrusted() { self.stop() }
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    for name in [
      NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification,
    ] {
      observers.append(
        NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
          [weak self] _ in MainActor.assumeIsolated { self?.stop() }
        })
    }
    cover()
  }

  func stop() {
    if let port {
      CGEvent.tapEnable(tap: port, enable: false)
      CFMachPortInvalidate(port)
    }
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    port = nil
    source = nil
    timer?.invalidate()
    timer = nil
    observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    observers = []
    panels.forEach { $0.orderOut(nil) }
    panels = []
    until = nil
  }

  /// Sits ahead of every other listener, so shortcuts and Hyper Key see nothing either.
  private func installTap() -> Bool {
    let mask =
      [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
      | 1 << KeyLock.systemDefined
    guard
      let port = CGEvent.tapCreate(
        tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
        eventsOfInterest: mask,
        callback: { _, type, event, context in
          guard let context else { return Unmanaged.passUnretained(event) }
          let controller = Unmanaged<CleaningController>.fromOpaque(context).takeUnretainedValue()
          // The source runs on the main run loop.
          let swallow = MainActor.assumeIsolated { controller.handle(type, event) }
          return swallow ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return false }
    let source = CFMachPortCreateRunLoopSource(nil, port, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    self.port = port
    self.source = source
    return true
  }

  private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      if let port { CGEvent.tapEnable(tap: port, enable: true) }
      return false
    }
    return lock.swallows(type, key: event.getIntegerValueField(.keyboardEventKeycode))
  }

  private func cover() {
    for screen in NSScreen.screens {
      let panel = Panel(
        contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.level = .screenSaver
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      panel.hidesOnDeactivate = false
      panel.isReleasedWhenClosed = false
      panel.contentView = FirstClickHostingView(rootView: CleaningCover(controller: self))
      panel.setFrame(screen.frame, display: true)
      panel.orderFrontRegardless()
      panels.append(panel)
    }
  }
}

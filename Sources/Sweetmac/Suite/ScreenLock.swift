import AppKit

/// Whether the screen is locked, so work nobody can see is skipped.
@MainActor final class ScreenLock: ObservableObject {
  static let shared = ScreenLock()
  @Published private(set) var locked = false

  private init() {
    let center = DistributedNotificationCenter.default()
    for (name, value) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
      center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.locked = value }
      }
    }
    // In case the unlocking was missed.
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] note in
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      MainActor.assumeIsolated { if app?.bundleIdentifier != "com.apple.loginwindow" { self?.locked = false } }
    }
  }
}

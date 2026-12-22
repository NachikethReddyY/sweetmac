import SwiftUI
import XCTest

@testable import Sweetmac

final class ReminderRenderTests: XCTestCase {
  @MainActor func testViews() async throws {
    guard let path = ProcessInfo.processInfo.environment["REMINDER_CAPTURE"] else {
      throw XCTSkip("Set REMINDER_CAPTURE to a folder to capture the reminder views.")
    }
    _ = NSApplication.shared
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    defer { try? FileManager.default.removeItem(at: file) }
    let store = ReminderStore(file: file)
    let controller = RemindersController(store: store, defaults: defaults)
    store.add("Call Alex", minutes: 54)
    let tea = store.add("Tea", minutes: 5)
    store.add("Stretch", minutes: 20)
    store.delete(tea.id)

    func capture(_ view: some View, _ file: String, size: CGSize? = nil) async throws {
      let host = NSHostingView(rootView: view)
      let size = size ?? host.fittingSize
      host.sizingOptions = []
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.center()
      window.orderFrontRegardless()
      try await Task.sleep(for: .seconds(1))
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
      process.arguments = ["-x", "-o", "-l", String(window.windowNumber), path + "/\(file).png"]
      try process.run()
      process.waitUntilExit()
      window.close()
    }

    let model = ReminderWidgetModel()
    try await capture(ReminderWidget(controller: controller, model: model), "idle")
    model.compose()
    model.minutes = 54
    try await capture(ReminderWidget(controller: controller, model: model), "duration")
    model.stage = .task
    try await capture(ReminderWidget(controller: controller, model: model), "task")
    try await capture(ReminderMenu(controller: controller).padding(12).frame(width: 300), "menu")
    try await capture(
      RemindersPage(controller: controller).background(.background), "page",
      size: CGSize(width: 700, height: 500))
    try await capture(
      ReminderBanner(reminders: [tea], done: {}, snooze: {}), "banner")
    try await capture(
      FullScreenReminder(reminders: [tea], done: {}, snooze: {}), "full",
      size: CGSize(width: 1000, height: 640))
  }
}

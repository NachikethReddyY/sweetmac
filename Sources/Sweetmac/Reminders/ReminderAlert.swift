import SwiftUI

/// The full-screen alert, or a small banner when full screen is off.
@MainActor final class ReminderAlerts {
  private unowned let controller: RemindersController
  private var panels: [Panel] = []
  private var due: [Reminder] = []
  private var player: NSSound?
  private var repeats: Timer?
  private var expiry: DispatchWorkItem?

  init(controller: RemindersController) { self.controller = controller }

  func present(_ reminders: [Reminder], fullScreen: Bool, sound: String) {
    let all = due + reminders
    dismiss()
    due = all
    play(sound, repeating: fullScreen)
    controller.perform(.levelChange)
    let done = { [weak self] in
      guard let self else { return }
      controller.complete(due)
      dismiss()
    }
    let snooze = { [weak self] in
      guard let self else { return }
      let snoozed = due
      dismiss()
      controller.snooze(snoozed)
    }
    if fullScreen {
      let shown = Date()
      for screen in NSScreen.screens {
        let panel = make(screen.frame, level: .screenSaver)
        // A Return typed just as the alert appears shouldn't dismiss it unseen.
        let ready = { Date().timeIntervalSince(shown) > 1 }
        panel.contentView = FirstClickHostingView(
          rootView: FullScreenReminder(
            reminders: all, snoozeMinutes: controller.snoozeMinutes, done: { if ready() { done() } },
            snooze: { if ready() { snooze() } }))
        panel.setFrame(screen.frame, display: true)
        panel.orderFrontRegardless()
      }
      panels.first?.makeKey()
    } else {
      let screen = NSScreen.main?.visibleFrame ?? .zero
      let host = FirstClickHostingView(rootView: ReminderBanner(
          reminders: all, snoozeMinutes: controller.snoozeMinutes, done: done, snooze: snooze))
      let size = host.fittingSize
      let frame = NSRect(
        x: screen.maxX - size.width - 12, y: screen.maxY - size.height - 12,
        width: size.width, height: size.height)
      let panel = make(frame, level: .statusBar)
      panel.contentView = host
      panel.orderFrontRegardless()
      // An unanswered banner leaves the item open in Apple Reminders.
      let expiry = DispatchWorkItem { [weak self] in self?.dismiss() }
      self.expiry = expiry
      DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: expiry)
    }
  }

  func dismiss() {
    expiry?.cancel()
    repeats?.invalidate()
    player?.stop()
    panels.forEach { $0.orderOut(nil) }
    panels = []
    due = []
  }

  private func make(_ frame: NSRect, level: NSWindow.Level) -> Panel {
    let panel = Panel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = level
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panels.append(panel)
    return panel
  }

  private func play(_ name: String, repeating: Bool) {
    guard !name.isEmpty, let sound = NSSound(named: name) else { return }
    player = sound
    sound.play()
    guard repeating else { return }
    var left = 7
    repeats = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { timer in
      sound.stop()
      sound.play()
      left -= 1
      if left == 0 { timer.invalidate() }
    }
  }
}

struct FullScreenReminder: View {
  let reminders: [Reminder]
  var snoozeMinutes = 5
  let done: () -> Void
  let snooze: () -> Void
  @State private var appeared = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      Rectangle().fill(.ultraThinMaterial)
      Color.black.opacity(0.55)
      VStack(spacing: 18) {
        Image(systemName: "bell.fill").font(.system(size: 56))
          .foregroundStyle(.yellow.gradient).accessibilityHidden(true)
        ForEach(reminders.prefix(4)) { reminder in
          Text(reminder.title).font(.system(size: 52, weight: .bold)).lineLimit(3)
            .minimumScaleFactor(0.5).multilineTextAlignment(.center)
        }
        if reminders.count > 4 { Text("and \(reminders.count - 4) more").font(.title2) }
        Text(subtitle).font(.title3).foregroundStyle(.secondary)
        HStack(spacing: 14) {
          Button("Snooze \(snoozeMinutes) min", action: snooze).secondaryAction()
          Button("Done", action: done).primaryAction().keyboardShortcut(.defaultAction)
        }.controlSize(.extraLarge).padding(.top, 16)
        Button("Dismiss", action: done).keyboardShortcut(.cancelAction).opacity(0).frame(height: 0)
          .accessibilityHidden(true)
      }
      .padding(40).frame(maxWidth: 900)
      .scaleEffect(appeared || reduceMotion ? 1 : 0.9)
    }
    .opacity(appeared ? 1 : 0)
    .environment(\.colorScheme, .dark)
    // Screens without the keyboard shouldn't draw the buttons as disabled.
    .environment(\.controlActiveState, .key)
    .ignoresSafeArea()
    .onAppear { withAnimation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.25)) { appeared = true } }
  }

  private var subtitle: String {
    guard let first = reminders.first else { return "" }
    return "\(first.minutes) min timer · due at \(first.due.formatted(date: .omitted, time: .shortened))"
  }
}

struct ReminderBanner: View {
  let reminders: [Reminder]
  var snoozeMinutes = 5
  let done: () -> Void
  let snooze: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      UtilityIcon(tool: .reminders, size: 34)
      VStack(alignment: .leading, spacing: 1) {
        Text("Reminder").font(.headline)
        Text(reminders.map(\.title).joined(separator: ", ")).lineLimit(2)
      }.frame(width: 170, alignment: .leading)
      Button("Snooze \(snoozeMinutes) min", systemImage: "zzz", action: snooze)
      Button("Done", systemImage: "checkmark", action: done)
    }
    .labelStyle(.iconOnly).controlSize(.large)
    .padding(12)
    .widgetGlass(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .padding(8)
  }
}

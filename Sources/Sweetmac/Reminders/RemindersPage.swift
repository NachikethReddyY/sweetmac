import SwiftUI

/// The timers view inside the menu bar panel.
struct ReminderMenu: View {
  let controller: RemindersController
  @ObservedObject private var store: ReminderStore

  init(controller: RemindersController) {
    self.controller = controller
    store = controller.store
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ReminderComposer(controller: controller)
      Divider()
      if store.active.isEmpty {
        Text("No timers running").font(.callout).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity).padding(.vertical, 6)
      } else {
        ScrollView {
          VStack(spacing: 2) { ForEach(store.active) { ActiveRow(reminder: $0, controller: controller) } }
        }.frame(height: min(220, CGFloat(store.active.count) * 36))
      }
      Divider()
      HStack {
        Button("Set on Screen") { controller.newReminder() }
          .help("Drag to set the time (\(controller.shortcut.label))")
        Spacer()
        Button("History and Settings…") { controller.showPage() }
      }.buttonStyle(.borderless)
    }
  }
}

private struct ReminderComposer: View {
  let controller: RemindersController
  @State private var title = ""
  @State private var minutes = "5"
  @FocusState private var focused: Bool

  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 6) {
        TextField("Task", text: $title, prompt: Text("Task…")).focused($focused).onSubmit(add)
        TextField("Min", text: $minutes).frame(width: 46).multilineTextAlignment(.trailing)
          .onChange(of: minutes) { _, value in minutes = String(value.filter(\.isNumber).prefix(3)) }
          .onSubmit(add).accessibilityLabel("Minutes")
        Text("min").foregroundStyle(.secondary)
      }.textFieldStyle(.roundedBorder).labelsHidden()
      HStack(spacing: 6) {
        ForEach([5, 10, 15, 25], id: \.self) { value in
          Button("\(value)") { minutes = String(value) }
            .accessibilityLabel("\(value) minutes")
        }
        Spacer()
        // Drawn here: the glass style all but vanishes on the dark menu panel.
        Button(action: add) {
          Text("Add").fontWeight(.semibold).foregroundStyle(.white).padding(.horizontal, 14).frame(height: 20)
            .background(Color.blue, in: Capsule())
        }
        .buttonStyle(.plain).disabled(Int(minutes) ?? 0 < 1).opacity(Int(minutes) ?? 0 < 1 ? 0.5 : 1)
      }.controlSize(.small)
    }.onAppear { focused = true }
  }

  private func add() {
    guard let value = Int(minutes), value > 0 else { return }
    controller.add(title, minutes: value)
    title = ""
  }
}

/// Clicking a timer deletes it.
private struct ActiveRow: View {
  let reminder: Reminder
  let controller: RemindersController
  @State private var hovering = false

  var body: some View {
    Button {
      controller.delete(reminder.id)
    } label: {
      TimelineView(.periodic(from: .now, by: 1)) { context in
        HStack {
          Image(systemName: hovering ? "xmark.circle.fill" : "timer").frame(width: 18)
            .foregroundStyle(hovering ? .red : .secondary)
          Text(reminder.title).lineLimit(1)
          Spacer()
          Text(reminder.clock(at: context.date)).monospacedDigit().foregroundStyle(.secondary)
        }.frame(height: 30).padding(.horizontal, 6).contentShape(Rectangle())
      }
    }
    .buttonStyle(.plain).onHover { hovering = $0 }
    .background(.primary.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 6))
    .help("Delete this timer")
    .accessibilityHint("Deletes this timer")
  }
}

struct RemindersPage: View {
  private enum Tab: String, CaseIterable { case timers = "Timers", history = "History", settings = "Settings" }
  @ObservedObject var controller: RemindersController
  @ObservedObject private var store: ReminderStore
  @ObservedObject private var utilities = UtilityStore.shared
  @State private var tab = Tab.timers
  @State private var search = ""
  @State private var clearing = false

  @MainActor init() { self.init(controller: .shared) }

  init(controller: RemindersController) {
    self.controller = controller
    store = controller.store
  }

  var body: some View {
    VStack(spacing: 0) {
      Picker("View", selection: $tab) {
        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented).labelsHidden().fixedSize().padding(.bottom, 4)
      if store.saveFailed {
        Label("Reminders couldn’t be read or saved in ~/.sweet/reminders.", systemImage: "exclamationmark.triangle.fill")
          .font(.callout).foregroundStyle(.orange)
      }
      switch tab {
      case .timers: timers
      case .history: history
      case .settings: ReminderSettings(controller: controller)
      }
    }
  }

  private var timers: some View {
    Form {
      Section("New Reminder") {
        ReminderComposer(controller: controller).disabled(!utilities.isEnabled(.reminders))
      }
      Section {
        if store.active.isEmpty { Text("No timers running").foregroundStyle(.secondary) }
        ForEach(store.active) { ActiveRow(reminder: $0, controller: controller) }
      } header: {
        Text("Running")
      } footer: {
        Text("Click a timer to delete it.")
      }
    }.formStyle(.grouped)
  }

  private var history: some View {
    let items = store.history.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
    let days = Dictionary(grouping: items) { Calendar.current.startOfDay(for: $0.ended ?? $0.due) }
    return Form {
      if !store.history.isEmpty {
        Section {
          HStack {
            TextField("Search history", text: $search).textFieldStyle(.roundedBorder).labelsHidden()
            Button("Clear History…") { clearing = true }
          }
        }
      }
      if items.isEmpty {
        Text(search.isEmpty ? "Finished and deleted timers appear here." : "No matches")
          .foregroundStyle(.secondary)
      }
      ForEach(days.keys.sorted(by: >), id: \.self) { day in
        Section(day.formatted(date: .abbreviated, time: .omitted)) {
          ForEach(days[day] ?? []) { item in
            HStack {
              Image(systemName: item.outcome == .finished ? "checkmark.circle.fill" : "trash")
                .foregroundStyle(item.outcome == .finished ? Color.green : .secondary).frame(width: 18)
              VStack(alignment: .leading) {
                Text(item.title)
                Text("\(item.minutes) min · \(item.outcome == .finished ? "Finished" : "Deleted")")
                  .font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              Text(item.ended ?? item.due, style: .time).foregroundStyle(.secondary)
              Button("Start again", systemImage: "arrow.counterclockwise") {
                controller.add(item.title, minutes: item.minutes, kind: item.kind ?? .reminder)
              }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Start this reminder again")
            }
          }
        }
      }
    }.formStyle(.grouped)
      .confirmationDialog("Clear all reminder history?", isPresented: $clearing) {
        Button("Clear History", role: .destructive) { store.clearHistory() }
      } message: {
        Text("Running timers stay.")
      }
  }
}

private struct ReminderSettings: View {
  @ObservedObject var controller: RemindersController

  var body: some View {
    Form {
      Section("Notifications") {
        Toggle("Full-screen notification", isOn: $controller.fullScreen)
        Picker("Sound", selection: $controller.sound) {
          Text("None").tag("")
          Divider()
          ForEach(RemindersController.sounds, id: \.self) { Text($0).tag($0) }
        }.onChange(of: controller.sound) { _, name in NSSound(named: name)?.play() }
        Toggle("Sound and haptics while setting the time", isOn: $controller.feedback)
        Picker("Snooze for", selection: $controller.snoozeMinutes) {
          ForEach(RemindersController.snoozeChoices, id: \.self) { Text("\($0) min").tag($0) }
        }
      }
      Section {
        Toggle("Keep widget on screen", isOn: $controller.showWidget)
        LabeledContent("New timer on screen") {
          KeyRecorder(label: controller.shortcut.label, register: controller.register)
        }
        if let problem = controller.shortcutProblem { Text(problem).foregroundStyle(.red) }
        LabeledContent("Position") { Button("Reset") { controller.resetPosition() } }
      } header: {
        Text("Desktop Widget")
      } footer: {
        Text("The widget appears when you press the shortcut and leaves once the timer is set. Drag its + or × to move it. Running timers count down in the menu bar.")
      }
      Section {
        Toggle(
          "Sync with Apple Reminders",
          isOn: Binding(get: { controller.wantsSync }, set: { controller.setSync($0) }))
        if let problem = controller.syncProblem {
          Text(problem).foregroundStyle(.red)
          Link("Open Reminders Privacy Settings", destination: URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!)
        }
      } header: {
        Text("iPhone and Apple Watch")
      } footer: {
        Text("New timers are added to your default Reminders list. With iCloud Reminders on, your other devices alert you too.")
      }
    }.formStyle(.grouped)
      .onAppear { controller.refreshSyncAccess() }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
        controller.refreshSyncAccess()
      }
  }
}

/// Click, then press the keys to use.
struct KeyRecorder: View {
  let label: String
  let register: (NoteShortcut) -> Void
  @State private var monitor: Any?

  var body: some View {
    Button(monitor == nil ? label : "Press shortcut…") {
      if monitor == nil { record() } else { stop() }
    }
    .secondaryAction().help("Click, then press a shortcut. Escape cancels.")
    .onDisappear { stop() }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
  }

  private func record() {
    ShortcutKeys.suspend()
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      if event.keyCode == 53 {
        stop()
      } else if let key = NoteShortcut.from(event) {
        stop()
        register(key)
      } else {
        NSSound.beep()
      }
      return nil
    }
  }

  private func stop() {
    guard let monitor else { return }
    NSEvent.removeMonitor(monitor)
    self.monitor = nil
    ShortcutKeys.resume()
  }
}

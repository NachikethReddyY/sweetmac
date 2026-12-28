import Charts
import SwiftUI
import UniformTypeIdentifiers

/// The ring, time and controls, shared by the page and the menu bar panel.
struct FocusTimerView: View {
  @ObservedObject var controller: FocusController
  @ObservedObject private var store: FocusStore
  var compact = false

  init(controller: FocusController, compact: Bool = false) {
    self.controller = controller
    store = controller.store
    self.compact = compact
  }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 0.5)) { context in
      if compact {
        HStack(spacing: 10) {
          ring(context.date, size: 34, line: 3.5)
          VStack(alignment: .leading, spacing: 0) {
            Text(store.time(at: context.date)).font(.system(size: 17, weight: .semibold)).monospacedDigit()
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer(minLength: 0)
          controls
        }
      } else {
        VStack(spacing: 18) {
          ZStack {
            ring(context.date, size: 210, line: 12)
            VStack(spacing: 2) {
              Text(store.time(at: context.date)).font(.system(size: 48, weight: .semibold, design: .rounded))
                .monospacedDigit()
              Text(store.clock.phase.title).font(.headline).foregroundStyle(.secondary)
              rounds.padding(.top, 6)
            }
          }
          controls.controlSize(.large)
        }
      }
    }
  }

  private var subtitle: String {
    let state = store.clock.running ? "" : store.clock.started ? " · Paused" : " · Ready"
    return store.clock.phase.title + state
  }

  private func ring(_ now: Date, size: CGFloat, line: CGFloat) -> some View {
    ZStack {
      Circle().stroke(.primary.opacity(0.09), lineWidth: line)
      Circle().trim(from: 0, to: store.progress(at: now))
        .stroke(
          store.clock.phase == .focus ? FocusStyle.tint : Color.green,
          style: StrokeStyle(lineWidth: line, lineCap: .round)
        )
        .rotationEffect(.degrees(-90))
    }
    .padding(line / 2).frame(width: size, height: size).accessibilityHidden(true)
  }

  /// One dot for each focus session before the long break.
  private var rounds: some View {
    HStack(spacing: 6) {
      ForEach(0..<max(1, controller.plan.rounds), id: \.self) { index in
        Circle().fill(index < store.clock.round ? FocusStyle.tint : Color.primary.opacity(0.15))
          .frame(width: 7, height: 7)
      }
    }
    .accessibilityElement()
    .accessibilityLabel("\(store.clock.round) of \(controller.plan.rounds) sessions before a long break")
  }

  private var controls: some View {
    HStack(spacing: compact ? 2 : 10) {
      secondary("Reset", "arrow.counterclockwise") { controller.reset() }.disabled(!store.clock.started)
      secondary("Add 5 minutes", "goforward.plus") { controller.extend() }.disabled(!store.clock.started)
      if compact {
        secondary(store.clock.running ? "Pause" : "Start", store.clock.running ? "pause.fill" : "play.fill") {
          controller.toggle()
        }
      } else {
        Button {
          controller.toggle()
        } label: {
          Label(
            store.clock.running ? "Pause" : store.clock.started ? "Resume" : "Start",
            systemImage: store.clock.running ? "pause.fill" : "play.fill"
          ).frame(minWidth: 80)
        }.primaryAction()
      }
      secondary("Skip to the next phase", "forward.end") { controller.skip() }
    }
  }

  @ViewBuilder private func secondary(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
    let button = Button(action: action) {
      Image(systemName: symbol).frame(width: compact ? 24 : 18, height: compact ? 24 : 18)
        .contentShape(Rectangle())
    }.help(title).accessibilityLabel(title)
    if compact { button.buttonStyle(.plain) } else { button.secondaryAction() }
  }
}

struct FocusPage: View {
  private enum Tab: String, CaseIterable { case timer = "Timer", reminders = "Reminders", progress = "Progress", blocking = "Blocking", settings = "Settings" }
  @ObservedObject var controller: FocusController
  @State private var tab: Tab
  @ObservedObject private var utilities = UtilityStore.shared

  @MainActor init(reminders: Bool = false) { self.init(controller: .shared, reminders: reminders) }

  init(controller: FocusController, reminders: Bool = false) {
    self.controller = controller
    _tab = State(initialValue: reminders ? .reminders : .timer)
  }

  var body: some View {
    VStack(spacing: 0) {
      Picker("View", selection: $tab) {
        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented).labelsHidden().fixedSize().padding(.bottom, 4)
      let tool: SuitePage = tab == .reminders ? .reminders : .focus
      HStack {
        Spacer()
        UtilityFeatureToggle(tool: tool, store: utilities)
      }.padding(.horizontal, 28).padding(.vertical, 4)
      if tab != .reminders && controller.store.saveFailed {
        Label("Focus history couldn’t be read or saved in ~/.sweet/focus.", systemImage: "exclamationmark.triangle.fill")
          .font(.callout).foregroundStyle(.orange)
      }
      switch tab {
      case .timer:
        ScrollView { FocusTimerView(controller: controller).disabled(!utilities.isEnabled(.focus)).padding(.top, 24).frame(maxWidth: .infinity) }
      case .reminders: RemindersPage()
      case .progress: FocusProgress(store: controller.store)
      case .blocking: FocusBlocking(controller: controller)
      case .settings: FocusSettings(controller: controller)
      }
    }
  }
}

private struct FocusProgress: View {
  @ObservedObject var store: FocusStore
  @State private var range = 7
  @State private var clearing = false

  var body: some View {
    let days = store.days(range)
    let today = days.last
    Form {
      Section {
        LabeledContent("Today") { Text(summary(today?.seconds ?? 0, today?.sessions ?? 0)) }
        LabeledContent("Last \(range) days") {
          Text(summary(days.reduce(0) { $0 + $1.seconds }, days.reduce(0) { $0 + $1.sessions }))
        }
        LabeledContent("Streak") { Text(store.streak() == 1 ? "1 day" : "\(store.streak()) days") }
      }
      Section {
        Picker("Range", selection: $range) {
          Text("7 days").tag(7)
          Text("30 days").tag(30)
          Text("90 days").tag(90)
          Text("Year").tag(365)
        }.pickerStyle(.segmented).labelsHidden()
        Chart(days) { day in
          BarMark(x: .value("Day", day.date, unit: .day), y: .value("Minutes", day.seconds / 60))
            .foregroundStyle(FocusStyle.tint.gradient)
        }
        .chartYAxisLabel("Minutes").frame(height: 180)
      }
      if !store.records.isEmpty {
        Button("Clear History…") { clearing = true }
      }
    }.formStyle(.grouped)
      .confirmationDialog("Clear all focus history?", isPresented: $clearing) {
        Button("Clear History", role: .destructive) { store.clearHistory() }
      }
  }

  private func summary(_ seconds: Int, _ sessions: Int) -> String {
    let minutes = seconds / 60
    let time = minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    return "\(time) · \(sessions) \(sessions == 1 ? "session" : "sessions")"
  }
}

private struct FocusBlocking: View {
  @ObservedObject var controller: FocusController
  @State private var site = ""
  @State private var invalid = false
  @State private var picking = false

  var body: some View {
    Form {
      Section {
        Toggle("Block distractions while focusing", isOn: $controller.guardOn)
      } footer: {
        Text("Blocked apps are hidden and blocked websites are covered. Both return on breaks and when you pause.")
      }
      Section("Apps") {
        ForEach(controller.blockedApps, id: \.self) { id in
          let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
          row(url.map { FileManager.default.displayName(atPath: $0.path) } ?? id, symbol: "app") {
            controller.unblock(app: id)
          }
        }
        Button("Add App…") { picking = true }
      }
      Section {
        ForEach(controller.blockedSites, id: \.self) { domain in
          row(domain, symbol: "globe") { controller.unblock(site: domain) }
        }
        HStack {
          TextField("Website", text: $site, prompt: Text("youtube.com")).labelsHidden()
            .textFieldStyle(.roundedBorder).onSubmit(add)
          Button("Add", action: add).disabled(site.isEmpty)
        }
        if invalid { Text("Enter a website such as youtube.com.").foregroundStyle(.red) }
        if controller.browserRefused {
          Text("Allow Sweetmac to control your browser in System Settings → Privacy & Security → Automation.")
            .foregroundStyle(.red)
        }
      } header: {
        Text("Websites")
      } footer: {
        Text("Works in Safari, Chrome, Arc, Brave, Edge, Vivaldi and Opera, not Firefox. macOS asks once per browser to let Sweetmac read the address of the front tab. Addresses aren’t saved.")
      }
    }
    .formStyle(.grouped)
    .fileImporter(isPresented: $picking, allowedContentTypes: [.application], allowsMultipleSelection: true) {
      result in
      for url in (try? result.get()) ?? [] {
        if let id = Bundle(url: url)?.bundleIdentifier { controller.block(app: id) }
      }
    }
    .fileDialogDefaultDirectory(URL(fileURLWithPath: "/Applications"))
  }

  private func row(_ title: String, symbol: String, remove: @escaping () -> Void) -> some View {
    HStack {
      Label(title, systemImage: symbol)
      Spacer()
      Button("Remove \(title)", systemImage: "minus.circle", action: remove)
        .labelStyle(.iconOnly).buttonStyle(.borderless)
    }
  }

  private func add() {
    invalid = !controller.block(site: site)
    if !invalid { site = "" }
  }
}

private struct FocusSettings: View {
  @ObservedObject var controller: FocusController

  var body: some View {
    Form {
      Section("Durations") {
        stepper("Focus", \.focus, 1...180, "min")
        stepper("Short break", \.shortBreak, 1...60, "min")
        stepper("Long break", \.longBreak, 1...90, "min")
        stepper("Long break after", \.rounds, 1...8, "sessions")
      }
      Section("When a phase ends") {
        Toggle("Start breaks automatically", isOn: $controller.autoBreak)
        Toggle("Start focus automatically", isOn: $controller.autoFocus)
        Toggle("Full-screen notification", isOn: $controller.fullScreen)
        Picker("Sound", selection: $controller.sound) {
          Text("None").tag("")
          Divider()
          ForEach(RemindersController.sounds, id: \.self) { Text($0).tag($0) }
        }.onChange(of: controller.sound) { _, name in NSSound(named: name)?.play() }
      }
      Section {
        Toggle("Keep the Mac awake", isOn: $controller.keepAwake)
        Picker("Play a background sound", selection: $controller.ambience) {
          Text("None").tag(Ambient.Kind?.none)
          Divider()
          ForEach(Ambient.Kind.allCases, id: \.self) { Text($0.rawValue).tag(Ambient.Kind?.some($0)) }
        }
        if UtilityStore.shared.isEnabled(.backdrop) {
          Toggle("Soften the background with Backdrop", isOn: $controller.backdrop)
        }
        Toggle("Quieter alerts", isOn: $controller.quiet)
      } header: {
        Text("While focusing")
      } footer: {
        Text("Quieter alerts show a finished timer as a banner instead of full screen, and hold notch news about agents until the break. All of this stops on breaks and when you pause.")
      }
      Section("Shortcut") {
        LabeledContent("Start or pause") {
          KeyRecorder(label: controller.shortcut.label, register: controller.register)
        }
        if let problem = controller.shortcutProblem { Text(problem).foregroundStyle(.red) }
      }
    }.formStyle(.grouped)
  }

  private func stepper(
    _ title: String, _ key: WritableKeyPath<FocusPlan, Int>, _ range: ClosedRange<Int>, _ unit: String
  ) -> some View {
    Stepper(
      value: Binding(get: { controller.plan[keyPath: key] }, set: { controller.plan[keyPath: key] = $0 }),
      in: range
    ) {
      LabeledContent(title) { Text("\(controller.plan[keyPath: key]) \(unit)").monospacedDigit() }
    }
  }
}

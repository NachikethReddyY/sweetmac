import SwiftUI

struct MusicPage: View {
  @ObservedObject private var media = DockMedia.shared

  private var player: NotchPlayer? {
    if case .player(let player) = media.current?.place { player } else { nil }
  }

  var body: some View {
    VStack(spacing: 14) {
      HStack(spacing: 12) {
        NotchArt(source: media.current, side: 62)
        VStack(alignment: .leading, spacing: 3) {
          Text(media.current?.title ?? "Nothing playing").font(.system(size: 14, weight: .semibold)).lineLimit(1)
          Text(media.current?.detail ?? "Start some music or a video").font(.system(size: 12))
            .foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 8)
        if media.current?.playing == true { SoundBars() }
      }
      HStack {
        Menu {
          ForEach(media.sources) { source in
            Button(source.title) { media.pick(source.id) }
          }
        } label: {
          Image(systemName: "list.bullet")
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary)
        .help("Choose what to play").accessibilityLabel("Choose what to play")
        Spacer()
        small("Shuffle", "shuffle") {
          guard let player else { return }
          let verb = player == .spotify ? "set shuffling to not shuffling" : "set shuffle enabled to not shuffle enabled"
          FocusGuard.script("tell application id \"\(player.rawValue)\" to \(verb)") { _, _ in }
        }.disabled(player == nil).opacity(player == nil ? 0.35 : 1)
        Spacer()
        control("Previous", "backward.fill", 17) { media.skip(.previous) }
        Spacer()
        NotchRound(
          title: "Play or pause", symbol: media.current?.playing == true ? "pause.fill" : "play.fill", side: 42,
          action: media.toggle)
        Spacer()
        control("Next", "forward.fill", 17) { media.skip(.next) }
        Spacer()
        small("Sound settings", "laptopcomputer") {
          if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
            NSWorkspace.shared.open(url)
          }
        }
      }.padding(.horizontal, 4)
    }
  }

  private func small(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
    control(title, symbol, 13, action).foregroundStyle(.secondary)
  }

  private func control(_ title: String, _ symbol: String, _ size: CGFloat, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: size)).frame(width: 32, height: 32).contentShape(Rectangle())
    }.buttonStyle(.plain).help(title).accessibilityLabel(title)
  }
}

struct SoundBars: View {
  @Environment(\.accessibilityReduceMotion) private var still

  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 15, paused: still)) { context in
      let time = context.date.timeIntervalSinceReferenceDate
      HStack(spacing: 2) {
        ForEach(0..<5, id: \.self) { index in
          Capsule().frame(width: 2.5, height: 4 + 11 * abs(sin(time * (3 + Double(index)) + Double(index))))
        }
      }.frame(height: 16)
    }.accessibilityLabel("Playing")
  }
}

struct CalendarPage: View {
  @ObservedObject var controller: NotchController
  private let calendar = Calendar.current

  var body: some View {
    HStack(alignment: .top, spacing: 28) {
      VStack(alignment: .leading, spacing: 8) {
        header
        if !controller.showCalendar {
          Text("Allow your calendar to see what’s next.").font(.system(size: 12)).foregroundStyle(.secondary)
          NotchPill(title: "Allow Calendar", symbol: "calendar") { controller.setCalendar(true) }
          if let problem = controller.calendarProblem {
            Text(problem).font(.system(size: 10)).foregroundStyle(.red)
          }
        } else if controller.events.isEmpty {
          Text("Nothing in the next week.").font(.system(size: 12)).foregroundStyle(.secondary)
        } else {
          ScrollView(showsIndicators: false) { agenda }
        }
      }.frame(width: 260, alignment: .leading)
      VStack(alignment: .trailing, spacing: 8) {
        HStack(spacing: 6) {
          NotchRound(title: "Open Calendar", symbol: "plus", side: 22, action: openCalendar)
          Text(Date.now.formatted(.dateTime.month(.abbreviated)).uppercased())
            .font(.system(size: 13, weight: .bold)).foregroundStyle(.red)
        }
        month
      }.frame(maxWidth: .infinity, alignment: .trailing)
    }
  }

  private var header: some View {
    HStack(spacing: 5) {
      Text(Date.now.formatted(.dateTime.weekday(.abbreviated)).uppercased()).foregroundStyle(.red)
      Text(Date.now.formatted(.dateTime.day()))
      Text("W\(calendar.component(.weekOfYear, from: .now))").foregroundStyle(.red.opacity(0.55))
    }.font(.system(size: 13, weight: .bold)).frame(height: 22)
  }

  private var agenda: some View {
    let days = Dictionary(grouping: controller.events) { calendar.startOfDay(for: $0.start) }
    return VStack(alignment: .leading, spacing: 6) {
      ForEach(days.keys.sorted(), id: \.self) { day in
        if !calendar.isDateInToday(day) {
          Text(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()).uppercased())
            .font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
        }
        ForEach(days[day] ?? []) { event in card(event) }
      }
    }
  }

  private func card(_ event: NotchEvent) -> some View {
    let tint = Color(nsColor: event.color)
    return HStack(spacing: 8) {
      RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 3)
      VStack(alignment: .leading, spacing: 1) {
        Text(event.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
        Text("\(event.start.formatted(date: .omitted, time: .shortened)) – \(event.end.formatted(date: .omitted, time: .shortened))")
          .font(.system(size: 10))
      }.foregroundStyle(tint)
      Spacer(minLength: 4)
      if let link = event.link {
        NotchPill(title: "Join", fill: .green, height: 22) { NSWorkspace.shared.open(link) }
      }
    }
    .padding(.horizontal, 8).frame(height: 40)
    .background(tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }

  private var month: some View {
    let start = calendar.dateInterval(of: .month, for: .now)?.start ?? .now
    let days = calendar.range(of: .day, in: .month, for: .now)?.count ?? 30
    // Weeks start where the system says they do.
    let blanks = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
    let names = (0..<7).map { calendar.veryShortWeekdaySymbols[($0 + calendar.firstWeekday - 1) % 7] }
    let today = calendar.component(.day, from: .now)
    return LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 2), count: 7), spacing: 3) {
      ForEach(Array(names.enumerated()), id: \.offset) { _, name in
        Text(name).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(height: 20)
      }
      ForEach(0..<(blanks + days), id: \.self) { index in
        let day = index - blanks + 1
        if day > 0 {
          let date = calendar.date(byAdding: .day, value: day - 1, to: start) ?? start
          VStack(spacing: 1) {
            Text("\(day)").font(.system(size: 12, weight: day == today ? .bold : .medium))
              .foregroundStyle(day == today ? .white : calendar.isDateInWeekend(date) ? .secondary : .primary)
              .frame(width: 24, height: 24).background(day == today ? Color.red : .clear, in: Circle())
            Circle().fill(controller.busy.contains(calendar.startOfDay(for: date)) ? Color.secondary : .clear)
              .frame(width: 3, height: 3)
          }
        } else {
          Color.clear.frame(height: 28)
        }
      }
    }.frame(width: 236)
  }

  private func openCalendar() {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
      NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
  }
}

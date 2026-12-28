import SwiftUI

/// The first page: what's playing, the Mac's load, a timer and the to-dos, side by side.
struct NookPage: View {
  @ObservedObject var controller: NotchController
  @ObservedObject var shelf: NotchShelf

  var body: some View {
    VStack(alignment: .trailing, spacing: 4) {
      Button {
        controller.nookExpanded.toggle()
      } label: {
        Image(systemName: controller.nookExpanded ? "chevron.up" : "chevron.down")
          .frame(width: 24, height: 16)
      }.buttonStyle(.islandPill)
        .accessibilityLabel(controller.nookExpanded ? "Collapse Nook" : "Expand Nook")
      if controller.nookExpanded {
        ScrollView {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 14)], spacing: 14) {
            ForEach(controller.arrangement.shownWidgets, id: \.self) { widget in
              block(widget).frame(height: 124)
            }
          }
        }
      } else {
        ScrollView(.horizontal) {
          HStack(alignment: .center, spacing: 14) {
            ForEach(controller.arrangement.shownWidgets, id: \.self) { widget in
              if widget != controller.arrangement.shownWidgets.first { NotchDivider() }
              block(widget).frame(width: controller.arrangement.width(widget))
            }
          }
        }.scrollIndicators(.hidden)
      }
    }
  }

  @ViewBuilder private func block(_ widget: NookWidget) -> some View {
    switch widget {
    case .player: NookPlayer()
    case .stats: NookStats(stats: controller.stats)
    case .timer: NookTimer(controller: controller)
    case .calendar: NookCalendar()
    case .mirror: NookMirror()
    case .shortcuts: NookShortcuts(picked: controller.arrangement.shortcuts)
    case .notes: NookScratch(controller: controller, shelf: shelf)
    case .todos: NookTodos(controller: controller, shelf: shelf).frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

private struct NookPlayer: View {
  @ObservedObject private var media = DockMedia.shared

  var body: some View {
    HStack(spacing: 14) {
      Button { if let source = media.current { media.open(source) } } label: {
        NotchArt(source: media.current, side: 94)
      }.buttonStyle(.islandTile).help(media.current.map { "Show \($0.title)" } ?? "")
      VStack(alignment: .leading, spacing: 3) {
        Text(media.current?.title ?? "Nothing playing").font(.system(size: 13, weight: .semibold)).lineLimit(2)
        Text(media.current?.detail ?? "Start some music or a video").font(.system(size: 11))
          .foregroundStyle(.secondary).lineLimit(1)
        if media.current != nil {
          HStack(spacing: 4) {
            control("Previous", "backward.fill") { media.skip(.previous) }
            control("Play or pause", media.current?.playing == true ? "pause.fill" : "play.fill", media.toggle)
            control("Next", "forward.fill") { media.skip(.next) }
          }.padding(.top, 3)
        }
      }
    }
  }

  private func control(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 13)).frame(width: 26, height: 24).contentShape(Rectangle())
    }.buttonStyle(.islandTile).accessibilityLabel(title)
  }
}

private struct NookStats: View {
  let stats: NotchStats

  var body: some View {
    HStack(spacing: 8) {
      card("CPU", "cpu", NotchStyle.green, .cpu, missing: "Measuring…")
      // Once there are readings, a Mac without one in them has no battery.
      card(
        "Battery", "battery.75percent", NotchStyle.yellow, .battery,
        missing: stats.readings.isEmpty ? "Measuring…" : "No battery")
    }
  }

  private func card(_ name: String, _ symbol: String, _ tint: Color, _ metric: SystemMetric, missing: String) -> some View {
    let values = stats.past[metric] ?? []
    let percent = values.last.map { "\(Int(($0 * 100).rounded()))%" }
    return VStack(spacing: 6) {
      HStack {
        Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(.secondary)
        Spacer(minLength: 0)
        if let percent { Text(percent).font(.system(size: 13, weight: .bold)).foregroundStyle(tint).monospacedDigit() }
      }
      Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
      if percent != nil {
        NotchGraph(values: values, tint: tint)
      } else {
        VStack(spacing: 4) {
          Text(name).font(.system(size: 11, weight: .semibold))
          Text(missing).font(.system(size: 9)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.frame(maxHeight: .infinity)
      }
    }
    .padding(9).frame(width: 74, height: 118)
    .background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .accessibilityElement(children: .ignore).accessibilityLabel("\(name) \(percent ?? missing)")
  }
}

struct NotchGraph: View {
  let values: [Double]
  let tint: Color
  /// Room for this many, filling from the right. Nil spreads out however many there are.
  var slots: Int?

  var body: some View {
    GeometryReader { space in
      let slots = max(slots ?? values.count, 2)
      let empty = self.slots == nil ? 0 : slots - values.count
      let points = values.enumerated().map { index, value in
        CGPoint(
          x: space.size.width * CGFloat(empty + index) / CGFloat(slots - 1),
          y: space.size.height * (1 - CGFloat(min(1, max(0, value))) * 0.92))
      }
      ZStack {
        if let first = points.first, let last = points.last, points.count > 1 {
          Path { path in
            path.move(to: CGPoint(x: first.x, y: space.size.height))
            points.forEach { path.addLine(to: $0) }
            path.addLine(to: CGPoint(x: last.x, y: space.size.height))
          }.fill(LinearGradient(colors: [tint.opacity(0.28), tint.opacity(0.02)], startPoint: .top, endPoint: .bottom))
          Path { $0.addLines(points) }.stroke(tint, lineWidth: 1.2)
        }
      }
    }
  }
}

/// The Focus timer with a ruler to set its length.
private struct NookTimer: View {
  let controller: NotchController
  @ObservedObject private var focus = FocusController.shared
  @ObservedObject private var store = FocusController.shared.store

  private var resting: Bool { store.clock.phase != .focus }
  private var minutes: Int { resting ? focus.plan.shortBreak : focus.plan.focus }

  var body: some View {
    if !UtilityStore.shared.isEnabled(.focus) {
      VStack(spacing: 8) {
        Text("Turn on Focus for a timer here.").font(.system(size: 11)).foregroundStyle(.secondary)
        NotchPill(title: "Open Focus", tint: NotchStyle.orange, fill: NotchStyle.orange.opacity(0.18)) {
          NotificationCenter.default.post(name: .openPage, object: SuitePage.focus)
        }
      }
    } else if store.clock.started {
      HStack(spacing: 10) {
        NotchRound(
          title: store.clock.running ? "Pause" : "Resume", symbol: store.clock.running ? "pause.fill" : "play.fill",
          tint: NotchStyle.orange, fill: NotchStyle.orange.opacity(0.18), action: focus.toggle)
        NotchRound(title: "Stop", symbol: "xmark", action: focus.reset)
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
          VStack(alignment: .trailing, spacing: -2) {
            Text(store.time(at: context.date)).font(.system(size: 34, weight: .semibold, design: .rounded))
              .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(store.clock.phase.title).font(.system(size: 9, weight: .bold))
          }.foregroundStyle(NotchStyle.orange)
        }
      }
    } else {
      VStack(spacing: 9) {
        HStack(spacing: 6) {
          phase("Focus", chosen: !resting)
          phase("Break", chosen: resting)
        }
        MinuteRuler(controller: controller, minutes: minutes, set: set)
        HStack(spacing: 8) {
          NotchPill(
            title: "Start Timer", tint: NotchStyle.orange, fill: NotchStyle.orange.opacity(0.18), height: 30,
            action: focus.start)
          NotchRound(
            title: focus.sound.isEmpty ? "Turn the end sound on" : "Turn the end sound off",
            symbol: focus.sound.isEmpty ? "speaker.slash.fill" : "speaker.wave.2.fill",
            tint: NotchStyle.orange, fill: NotchStyle.orange.opacity(0.18)
          ) { focus.sound = focus.sound.isEmpty ? "Glass" : "" }
          Text("\(minutes):00").font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit()
            .foregroundStyle(NotchStyle.orange).fixedSize()
            .contentTransition(.numericText(value: Double(minutes))).animation(.snappy(duration: 0.2), value: minutes)
        }
      }
    }
  }

  private func phase(_ title: String, chosen: Bool) -> some View {
    NotchPill(
      title: title, tint: chosen ? NotchStyle.orange : .white.opacity(0.6),
      fill: chosen ? NotchStyle.orange.opacity(0.18) : .white.opacity(0.08), height: 24
    ) { if !chosen { focus.skip() } }
  }

  private func set(_ value: Int) {
    guard value != minutes else { return }
    var plan = focus.plan
    if resting { plan.shortBreak = value } else { plan.focus = value }
    focus.plan = plan
  }
}

/// Where the ruler sits, in minutes, and how a slide moves it.
enum Slide {
  static let tick: CGFloat = 8
  static let range = 1.0...90.0

  /// Content follows the fingers: sliding left brings larger numbers to the marker.
  static func position(from: Double, moved points: CGFloat) -> Double {
    min(range.upperBound, max(range.lowerBound, from - Double(points / tick)))
  }
}

/// A minute a tick, with the chosen one under the marker. It slides under a drag or two fingers,
/// carries on a little when flicked, and taps the trackpad as each minute passes.
private struct MinuteRuler: View {
  let controller: NotchController
  let minutes: Int
  let set: (Int) -> Void
  /// Between minutes while sliding.
  @State private var position: Double?
  @State private var dragFrom: Double?
  @State private var settle: DispatchWorkItem?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var spring: Animation? { reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.25) }

  var body: some View {
    RulerTicks(position: position ?? Double(minutes))
      .frame(height: 38).contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { drag in
            guard abs(drag.translation.width) > 1 || dragFrom != nil else { return }
            let from = dragFrom ?? position ?? Double(minutes)
            dragFrom = from
            controller.sliding = true
            move(to: Slide.position(from: from, moved: drag.translation.width))
          }
          .onEnded { drag in
            if let from = dragFrom {
              land(Slide.position(from: from, moved: drag.predictedEndTranslation.width))
            } else {
              // A click slides that tick to the marker.
              land(Slide.position(from: Double(minutes), moved: 204 / 2 - drag.location.x))
            }
            dragFrom = nil
            controller.sliding = false
          })
      .onHover { over in controller.slide = over ? { scroll($0) } : nil }
      .onDisappear { controller.slide = nil }
      .animation(spring, value: minutes)
      .accessibilityElement().accessibilityLabel("Minutes").accessibilityValue("\(minutes)")
      .accessibilityAdjustableAction { land(Double(minutes + ($0 == .increment ? 1 : -1))) }
  }

  private func move(to value: Double) {
    position = value
    choose(Int(value.rounded()))
  }

  private func choose(_ value: Int) {
    guard value != minutes else { return }
    // A firmer tap on every fifth.
    NSHapticFeedbackManager.defaultPerformer.perform(
      value.isMultiple(of: 5) ? .levelChange : .alignment, performanceTime: .now)
    set(value)
  }

  /// Comes to rest on a whole minute.
  private func land(_ value: Double) {
    let target = Int(min(Slide.range.upperBound, max(Slide.range.lowerBound, value)).rounded())
    withAnimation(spring) {
      position = nil
      choose(target)
    }
  }

  private func scroll(_ event: NSEvent) {
    settle?.cancel()
    // Whichever way the fingers mostly went; a wheel only goes up and down.
    let x = event.scrollingDeltaX, y = event.scrollingDeltaY
    let delta = abs(x) >= abs(y) ? x : y
    guard event.hasPreciseScrollingDeltas else {
      if delta != 0 { land(Double(minutes) - (delta > 0 ? 1 : -1)) }
      return
    }
    move(to: Slide.position(from: position ?? Double(minutes), moved: delta))
    let work = DispatchWorkItem { land(position ?? Double(minutes)) }
    settle = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
  }
}

private struct RulerTicks: View, Animatable {
  var position: Double
  var animatableData: Double {
    get { position }
    set { position = newValue }
  }

  var body: some View {
    Canvas { context, size in
      let step = Slide.tick
      let reach = Int(size.width / 2 / step) + 1
      let middle = Int(position.rounded())
      for value in (middle - reach)...(middle + reach) where value >= 0 && value <= Int(Slide.range.upperBound) {
        let x = size.width / 2 + CGFloat(Double(value) - position) * step
        let fade = max(0, 1 - abs(x - size.width / 2) / (size.width / 2 + 8))
        // The tick under the marker swells as it arrives.
        let near = max(0, 1 - abs(Double(value) - position))
        let tint = Double(value) < position - 0.5 ? NotchStyle.orange : Color.white.opacity(0.35)
        let height: CGFloat = (value % 5 == 0 ? 17 : 13) + 4 * near
        let width = 2 + near
        let bar = Path(roundedRect: CGRect(x: x - width / 2, y: 31 - height, width: width, height: height), cornerRadius: 1)
        context.fill(bar, with: .color(tint.opacity(fade * (1 - near))))
        context.fill(bar, with: .color(.white.opacity(near)))
        if value % 5 == 0 {
          context.draw(
            Text("\(value)").font(.system(size: 9, weight: .semibold))
              .foregroundStyle(Color.white.opacity(max(near, 0.5 * fade))),
            at: CGPoint(x: x, y: 5))
        }
      }
      var marker = Path()
      marker.move(to: CGPoint(x: size.width / 2, y: 33))
      marker.addLine(to: CGPoint(x: size.width / 2 - 4, y: 38))
      marker.addLine(to: CGPoint(x: size.width / 2 + 4, y: 38))
      context.fill(marker, with: .color(NotchStyle.orange))
    }
  }
}

private struct NookTodos: View {
  @ObservedObject var controller: NotchController
  @ObservedObject var shelf: NotchShelf
  @State private var text = ""
  @FocusState private var writing: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text("To-dos")
        Spacer()
        Text("\(shelf.todos.filter { !$0.done }.count)").monospacedDigit()
      }.font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
      ScrollViewReader { scroll in
        ScrollView(showsIndicators: false) {
          VStack(alignment: .leading, spacing: 7) {
            ForEach(shelf.todos) { row($0) }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: shelf.todos.count) { _, _ in scroll.scrollTo(shelf.todos.last?.id) }
      }
      if controller.typing {
        TextField("New task", text: $text)
          .textFieldStyle(.plain).font(.system(size: 12)).focused($writing)
          .padding(.horizontal, 8).frame(height: 22)
          .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.4)))
          .onSubmit {
            shelf.add(todo: text)
            finish()
          }
          .onExitCommand(perform: finish)
          .onAppear { writing = true }
      } else {
        NotchPill(
          title: "Add a task", symbol: "plus", tint: NotchStyle.orange, fill: NotchStyle.orange.opacity(0.18),
          height: 22
        ) { controller.type() }
      }
    }.padding(.vertical, 6)
  }

  private func finish() {
    text = ""
    controller.typing = false
  }

  private func row(_ todo: NotchTodo) -> some View {
    Button { shelf.toggle(todo.id) } label: {
      HStack(spacing: 7) {
        Image(systemName: todo.done ? "checkmark.circle.fill" : "circle").font(.system(size: 13))
          .foregroundStyle(NotchStyle.orange)
        Text(todo.title).font(.system(size: 12)).strikethrough(todo.done)
          .foregroundStyle(todo.done ? .secondary : .primary).lineLimit(1)
      }.contentShape(Rectangle())
    }
    .buttonStyle(.islandTile).id(todo.id)
    .contextMenu {
      Button("Delete") { shelf.remove(todo: todo.id) }
      Button("Clear Finished") { shelf.clearDone() }
    }
    .accessibilityAddTraits(todo.done ? .isSelected : [])
  }
}

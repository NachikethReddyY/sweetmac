import SwiftUI

/// What hangs from the menu bar item.
struct BatteryPanelView: View {
  @ObservedObject var battery: BatteryController
  var resize: (CGSize) -> Void = { _ in }
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    VStack(spacing: 10) {
      if let reading = battery.reading {
        BatteryOverview(battery: battery, reading: reading)
        BatteryCalibrationControls(battery: battery).batteryCard()
      } else {
        Text("macOS isn’t reporting a battery.").foregroundStyle(.secondary).padding(.vertical, 20)
      }
      HStack {
        Button("Open Sweetmac") { battery.openPage() }
      }
      .buttonStyle(.plain).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.top, 2)
    }
    .padding(14).frame(width: 330)
    .fixedSize(horizontal: false, vertical: true)
    .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
    .batteryGlass(shape)
    .onGeometryChange(for: CGSize.self) { $0.size } action: { resize($0) }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    // The panel has the keyboard without the app being active, so draw controls as usable.
    .environment(\.controlActiveState, .key)
  }
}

struct BatteryCalibrationControls: View {
  @ObservedObject var battery: BatteryController
  var showsStages = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(battery.calibration?.stage.title ?? "Guided calibration").font(.callout.weight(.semibold))
        Spacer(minLength: 8)
        if battery.calibration != nil {
          Button("Cancel", action: battery.stopCalibration)
        } else {
          Button("Start") { battery.startCalibration() }
        }
      }
      if showsStages && battery.calibration?.dischargeOnly != true {
        let stage = battery.calibration?.stage
        ForEach(BatteryCalibration.Stage.allCases, id: \.self) { step in
          Label(step.title, systemImage: stage == step ? "circle.inset.filled"
            : (stage?.rawValue ?? 0) > step.rawValue ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(stage == step ? Color.accentColor : Color.secondary)
          .accessibilityAddTraits(stage == step ? .isSelected : [])
        }
      }
      if let run = battery.calibration {
        Text(run.stage.instruction)
        if let end = run.holdUntil {
          Text("Hold ends at \(end.formatted(date: .omitted, time: .shortened)).").monospacedDigit()
        }
      } else {
        Text("Sweetmac tracks the cycle and tells you when to plug in or unplug.")
        Button("Discharge to 10%") { battery.startCalibration(dischargeOnly: true) }
        if let last = battery.lastCalibration {
          Text("Last completed \(last.formatted(date: .abbreviated, time: .omitted)).")
        }
      }
    }
    .font(.callout)
  }
}

extension View {
  /// Liquid Glass over a thin veil, so small text stays readable on a busy desktop.
  @ViewBuilder fileprivate func batteryGlass<S: InsettableShape>(_ shape: S) -> some View {
    if #available(macOS 26, *) {
      background(Color(nsColor: .windowBackgroundColor).opacity(0.45), in: shape).glassEffect(.regular, in: shape)
    } else {
      background(.regularMaterial, in: shape).overlay(shape.strokeBorder(.primary.opacity(0.1)))
    }
  }

  fileprivate func batteryCard() -> some View {
    padding(12).frame(maxWidth: .infinity, alignment: .leading)
      .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }
}

/// The charge, what is going on, where the power goes and how the battery is doing.
struct BatteryOverview: View {
  @ObservedObject var battery: BatteryController
  let reading: BatteryReading
  /// Off while nobody can see it.
  var moving = true
  @ObservedObject private var awake = KeepAwake.shared

  var body: some View {
    VStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 8) {
        HStack(alignment: .firstTextBaseline) {
          Text("\(reading.percent)%").font(.system(size: 26, weight: .semibold)).monospacedDigit()
          Text(BatteryStory.title(reading)).foregroundStyle(.secondary).lineLimit(1)
          Spacer(minLength: 4)
          reminder
        }
        ChargeBar(reading: reading, rules: $battery.rules)
      }.padding(.horizontal, 2)
      story
      flows
      figures
      VStack(alignment: .leading, spacing: 8) {
        Text("Last day").font(.callout.weight(.semibold))
        if battery.history.samples.count > 1 {
          BatteryGraph(samples: battery.history.samples)
        } else {
          Text("Your charge appears here as the day goes on.").font(.callout).foregroundStyle(.secondary)
        }
      }.batteryCard()
    }
  }

  private var reminder: some View {
    Button {
      battery.rules.remindsCharged.toggle()
    } label: {
      Label(
        battery.rules.remindsCharged ? "Remind at \(battery.rules.upper)%" : "Remind me",
        systemImage: battery.rules.remindsCharged ? "bell.fill" : "bell")
        .font(.callout.weight(.medium)).monospacedDigit()
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.primary.opacity(battery.rules.remindsCharged ? 0.12 : 0.06), in: Capsule())
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .help("A banner when charging reaches this level. It doesn’t stop charging.")
    .accessibilityAddTraits(battery.rules.remindsCharged ? .isSelected : [])
  }

  private var story: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 10) {
        Text("What’s going on").font(.callout.weight(.semibold))
        Spacer()
        sign("moon.fill", on: !awake.on, awake.on ? "Keep Awake is holding off sleep" : "Your Mac sleeps as usual")
        sign("powerplug.fill", on: reading.pluggedIn, reading.pluggedIn ? "Power adapter connected" : "No power adapter")
        sign(
          "battery.100percent", on: !reading.pluggedIn || reading.batteryHelps || reading.charging,
          reading.charging ? "Battery charging" : !reading.pluggedIn || reading.batteryHelps ? "Battery in use" : "Battery resting")
      }
      Text(BatteryStory.tell(reading, keptAwake: awake.on)).font(.callout).lineSpacing(1.5)
        .fixedSize(horizontal: false, vertical: true)
    }.batteryCard()
  }

  private func sign(_ symbol: String, on: Bool, _ label: String) -> some View {
    Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(.primary.opacity(on ? 0.85 : 0.22))
      .help(label).accessibilityLabel(label)
  }

  private var flows: some View {
    VStack(spacing: 10) {
      ForEach(PowerFlow.flows(reading)) { flow in FlowRow(flow: flow, moving: moving) }
    }.batteryCard()
  }

  private var figures: some View {
    VStack(spacing: 7) {
      if let health = reading.health, let capacity = reading.capacity {
        row("heart", "Maximum capacity", "\(capacity.formatted()) mAh", "\(health)%")
          .help("What a full charge holds now, against \(reading.designCapacity?.formatted() ?? "") mAh when new. System Settings evens its figure out over time, so it can read a few percent higher.")
      }
      if let cycles = reading.cycles { row("arrow.triangle.2.circlepath", "Cycle count", "\(cycles)") }
      Divider().padding(.vertical, 1)
      if let celsius = reading.temperature {
        row("thermometer.medium", "Battery temperature", celsius.formatted(.number.precision(.fractionLength(1))) + "°C")
      }
      if reading.charging {
        row("clock", reading.passesLimit ? "Time to full" : reading.macLimit.map { "Time to \($0)%" } ?? "Time to full", reading.minutesToFull.map(BatteryStory.time) ?? "—")
      } else if !reading.pluggedIn {
        row("clock", "Time remaining", reading.minutesLeft.map(BatteryStory.time) ?? "—")
      }
      if let rating = reading.adapterRating { row("powerplug", "Power adapter", "Up to \(rating) W") }
    }.batteryCard()
  }

  private func row(_ symbol: String, _ label: String, _ values: String...) -> some View {
    HStack(spacing: 8) {
      Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
      Text(label).foregroundStyle(.secondary)
      Spacer(minLength: 8)
      ForEach(values, id: \.self) { value in
        Text(value).fontWeight(.medium).monospacedDigit().padding(.leading, 8)
      }
    }.font(.callout).accessibilityElement(children: .combine)
  }
}

/// The charge as a bar. The handle is the level to be reminded at, the dashed line macOS’s own limit.
struct ChargeBar: View {
  let reading: BatteryReading
  @Binding var rules: BatteryRules

  private var color: Color {
    if reading.pluggedIn { return .green }
    return reading.percent <= 10 ? .red : reading.percent <= 20 ? .orange : .primary.opacity(0.32)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      GeometryReader { space in
        let width = space.size.width
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack(alignment: .leading) {
          ZStack(alignment: .leading) {
            Rectangle().fill(.primary.opacity(0.08))
            Rectangle().fill(color.gradient).frame(width: width * CGFloat(reading.percent) / 100)
            if let limit = reading.macLimit {
              Path {
                $0.move(to: CGPoint(x: 1, y: 0))
                $0.addLine(to: CGPoint(x: 1, y: 26))
              }
              .stroke(.primary.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
              .frame(width: 2).offset(x: width * CGFloat(limit) / 100 - 1)
              .accessibilityHidden(true)
            }
          }.clipShape(shape)
          if rules.remindsCharged {
            Capsule().fill(.primary).frame(width: 5, height: 34)
              .frame(width: 24, height: 34).contentShape(Rectangle())
              .offset(x: width * CGFloat(rules.upper) / 100 - 12)
              .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("bar")).onChanged { drag in
                  let percent = Int((drag.location.x / width * 100).rounded())
                  rules.upper = min(max(percent, BatteryRules.uppers.lowerBound), BatteryRules.uppers.upperBound)
                }
              )
              .help("Drag to choose when to be reminded")
              .accessibilityElement().accessibilityLabel("Remind me at").accessibilityValue("\(rules.upper)%")
              .accessibilityAdjustableAction { direction in
                let percent = rules.upper + (direction == .increment ? 5 : -5)
                rules.upper = min(max(percent, BatteryRules.uppers.lowerBound), BatteryRules.uppers.upperBound)
              }
          }
        }.frame(height: 26).frame(maxHeight: .infinity).coordinateSpace(.named("bar"))
      }.frame(height: 34)
      if let limit = reading.macLimit {
        Text(rules.remindsCharged && rules.upper == limit
             ? "The reminder and the macOS charge limit are both at \(limit)%."
             : "The dashed line is the \(limit)% limit set in macOS.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
  }
}

/// Where power comes from, how much of it, and where it goes.
struct FlowRow: View {
  let flow: PowerFlow
  let moving: Bool

  var body: some View {
    HStack(spacing: 9) {
      end(flow.from)
      FlowDots(watts: flow.watts, moving: moving, color: color)
      Text(BatteryStory.watts(flow.watts)).fontWeight(.semibold).monospacedDigit().fixedSize()
      FlowDots(watts: flow.watts, moving: moving, color: color)
      end(flow.to)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(flow.from.rawValue) to \(flow.to.rawValue)")
    .accessibilityValue(flow.watts == nil ? "Not known yet" : BatteryStory.watts(flow.watts))
  }

  private var color: Color { flow.from == .adapter ? .green : .orange }

  private func end(_ end: PowerFlow.End) -> some View {
    let symbol = switch end {
    case .adapter: "powerplug.fill"
    case .battery: "battery.75percent"
    case .mac: "laptopcomputer"
    }
    return Image(systemName: symbol).font(.system(size: 15)).frame(width: 38, height: 32)
      .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
      .help(end.rawValue)
  }
}

/// Dots drifting the way the power goes, faster with more of it. Still with Reduce Motion.
private struct FlowDots: View {
  let watts: Double?
  let moving: Bool
  let color: Color
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let still = !moving || reduceMotion || (watts ?? 0) <= 0
    TimelineView(.animation(minimumInterval: 1 / 24, paused: still)) { time in
      Canvas { context, size in
        let gap: CGFloat = 11
        let speed = 10 + min(watts ?? 0, 60) / 3
        let shift = still ? 0 : CGFloat((time.date.timeIntervalSinceReferenceDate * speed).truncatingRemainder(dividingBy: gap))
        var x = shift + 2
        while x < size.width {
          // Fade at both ends so dots don’t pop in and out.
          let edge = min(x, size.width - x) / 10
          context.fill(
            Path(ellipseIn: CGRect(x: x - 1.75, y: size.height / 2 - 1.75, width: 3.5, height: 3.5)),
            with: .color(color.opacity(watts == nil ? 0.25 : min(1, max(0, edge)) * 0.9)))
          x += gap
        }
      }
    }.frame(maxWidth: .infinity).frame(height: 8)
  }
}

/// Tells whether the window it is in can be seen, so nothing works for a closed or covered one.
struct SeenInWindow: NSViewRepresentable {
  let changed: (Bool) -> Void

  func makeNSView(context: Context) -> Probe { Probe(changed) }
  func updateNSView(_ view: Probe, context: Context) {}
  static func dismantleNSView(_ view: Probe, coordinator: ()) { view.stop() }

  final class Probe: NSView {
    private let changed: (Bool) -> Void
    private var observer: NSObjectProtocol?
    init(_ changed: @escaping (Bool) -> Void) {
      self.changed = changed
      super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      observer.map(NotificationCenter.default.removeObserver)
      observer = window.map { window in
        NotificationCenter.default.addObserver(
          forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.tell() } }
      }
      tell()
    }
    private func tell() {
      let seen = window?.occlusionState.contains(.visible) == true
      // Not in the middle of SwiftUI’s own update.
      DispatchQueue.main.async { [changed] in changed(seen) }
    }
    func stop() {
      observer.map(NotificationCenter.default.removeObserver)
      observer = nil
      DispatchQueue.main.async { [changed] in changed(false) }
    }
  }
}

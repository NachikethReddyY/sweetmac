import SwiftUI

final class ReminderWidgetModel: ObservableObject {
  enum Stage: Equatable { case idle, duration, task }
  @Published var stage = Stage.idle
  @Published var minutes = 1
  @Published var title = ""
  /// Stays as last chosen.
  @Published var kind = Reminder.Kind.task
  /// Called when composing ends, with whether a timer was started.
  var finished: ((Bool) -> Void)?

  func compose(title: String = "") {
    guard stage == .idle else {
      if !title.isEmpty { self.title = title }
      return
    }
    minutes = 1
    self.title = title
    stage = .duration
  }
  func collapse(created: Bool = false) {
    guard stage != .idle else { return }
    stage = .idle
    finished?(created)
  }
}

/// Liquid Glass, which bends and samples whatever is behind it. The glass turns pale over a white
/// page, so a layer of smoke between it and the white lettering keeps that readable anywhere.
extension View {
  @ViewBuilder func widgetGlass<S: Shape>(_ shape: S) -> some View {
    if #available(macOS 26, *) {
      self.background {
        ZStack {
          shape.fill(.black.opacity(0.55))
          shape.stroke(.white.opacity(0.3), lineWidth: 1)
        }
      }
      .glassEffect(.regular.interactive(), in: shape)
      .environment(\.colorScheme, .dark)
    } else {
      background {
        ZStack {
          shape.fill(.ultraThinMaterial)
          shape.fill(.black.opacity(0.45))
          shape.stroke(.white.opacity(0.25), lineWidth: 1)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.28), radius: 9, y: 5)
      }
      .environment(\.colorScheme, .dark)
    }
  }
}

/// Takes the first click even while another app is active, so one click is enough.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// How far the handle has been pulled, in points, against the minutes it sets. A minute is
/// 6 points up to an hour, then the pull speeds up so the whole range is within reach.
enum Pull {
  static let longest: CGFloat = 700
  private static let hour: CGFloat = 360

  static func minutes(_ distance: CGFloat) -> Int {
    let d = min(longest, max(0, distance))
    if d <= hour { return 1 + Int(d / 6) }
    let rest = (d - hour) / (longest - hour)
    return ReminderStore.clamp(61 + Int(938 * rest * rest))
  }

  static func distance(_ minutes: Int) -> CGFloat {
    if minutes <= 61 { return CGFloat(minutes - 1) * 6 }
    return hour + (longest - hour) * (CGFloat(minutes - 61) / 938).squareRoot()
  }
}

/// A clock whose hand turns with the minutes.
struct ClockDial: View {
  let minutes: Int
  var body: some View {
    ZStack {
      Circle().strokeBorder(lineWidth: 1.3)
      Capsule().frame(width: 1.4, height: 4.5).offset(y: -2)
        .rotationEffect(.degrees(Double(minutes) * 6))
    }.frame(width: 14, height: 14).accessibilityHidden(true)
  }
}

/// A capsule whose long edges bow inward while it is being stretched.
struct ElasticCapsule: Shape {
  /// How far each long edge dips at its middle.
  var pinch: CGFloat
  var animatableData: CGFloat {
    get { pinch }
    set { pinch = newValue }
  }
  func path(in rect: CGRect) -> Path {
    let r = rect.height / 2
    let left = rect.minX + r, right = rect.maxX - r, third = (right - left) / 3
    let dip = pinch * 4 / 3
    var path = Path()
    path.move(to: CGPoint(x: left, y: rect.minY))
    path.addCurve(
      to: CGPoint(x: right, y: rect.minY),
      control1: CGPoint(x: left + third, y: rect.minY + dip),
      control2: CGPoint(x: right - third, y: rect.minY + dip))
    path.addArc(
      center: CGPoint(x: right, y: rect.midY), radius: r,
      startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
    path.addCurve(
      to: CGPoint(x: left, y: rect.maxY),
      control1: CGPoint(x: right - third, y: rect.maxY - dip),
      control2: CGPoint(x: left + third, y: rect.maxY - dip))
    path.addArc(
      center: CGPoint(x: left, y: rect.midY), radius: r,
      startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
    path.closeSubpath()
    return path
  }
}

struct ReminderWidget: View {
  let controller: RemindersController
  @ObservedObject var model: ReminderWidgetModel
  @ObservedObject private var store: ReminderStore
  @State private var drag: (mouse: CGFloat, pull: CGFloat)?
  @State private var pull: CGFloat = 0
  @State private var move: (mouse: CGPoint, origin: CGPoint)?
  @State private var moved = false
  @State private var typingMinutes = false
  @State private var minutesText = ""
  @State private var hovered: Reminder.ID?
  @FocusState private var focus: Field?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private enum Field { case minutes, title }
  private let height: CGFloat = 34
  private let restingWidth: CGFloat = 138
  private let taskWidth: CGFloat = 200

  /// While held, the pill is as much longer as the handle has been pulled.
  private var stretch: CGFloat { drag == nil ? 0 : pull }

  init(controller: RemindersController, model: ReminderWidgetModel) {
    self.controller = controller
    self.model = model
    store = controller.store
  }

  private var spring: Animation? { reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.28) }

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      addButton
      if model.stage == .idle {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
          HStack(alignment: .top, spacing: 8) {
            ForEach(store.active) { ring($0, now: context.date) }
          }
        }
        .transition(.opacity)
      } else {
        pill.transition(
          reduceMotion ? .opacity : .scale(scale: 0.25, anchor: .leading).combined(with: .opacity))
      }
    }
    // Room for shadows, the delete badge and the hover label.
    .padding(.horizontal, store.active.isEmpty || model.stage != .idle ? 16 : 70)
    .padding(.top, 10)
    .padding(.bottom, model.stage == .idle && !store.active.isEmpty ? 40 : 18)
    .fixedSize()
    .onGeometryChange(for: CGSize.self) { $0.size } action: { controller.place(size: $0) }
    // The window is already the right size; keep the content at its top while springs settle.
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .foregroundStyle(.white)
    .environment(\.colorScheme, .dark)
    .animation(spring, value: model.stage)
    .animation(spring, value: store.active)
    .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.3), value: stretch)
    .onChange(of: model.stage) { _, stage in
      typingMinutes = false
      if stage == .task { DispatchQueue.main.async { focus = .title } }
    }
    .onExitCommand { model.collapse() }
  }

  /// Turns into the cancel button while composing. A click acts and a drag moves the widget,
  /// so this can't be a Button.
  private var addButton: some View {
    let idle = model.stage == .idle
    return Image(systemName: "plus").font(.system(size: 14, weight: .semibold))
      .rotationEffect(.degrees(idle ? 0 : 45))
      .frame(width: height, height: height).contentShape(Circle())
      .widgetGlass(Circle())
      .gesture(moving)
      .accessibilityElement().accessibilityLabel(idle ? "New reminder" : "Cancel")
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { press() }
      .help(idle ? "New reminder. Drag to move." : "Cancel")
  }

  private func press() {
    if model.stage == .idle { model.compose() } else { model.collapse() }
  }

  /// One surface for both steps, so it reshapes from the time to the task.
  private var pill: some View {
    let setting = model.stage == .duration
    return ZStack {
      if setting {
        durationContent.transition(.opacity)
      } else {
        taskContent.transition(.opacity)
      }
    }
    .font(.system(size: 13, weight: .medium)).lineLimit(1)
    .frame(width: setting ? restingWidth + stretch : taskWidth, height: height)
    .widgetGlass(ElasticCapsule(pinch: reduceMotion || !setting ? 0 : min(8, stretch / 22)))
  }

  private var durationContent: some View {
    HStack(spacing: 7) {
      ClockDial(minutes: model.minutes)
      if typingMinutes {
        TextField("", text: $minutesText)
          .textFieldStyle(.plain).frame(width: 30).focused($focus, equals: .minutes)
          .onChange(of: minutesText) { _, value in
            minutesText = String(value.filter(\.isNumber).prefix(3))
            model.minutes = ReminderStore.clamp(Int(minutesText) ?? 1)
          }
          .onSubmit { model.stage = .task }
        Text("min").fixedSize()
      } else {
        Button {
          minutesText = ""
          typingMinutes = true
          DispatchQueue.main.async { focus = .minutes }
        } label: {
          Text("\(model.minutes) min").monospacedDigit().fixedSize()
        }.buttonStyle(.plain).help("Click to type up to 999 minutes")
      }
      if stretch > 30 {
        Text("•  " + Date().addingTimeInterval(Double(model.minutes * 60))
          .formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()))
          .foregroundStyle(.white.opacity(0.8)).monospacedDigit().fixedSize()
          .transition(.opacity)
      }
      Spacer(minLength: 0)
      HStack(spacing: 2.5) {
        ForEach(0..<3, id: \.self) { _ in Capsule().frame(width: 2, height: 11) }
      }
      .foregroundStyle(.white.opacity(0.55))
      .frame(width: 28, height: height).contentShape(Rectangle())
      .gesture(stretching)
      .onHover { inside in
        guard drag == nil else { return }
        if inside { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
      }
      .accessibilityElement().accessibilityLabel("Minutes")
      .accessibilityValue("\(model.minutes)")
      .accessibilityAdjustableAction {
        model.minutes = ReminderStore.clamp(model.minutes + ($0 == .increment ? 1 : -1))
      }
      .accessibilityAction(named: "Continue") { model.stage = .task }
      .help("Drag to set the time, or click to continue")
    }
    .padding(.leading, 11).padding(.trailing, 4)
  }

  private var taskContent: some View {
    let task = model.kind == .task
    return HStack(spacing: 8) {
      HStack(spacing: 7) {
        Button {
          switchKind()
          focus = .title
        } label: {
          Image(systemName: model.kind.symbol).font(.system(size: 14))
            .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain).pointingHand()
        .help(task ? "Task. Click for a reminder." : "Reminder. Click for a task.")
        .accessibilityLabel(model.kind.rawValue)
        Button("\(model.minutes) min") { model.stage = .duration }
          .buttonStyle(.plain).monospacedDigit().pointingHand().help("Change the time")
      }
      .padding(.horizontal, 8).frame(height: height - 8)
      .background(.white.opacity(0.14), in: Capsule())
      ZStack(alignment: .leading) {
        if model.title.isEmpty {
          Text(model.kind.rawValue + "…").foregroundStyle(.white.opacity(0.7))
            .id(model.kind)
            .transition(.asymmetric(
              insertion: .move(edge: .top).combined(with: .opacity),
              removal: .move(edge: .bottom).combined(with: .opacity)))
            .allowsHitTesting(false)
        }
        TextField("", text: $model.title)
          .textFieldStyle(.plain).focused($focus, equals: .title)
          .onSubmit(create).accessibilityLabel(model.kind.rawValue)
          .onKeyPress(keys: [.upArrow, .downArrow]) { _ in
            switchKind()
            return .handled
          }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
    }
    .padding(.leading, 4).padding(.trailing, 12)
  }

  private func switchKind() {
    withAnimation(spring) { model.kind = model.kind == .task ? .reminder : .task }
    controller.perform(.alignment)
  }

  private func create() {
    controller.add(model.title, minutes: model.minutes, kind: model.kind)
    model.collapse(created: true)
  }

  private func ring(_ reminder: Reminder, now: Date) -> some View {
    let over = hovered == reminder.id
    return Button {
      controller.delete(reminder.id)
    } label: {
      ZStack {
        Circle().stroke(.primary.opacity(0.15), lineWidth: 2.5).padding(2)
        Circle().trim(from: 0, to: reminder.progress(at: now))
          .stroke(.primary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
          .rotationEffect(.degrees(-90)).padding(2)
        Text(reminder.countdown(at: now)).font(.system(size: 11, weight: .bold)).monospacedDigit()
      }.frame(width: height, height: height).contentShape(Circle())
    }
    .buttonStyle(.plain).widgetGlass(Circle())
    .overlay(alignment: .topTrailing) {
      if over {
        Image(systemName: "xmark.circle.fill").font(.system(size: 12))
          .symbolRenderingMode(.hierarchical).offset(x: 3, y: -3).allowsHitTesting(false)
      }
    }
    .overlay(alignment: .top) {
      if over {
        HStack(spacing: 6) {
          Text(reminder.title).lineLimit(1).frame(maxWidth: 120)
          Text(reminder.due, style: .time).foregroundStyle(.secondary)
        }
        .font(.system(size: 11, weight: .medium)).fixedSize()
        .padding(.horizontal, 9).padding(.vertical, 5)
        .widgetGlass(Capsule()).offset(y: height + 6).allowsHitTesting(false)
      }
    }
    .zIndex(over ? 1 : 0)
    .onHover { hovered = $0 ? reminder.id : (hovered == reminder.id ? nil : hovered) }
    .accessibilityLabel("\(reminder.title), \(reminder.countdown(at: now)) left")
    .accessibilityHint("Deletes this timer")
  }

  /// Reads the pointer on screen, because the window moves under the gesture as it resizes.
  private var stretching: some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { _ in
        let x = NSEvent.mouseLocation.x
        let start = drag ?? (x, Pull.distance(model.minutes))
        drag = start
        typingMinutes = false
        NSCursor.closedHand.set()
        pull = min(Pull.longest, max(0, start.pull + x - start.mouse))
        let minutes = Pull.minutes(pull)
        if minutes != model.minutes {
          model.minutes = minutes
          controller.step()
        }
      }
      .onEnded { _ in
        NSCursor.arrow.set()
        withAnimation(spring) {
          drag = nil
          model.stage = .task
        }
      }
  }

  private var moving: some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { _ in
        let mouse = NSEvent.mouseLocation
        let start = move ?? (mouse, controller.widgetOrigin)
        move = start
        guard moved || hypot(mouse.x - start.mouse.x, mouse.y - start.mouse.y) > 4 else { return }
        moved = true
        controller.moveWidget(
          to: CGPoint(
            x: start.origin.x + mouse.x - start.mouse.x, y: start.origin.y + mouse.y - start.mouse.y))
      }
      .onEnded { _ in
        if !moved { press() }
        moved = false
        move = nil
      }
  }
}

extension View {
  func pointingHand() -> some View {
    onHover { if $0 { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() } }
  }
}

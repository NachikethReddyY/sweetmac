import Combine
import SwiftUI

/// What the Smart Card can show. The order here is the priority it starts with.
enum StackCard: String, CaseIterable, Identifiable, Codable {
  case event, timer, focus, player, messages, download, attention
  var id: Self { self }

  var title: String {
    switch self {
    case .event: "Upcoming Event"
    case .timer: "Reminder Timer"
    case .focus: "Focus Session"
    case .player: "Now Playing"
    case .messages: "Notifications"
    case .download: "Video Download"
    case .attention: "Battery and Disk Warnings"
    }
  }

  var symbol: String {
    switch self {
    case .event: "calendar"
    case .timer: "timer"
    case .focus: "rhombus.fill"
    case .player: "music.note"
    case .messages: "bubble.left.fill"
    case .download: "arrow.down.circle"
    case .attention: "exclamationmark.triangle.fill"
    }
  }
}

/// Which cards show, in what order, and which is in front.
enum StackRules {
  /// Your order, with any card it doesn't mention, such as a new one, at the end.
  static func priority(_ saved: [StackCard]) -> [StackCard] {
    var seen: Set<StackCard> = []
    return (saved + StackCard.allCases).filter { seen.insert($0).inserted }
  }

  /// What can't wait goes first; otherwise your order.
  static func pages(present: Set<StackCard>, priority saved: [StackCard], off: Set<StackCard>, urgent: Set<StackCard>)
    -> [StackCard]
  {
    let all = priority(saved).filter { present.contains($0) && !off.contains($0) }
    return all.filter(urgent.contains) + all.filter { !urgent.contains($0) }
  }

  /// The card you flipped to stays while you are using it. Something newly urgent takes over.
  static func front(pages: [StackCard], picked: StackCard?) -> StackCard? {
    picked.flatMap { pages.contains($0) ? $0 : nil } ?? pages.first
  }
}

@MainActor final class DockStack: ObservableObject {
  static let shared = DockStack()
  /// How long a card you flipped to stays in front once the pointer has left.
  static let hold: TimeInterval = 30

  @Published private(set) var pages: [StackCard] = []
  @Published private(set) var front: StackCard?
  private var picked: StackCard?
  private var pickedAt = Date.distantPast
  private var urgent: Set<StackCard> = []
  var pointing = false

  private static func kind(_ card: StackCard) -> DockActivity.Kind? {
    switch card {
    case .event: .event
    case .timer: .reminder
    case .focus: .focus
    case .download: .video
    case .player, .messages, .attention: nil
    }
  }

  func activity(_ card: StackCard) -> DockActivity? {
    Self.kind(card).flatMap { kind in DockActivities.shared.items.first { $0.kind == kind } }
  }

  /// Battery running out or a disk nearly full, as a line to show. Nil while all is well.
  static func warning(_ readings: [SystemSampler.Reading]) -> (title: String, detail: String, symbol: String)? {
    if let battery = readings.first(where: { $0.metric == .battery }), !battery.pluggedIn,
      let share = battery.fraction, share <= 0.2
    {
      return ("Battery \(battery.value)", "Plug in soon", "battery.25percent")
    }
    if let disk = readings.first(where: { $0.metric == .disk }), let share = disk.fraction, share >= 0.92 {
      return ("Disk \(disk.value) full", "Free some space", "internaldrive")
    }
    return nil
  }

  private func now() -> (present: Set<StackCard>, urgent: Set<StackCard>) {
    var present: Set<StackCard> = [], urgent: Set<StackCard> = []
    for card in StackCard.allCases where activity(card) != nil { present.insert(card) }
    // Ten minutes before an event, and the last minute of a timer.
    if let start = DockActivities.shared.eventStart, start.timeIntervalSinceNow <= 600 { urgent.insert(.event) }
    if let left = activity(.timer)?.value, left.hasPrefix("0:") { urgent.insert(.timer) }
    if DockMedia.shared.audible { present.insert(.player) }
    if !ShelfAlerts.shared.waiting.isEmpty { present.insert(.messages) }
    if Self.warning(DockHistory.shared.readings) != nil {
      present.insert(.attention)
      if DockHistory.shared.readings.contains(where: { $0.metric == .battery && !$0.pluggedIn && ($0.fraction ?? 1) <= 0.1 }) {
        urgent.insert(.attention)
      }
    }
    return (present, urgent)
  }

  func refresh(priority: [StackCard], off: Set<StackCard>) {
    let state = now()
    let next = StackRules.pages(present: state.present, priority: priority, off: off, urgent: state.urgent)
    // Something that has just become urgent interrupts; so does a choice left alone too long.
    let new = state.urgent.intersection(next).subtracting(urgent)
    urgent = state.urgent
    if pointing { pickedAt = Date() }
    if !new.isEmpty || Date().timeIntervalSince(pickedAt) > Self.hold { picked = nil }
    if next != pages { pages = next }
    let shown = StackRules.front(pages: next, picked: picked)
    if shown != front { front = shown }
  }

  /// After the ranking is changed.
  func reorder(_ config: DockConfig) {
    picked = nil
    refresh(priority: config.cards, off: config.off)
  }

  func pick(_ card: StackCard) {
    picked = card
    pickedAt = Date()
    front = card
  }

  /// The next or previous card, round and round.
  func step(_ by: Int) {
    guard pages.count > 1, let front, let at = pages.firstIndex(of: front) else { return }
    pick(pages[(at + by + pages.count) % pages.count])
  }
}

/// One section of the shelf that holds everything going on, a card at a time.
struct StackWidget: View {
  @ObservedObject private var stack = DockStack.shared
  @ObservedObject private var activities = DockActivities.shared
  @ObservedObject private var alerts = ShelfAlerts.shared
  @ObservedObject private var store = DockShelfStore.shared
  @Environment(\.dockZoom) private var zoom
  @State private var scrolls: Any?
  @State private var travel: CGFloat = 0
  @State private var flipped = false

  private func pt(_ size: CGFloat) -> CGFloat { size / zoom }

  var body: some View {
    HStack(spacing: pt(4)) {
      Group {
        if let card = stack.front { page(card) }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .id(stack.front)
      .transition(.push(from: .bottom))
      if stack.pages.count > 1 {
        VStack(spacing: pt(2)) {
          ForEach(stack.pages) { card in
            Button { stack.pick(card) } label: {
              Circle().fill(.primary.opacity(card == stack.front ? 0.95 : 0.35))
                .frame(width: pt(5), height: pt(5)).frame(width: pt(12), height: pt(6)).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(card.title)
            .accessibilityLabel(card.title)
            .accessibilityAddTraits(card == stack.front ? .isSelected : [])
          }
        }
      }
    }
    .clipped()
    .animation(.spring(duration: 0.28, bounce: 0.1), value: stack.front)
    .contentShape(Rectangle())
    .onHover { over in
      stack.pointing = over
      over ? watch() : unwatch()
    }
    .onDisappear { unwatch() }
    .contextMenu {
      if let card = stack.front {
        Button("Show \(card.title) First") {
          store.promote(card)
          stack.reorder(store.config)
        }
        Button("Don’t Show \(card.title) Here") { store.setCard(card, shown: false) }
        Divider()
      }
      Button("Customize Smart Card…") { DockShelfController.shared.openSettings() }
    }
  }

  /// Two fingers over the card, or a turn of the wheel, flips it. One swipe, one card.
  private func watch() {
    guard scrolls == nil else { return }
    scrolls = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
      MainActor.assumeIsolated { scrolled(event) }
      return nil
    }
  }

  private func unwatch() {
    scrolls.map(NSEvent.removeMonitor)
    scrolls = nil
  }

  private func scrolled(_ event: NSEvent) {
    let across = event.scrollingDeltaX, down = event.scrollingDeltaY
    let delta = abs(across) > abs(down) ? across : down
    guard event.hasPreciseScrollingDeltas else {
      if delta != 0 { stack.step(delta < 0 ? 1 : -1) }
      return
    }
    if event.phase == .began {
      travel = 0
      flipped = false
    }
    guard event.momentumPhase.isEmpty else { return }
    travel += delta
    if !flipped && abs(travel) > 30 {
      flipped = true
      stack.step(travel < 0 ? 1 : -1)
    }
  }

  @ViewBuilder private func page(_ card: StackCard) -> some View {
    switch card {
    case .player: PlayerWidget()
    case .messages:
      if let first = alerts.waiting.first {
        line(
          icon: "bubble.left.fill", title: first.title, detail: first.body,
          extra: alerts.waiting.count > 1 ? "\(alerts.waiting.count)" : nil, action: alerts.toggle)
      }
    case .attention:
      if let warning = DockStack.warning(DockHistory.shared.readings) {
        line(icon: warning.symbol, title: warning.title, detail: warning.detail, action: {})
      }
    case .event, .timer, .focus, .download:
      if let activity = stack.activity(card) {
        line(
          icon: activity.symbol, title: activity.value, detail: activity.label,
          action: { activities.open(activity) })
      }
    }
  }

  private func line(icon: String, title: String, detail: String, extra: String? = nil, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      HStack(spacing: pt(10)) {
        Image(systemName: icon).font(.system(size: pt(15), weight: .semibold))
          .frame(width: pt(36), height: pt(36)).background(.primary.opacity(0.14), in: Circle())
        VStack(alignment: .leading, spacing: 1) {
          Text(title).font(.system(size: pt(15), weight: .semibold)).monospacedDigit()
          Text(detail).font(.system(size: pt(11))).opacity(0.85)
        }
        .lineLimit(1)
        Spacer(minLength: 0)
        if let extra {
          Text(extra).font(.system(size: pt(10), weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, pt(5)).frame(minWidth: pt(16), minHeight: pt(16)).background(.red, in: Capsule())
        }
      }
      .padding(.horizontal, pt(4))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(title), \(detail)")
  }
}

/// The part of the Dock Shelf page that ranks the cards.
struct StackSettings: View {
  @ObservedObject var store: DockShelfStore

  var body: some View {
    let order = StackRules.priority(store.config.cards)
    Section {
      ForEach(order) { card in
        HStack {
          Toggle(isOn: Binding(get: { !store.config.off.contains(card) }, set: { store.setCard(card, shown: $0) })) {
            Label(card.title, systemImage: card.symbol)
          }
          Spacer()
          Button("Higher", systemImage: "chevron.up") { store.moveCard(card, by: -1) }
            .disabled(card == order.first)
          Button("Lower", systemImage: "chevron.down") { store.moveCard(card, by: 1) }
            .disabled(card == order.last)
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.borderless)
      }
    } header: {
      Text("Smart Card, most important first")
    } footer: {
      Text(
        "A card appears only while there is something to show. Swipe with two fingers on it to see the others. An event within ten minutes, a timer in its last minute and a nearly empty battery go to the front."
      )
    }
  }
}

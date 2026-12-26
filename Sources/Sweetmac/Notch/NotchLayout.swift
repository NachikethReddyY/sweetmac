import CoreGraphics

/// The blocks of the Nook page.
enum NookWidget: String, CaseIterable, Codable {
  case player = "Player", stats = "System", timer = "Timer", todos = "To-dos", calendar = "Calendar",
    mirror = "Mirror", shortcuts = "Shortcuts", notes = "Notes"

  /// Off until asked for.
  var optional: Bool { [.calendar, .mirror, .shortcuts, .notes].contains(self) }

  var symbol: String {
    switch self {
    case .player: "play.circle"
    case .stats: "cpu"
    case .timer: "timer"
    case .todos: "checklist"
    case .calendar: "calendar"
    case .mirror: "web.camera"
    case .shortcuts: "square.2.layers.3d"
    case .notes: "note.text"
    }
  }

  var width: CGFloat {
    switch self {
    case .player: 224
    case .stats: 156
    case .timer: 204
    case .todos: 112
    case .calendar: 176
    case .mirror: 118
    case .shortcuts: 150
    case .notes: 176
    }
  }
}

/// Activities the island can be told to leave out. Agents, charging and the levels have switches
/// of their own.
enum NotchActivity: String, CaseIterable {
  case music = "Music and video", focus = "Focus timer", reminders = "Reminder timers", awake = "Keep Awake",
    devices = "Bluetooth devices"

  var symbol: String {
    switch self {
    case .music: "music.note"
    case .focus: "timer"
    case .reminders: "clock"
    case .awake: "cup.and.saucer.fill"
    case .devices: "airpods"
    }
  }
}

/// Round buttons beside the open notch.
enum NotchAction: String, CaseIterable, Codable {
  case settings = "Settings", screenshot = "Screenshot", clipboard = "Clipboard", notes = "Notes",
    focus = "Focus Timer", mute = "Mute", float = "Float Video", studio = "Studio", awake = "Keep Awake"

  var symbol: String {
    switch self {
    case .settings: "gearshape"
    case .screenshot: "camera.viewfinder"
    case .clipboard: "doc.on.clipboard"
    case .notes: "note.text"
    case .focus: "timer"
    case .mute: "speaker.slash"
    case .float: "pip"
    case .studio: "wand.and.stars"
    case .awake: "cup.and.saucer"
    }
  }

  /// The utility it belongs to; its button hides while that is off.
  var tool: SuitePage? {
    switch self {
    case .settings, .mute: nil
    case .screenshot: .screenshot
    case .clipboard: .clipboard
    case .notes: .notes
    case .focus: .focus
    case .float: .float
    case .studio: .studio
    case .awake: .switches
    }
  }
}

enum NotchScale: String, CaseIterable {
  case compact = "Compact", standard = "Standard", spacious = "Spacious"

  var factor: CGFloat {
    switch self {
    case .compact: 0.88
    case .standard: 1
    case .spacious: 1.12
    }
  }

  var symbol: String {
    switch self {
    case .compact: "arrow.down.and.line.horizontal.and.arrow.up"
    case .standard: "rectangle"
    case .spacious: "arrow.up.and.down"
    }
  }
}

/// What the open notch shows and in what order, as arranged by hand.
struct NotchLayout: Codable, Equatable {
  var pages: [String] = NotchTab.allCases.map(\.rawValue)
  var hiddenPages: Set<String> = []
  var hiddenActivities: Set<String> = []
  var widgets: [String] = NookWidget.allCases.map(\.rawValue)
  var hiddenWidgets: Set<String> = []
  /// The optional blocks that are on, the widths chosen by hand, and the shortcuts picked.
  var extras: Set<String> = []
  var widths: [String: Double] = [:]
  var shortcuts: [String] = []
  var left: [String] = []
  var right: [String] = [NotchAction.settings.rawValue]
  var size = NotchScale.standard.rawValue
  /// Liquid Glass below the camera while open, and in place of black while closed.
  var glass = true
  var glassClosed = false

  var scale: CGFloat { (NotchScale(rawValue: size) ?? .standard).factor }
  var leftActions: [NotchAction] { left.compactMap(NotchAction.init) }
  var rightActions: [NotchAction] { right.compactMap(NotchAction.init) }
  static let perSide = 3

  /// Puts an action at `index` on a side, taking it from wherever it was.
  mutating func place(_ action: String, onLeft: Bool, before target: String? = nil) {
    guard NotchAction(rawValue: action) != nil, action != target else { return }
    var side = (onLeft ? left : right).filter { $0 != action }
    guard side.count < Self.perSide else { return }
    left.removeAll { $0 == action }
    right.removeAll { $0 == action }
    side.insert(action, at: target.flatMap { side.firstIndex(of: $0) } ?? side.count)
    if onLeft { left = side } else { right = side }
  }

  init(
    pages: [String] = NotchTab.allCases.map(\.rawValue), widgets: [String] = NookWidget.allCases.map(\.rawValue)
  ) {
    self.pages = pages
    self.widgets = widgets
  }

  /// A layout saved before a choice existed keeps the rest.
  init(from decoder: Decoder) throws {
    let saved = try decoder.container(keyedBy: CodingKeys.self)
    func read<Value: Decodable>(_ key: CodingKeys, into value: inout Value) throws {
      value = try saved.decodeIfPresent(Value.self, forKey: key) ?? value
    }
    try read(.pages, into: &pages)
    try read(.hiddenPages, into: &hiddenPages)
    try read(.hiddenActivities, into: &hiddenActivities)
    try read(.widgets, into: &widgets)
    try read(.hiddenWidgets, into: &hiddenWidgets)
    try read(.extras, into: &extras)
    try read(.widths, into: &widths)
    try read(.shortcuts, into: &shortcuts)
    try read(.left, into: &left)
    try read(.right, into: &right)
    try read(.size, into: &size)
    try read(.glass, into: &glass)
    try read(.glassClosed, into: &glassClosed)
  }

  /// Every page in its place; ones added since the layout was saved go last.
  var orderedPages: [NotchTab] { Self.ordered(pages, NotchTab.allCases) }
  var orderedWidgets: [NookWidget] { Self.ordered(widgets, NookWidget.allCases) }
  var shownWidgets: [NookWidget] { orderedWidgets.filter(shows) }

  func announces(_ activity: NotchActivity) -> Bool { !hiddenActivities.contains(activity.rawValue) }

  mutating func announce(_ activity: NotchActivity, _ on: Bool) {
    if on { hiddenActivities.remove(activity.rawValue) } else { hiddenActivities.insert(activity.rawValue) }
  }

  func shows(_ widget: NookWidget) -> Bool {
    widget.optional ? extras.contains(widget.rawValue) : !hiddenWidgets.contains(widget.rawValue)
  }

  /// Turning one on does nothing if the page has no room left.
  mutating func show(_ widget: NookWidget, _ on: Bool) {
    if on && !shows(widget) && !fits(widget) { return }
    if widget.optional {
      if on { extras.insert(widget.rawValue) } else { extras.remove(widget.rawValue) }
    } else {
      if on { hiddenWidgets.remove(widget.rawValue) } else { hiddenWidgets.insert(widget.rawValue) }
    }
  }

  static let widest: CGFloat = 1040
  static func range(_ widget: NookWidget) -> ClosedRange<CGFloat> { widget.width...(widget.width * 1.6).rounded() }

  func width(_ widget: NookWidget) -> CGFloat {
    let range = Self.range(widget)
    return min(max(widths[widget.rawValue].map { CGFloat($0) } ?? widget.width, range.lowerBound), range.upperBound)
  }

  private func span(_ widgets: [NookWidget]) -> CGFloat {
    // A rule and its margins sit between neighbours.
    widgets.map { width($0) }.reduce(0, +) + 29 * CGFloat(max(widgets.count - 1, 0))
  }

  func fits(_ widget: NookWidget) -> Bool { span(shownWidgets.filter { $0 != widget } + [widget]) <= Self.widest }

  private static func ordered<Item: RawRepresentable & Equatable>(_ saved: [String], _ all: [Item]) -> [Item]
  where Item.RawValue == String {
    var result: [Item] = []
    for item in saved.compactMap(Item.init(rawValue:)) + all where !result.contains(item) { result.append(item) }
    return result
  }

  var nookSize: CGSize { CGSize(width: min(max(span(shownWidgets), 420), Self.widest), height: 146) }

  /// Puts `item` where `target` is.
  static func move(_ item: String, onto target: String, in list: inout [String]) {
    guard item != target, let from = list.firstIndex(of: item), let to = list.firstIndex(of: target) else { return }
    list.remove(at: from)
    list.insert(item, at: to)
  }
}

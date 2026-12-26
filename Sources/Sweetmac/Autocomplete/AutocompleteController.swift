import AppKit
import Combine
import Dictation

/// What a key press means to a suggestion.
enum CompletionKey: Equatable {
  case tab, rightArrow, escape, delete
  case text(String)
  /// Moves the caret or runs a command.
  case other

  init(code: Int, flags: CGEventFlags, characters: String) {
    if !flags.isDisjoint(with: [.maskCommand, .maskControl]) { self = .other; return }
    let modified = !flags.isDisjoint(with: [.maskShift, .maskAlternate])
    switch code {
    case 48: self = modified ? .other : .tab
    case 124: self = modified ? .other : .rightArrow
    case 53: self = .escape
    case 51: self = .delete
    default:
      let printable = !characters.isEmpty && characters.unicodeScalars.allSatisfy {
        !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
      }
      self = printable ? .text(characters) : .other
    }
  }

  /// True when the key is used up and the app should not see it.
  @MainActor func apply(to engine: CompletionEngine, tabTakesWord: Bool) -> Bool {
    switch self {
    case .tab: if engine.accept(word: tabTakesWord) { return true }
    case .rightArrow: if engine.accept(word: !tabTakesWord) { return true }
    case .escape: if engine.dismiss() { return true }
    case .delete: engine.edited(); return false
    case .text(let characters): engine.typed(characters); return false
    case .other: break
    }
    engine.reset()
    return false
  }
}

/// Autocomplete in other apps. Off, it holds nothing: no key tap, no model and no panel.
@MainActor final class AutocompleteController: ObservableObject {
  static let shared = AutocompleteController()
  private let defaults: UserDefaults

  @Published var tabTakesWord: Bool { didSet { defaults.set(tabTakesWord, forKey: "autocompleteTabTakesWord") } }
  @Published var excluded: [String] { didSet { defaults.set(excluded, forKey: "autocompleteExcluded"); engine?.reset() } }
  @Published var paused = false { didSet { apply() } }

  private var enabled = false
  private var observer: AnyCancellable?
  private var watching: Set<AnyCancellable> = []
  private var engine: CompletionEngine?
  private var tap: CFMachPort?
  private var tapSource: CFRunLoopSource?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    tabTakesWord = defaults.bool(forKey: "autocompleteTabTakesWord")
    excluded = defaults.stringArray(forKey: "autocompleteExcluded") ?? CompletionText.excludedByDefault
  }

  func allows(_ bundleID: String?) -> Bool { bundleID.map { !excluded.contains($0) } ?? false }

  func exclude(_ bundleID: String) {
    if !excluded.contains(bundleID) { excluded.append(bundleID) }
  }

  func observe() {
    observer = UtilityStore.shared.$installations.map { $0["autocomplete"] == InstallationState.enabled.rawValue }
      .removeDuplicates().sink { [weak self] on in
        MainActor.assumeIsolated {
          self?.enabled = on
          self?.apply()
        }
      }
  }

  /// An engine for the text in front, or for the try-it field.
  func makeEngine(source: CompletionSource, display: CompletionDisplay, type: @escaping (String) -> Void) -> CompletionEngine? {
    guard #available(macOS 26.0, *) else { return nil }
    let model = SystemCompletionModel()
    Task { await model.prewarm() }
    let engine = CompletionEngine(model: model, source: source, display: display, type: type)
    engine.isWord = { NSSpellChecker.shared.checkSpelling(of: $0, startingAt: 0).location == NSNotFound }
    return engine
  }

  private func apply() {
    watching = []
    guard enabled, !paused else { return stop() }
    // Also the moment to notice that Accessibility has been allowed, or taken back.
    let workspace = NSWorkspace.shared.notificationCenter
    workspace.publisher(for: NSWorkspace.didActivateApplicationNotification)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.start() } }
      .store(in: &watching)
    NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.start() } }
      .store(in: &watching)
    start()
  }

  func start() {
    engine?.reset()
    guard enabled, !paused, AXIsProcessTrusted() else { return stop() }
    if engine == nil {
      var typing: Task<Void, Never>?
      engine = makeEngine(source: AccessibilityCompletionSource(), display: GhostPanel()) { text in
        // One after another, so a quick second accept cannot overtake the first.
        let earlier = typing
        typing = Task {
          await earlier?.value
          await SystemTextInserter.type(text)
        }
      }
      engine?.allowed = { [weak self] in self?.allows($0) ?? false }
    }
    guard engine != nil, tap == nil else { return }
    let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
    let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
    guard let tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
      callback: { _, type, event, info in
        guard let info, event.getIntegerValueField(.eventSourceUserData) != SyntheticEvent.marker else {
          return Unmanaged.passUnretained(event)
        }
        let owner = Unmanaged<AutocompleteController>.fromOpaque(info).takeUnretainedValue()
        // The tap's source is on the main run loop.
        let swallow = MainActor.assumeIsolated { owner.receive(type, event) }
        return swallow ? nil : Unmanaged.passUnretained(event)
      },
      userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return }
    self.tap = tap
    tapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
  }

  private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
      engine?.reset()
      return false
    }
    guard let engine else { return false }
    // Keys meant for Sweetmac's own windows and panels are not another app's text.
    guard type == .keyDown, NSApp.keyWindow == nil,
          allows(NSWorkspace.shared.frontmostApplication?.bundleIdentifier) else {
      engine.reset()
      return false
    }
    var length = 0
    var units = [UniChar](repeating: 0, count: 8)
    event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
    let key = CompletionKey(
      code: Int(event.getIntegerValueField(.keyboardEventKeycode)), flags: event.flags,
      characters: String(utf16CodeUnits: units, count: length))
    return key.apply(to: engine, tabTakesWord: tabTakesWord)
  }

  private func stop() {
    engine?.reset()
    engine = nil
    if let tap {
      CGEvent.tapEnable(tap: tap, enable: false)
      if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
      CFMachPortInvalidate(tap)
    }
    tap = nil
    tapSource = nil
  }
}

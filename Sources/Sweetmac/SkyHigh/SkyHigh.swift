import Combine
import SwiftUI

/// The app being asked about.
struct SkyTarget {
  var app: NSRunningApplication?
  var name: String
  var bundle: String?
  var icon: NSImage?

  init(name: String, bundle: String? = nil, icon: NSImage? = nil) {
    self.name = name
    self.bundle = bundle
    self.icon = icon
  }

  init(_ app: NSRunningApplication) {
    self.init(name: app.localizedName ?? "this app", bundle: app.bundleIdentifier, icon: app.icon)
    self.app = app
  }
}

/// A question and what came back. Kept only while the panel is open.
struct SkyTurn: Identifiable {
  enum State: Equatable { case looking, thinking, busy, answering, done, stopped, failed(SkyProblem) }
  let id = UUID()
  let question: String
  var answer = ""
  /// What was read for it.
  var looked = ""
  var state = State.looking

  var isRunning: Bool { [.looking, .thinking, .busy, .answering].contains(state) }
}

/// Apps that are never read until you take them off the list.
enum SkyBlocked {
  static let standard = [
    "com.apple.Passwords": "Passwords", "com.apple.keychainaccess": "Keychain Access",
    "com.1password.1password": "1Password", "com.agilebits.onepassword7": "1Password 7",
    "com.bitwarden.desktop": "Bitwarden", "com.dashlane.dashlanephonefinal": "Dashlane",
    "com.lastpass.LastPass": "LastPass", "com.lastpass.lastpassmacdesktop": "LastPass",
    "org.keepassxc.keepassxc": "KeePassXC", "in.sinew.Enpass-Desktop": "Enpass", "in.sinew.Enpass-Desktop.App": "Enpass",
    "com.markmcguill.strongbox.mac": "Strongbox", "com.hicknhacksoftware.MacPass": "MacPass",
    "me.proton.pass.electron": "Proton Pass", "com.nordsec.nordpass": "NordPass",
    "com.keepersecurity.passwordmanager": "Keeper", "com.sibersystems.RoboFormMac": "RoboForm",
  ]

  static func contains(_ bundle: String?, in list: [String]) -> Bool {
    guard let bundle else { return false }
    return list.contains { $0.caseInsensitiveCompare(bundle) == .orderedSame }
  }
}

/// Answers questions about the window in front. It reads the window when a question is sent, never
/// before, and can only look: Claude Code runs without any tools.
@MainActor final class SkyHigh: ObservableObject {
  static let shared = SkyHigh(speaker: SkySynth(), stage: SkyStage(), ears: SkyEars())

  @Published var model: SkyModel {
    didSet {
      defaults.set(model.rawValue, forKey: "skyHighModel")
      if model != oldValue { restart() }
    }
  }
  @Published var sendsPicture: Bool { didSet { defaults.set(sendsPicture, forKey: "skyHighPicture") } }
  /// Bundle identifiers.
  @Published private(set) var blocked: [String] { didSet { defaults.set(blocked, forKey: "skyHighBlocked") } }
  /// You have agreed that a window goes to Anthropic when you ask about it.
  @Published var consented: Bool {
    didSet {
      defaults.set(consented, forKey: "skyHighConsent")
      if !consented { restart() }
    }
  }

  @Published var speaksAnswers: Bool {
    didSet {
      defaults.set(speaksAnswers, forKey: "skyHighSpeaks")
      if !speaksAnswers { hushVoice() }
    }
  }
  /// Empty for the automatic choice.
  @Published var voice: String { didSet { defaults.set(voice, forKey: "skyHighVoice") } }
  @Published var speed: Double { didSet { defaults.set(speed, forKey: "skyHighSpeed") } }
  @Published var draws: Bool {
    didSet {
      defaults.set(draws, forKey: "skyHighDraws")
      if !draws { stage?.clear() }
    }
  }
  @Published var showsCharacter: Bool { didSet { defaults.set(showsCharacter, forKey: "skyHighCharacter") } }
  @Published var holdsToTalk: Bool { didSet { defaults.set(holdsToTalk, forKey: "skyHighHold") } }
  @Published private(set) var speaking = false { didSet { activity() } }
  @Published private(set) var listening = false { didSet { activity() } }
  /// Why a question couldn't be heard.
  @Published var deaf: String?
  @Published var draft = ""
  @Published var turns: [SkyTurn] = [] { didSet { activity() } }
  @Published var target: SkyTarget?
  /// Something wrong before a question was asked.
  @Published var problem: SkyProblem?
  @Published var missing: [Permission] = []

  let shortcut: GlobalShortcut
  private let defaults: UserDefaults
  /// The command and its arguments, or nil when Claude Code isn't installed.
  private let agent: (SkyModel) -> (path: String, arguments: [String])?
  private let look: (SkyTarget, Bool) async -> SkyScreen
  private(set) var session: SkySession?
  private var work: Task<Void, Never>?
  private var panel: SkyPanel?
  private var observation: AnyCancellable?
  private let speaker: (any SkySpeaker)?
  private let stage: (any SkyStaging)?
  private let ears: (any SkyHearing)?
  private var parser = SkyMarkParser()
  private var sentences = SkySentences()
  /// Sentences handed to the voice and not yet over, with what to draw as each starts.
  private var saying: [Int: [SkyMark]] = [:]
  private var said = 0
  private(set) var hold = SkyHold()
  private var holding: Task<Void, Never>?
  private var hearing: Task<Void, Never>?
  private var escapes: Any?

  init(
    defaults: UserDefaults = .standard,
    agent: @escaping (SkyModel) -> (path: String, arguments: [String])? = { model in
      Harness.claude.path.map { ($0, SkyAgent.arguments(model: model)) }
    },
    look: @escaping (SkyTarget, Bool) async -> SkyScreen = { target, picture in
      guard let app = target.app else { return SkyScreen(app: target.name) }
      return await SkyLook.read(app, picture: picture)
    },
    speaker: (any SkySpeaker)? = nil, stage: (any SkyStaging)? = nil, ears: (any SkyHearing)? = nil
  ) {
    self.speaker = speaker
    self.stage = stage
    self.ears = ears
    speaksAnswers = defaults.object(forKey: "skyHighSpeaks") as? Bool ?? true
    voice = defaults.string(forKey: "skyHighVoice") ?? ""
    speed = defaults.object(forKey: "skyHighSpeed") as? Double ?? 1
    draws = defaults.object(forKey: "skyHighDraws") as? Bool ?? true
    showsCharacter = defaults.object(forKey: "skyHighCharacter") as? Bool ?? true
    holdsToTalk = defaults.object(forKey: "skyHighHold") as? Bool ?? true
    self.defaults = defaults
    self.agent = agent
    self.look = look
    shortcut = .skyHigh
    model = SkyModel(rawValue: defaults.string(forKey: "skyHighModel") ?? "") ?? .opus
    sendsPicture = defaults.object(forKey: "skyHighPicture") as? Bool ?? true
    blocked = defaults.stringArray(forKey: "skyHighBlocked") ?? SkyBlocked.standard.keys.sorted()
    consented = defaults.bool(forKey: "skyHighConsent")
    speaker?.started = { [weak self] id in
      guard let self, let marks = self.saying[id] else { return }
      self.draw(marks)
      self.saying[id] = []
    }
    speaker?.ended = { [weak self] id in
      guard let self else { return }
      self.saying[id] = nil
      self.speaking = !self.saying.isEmpty
    }
  }

  func observe() {
    SkyRelease.watch()
    observation = UtilityStore.shared.$installations
      .map { $0["skyhigh"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] on in MainActor.assumeIsolated { self?.setEnabled(on) } }
  }

  private func setEnabled(_ on: Bool) {
    shortcut.setEnabled(on)
    if !on { close() }
  }

  func terminate() {
    hushVoice()
    stopListening()
    work?.cancel()
    session?.end(now: true)
    session = nil
  }

  // MARK: Blocked apps

  var isBlocked: Bool { SkyBlocked.contains(target?.bundle, in: blocked) }

  func block(_ bundle: String) {
    if !SkyBlocked.contains(bundle, in: blocked) { blocked.append(bundle) }
  }

  func unblock(_ bundle: String) { blocked.removeAll { $0 == bundle } }

  // MARK: Panel

  /// The shortcut went down. A tap opens or closes the panel; holding it asks by voice.
  func pressed() {
    guard holdsToTalk, ears != nil else { return toggle() }
    guard hold.press(open: panel?.isKey == true) == .open else { return }
    if panel?.isKey != true { open() }
    holding = Task {
      try? await Task.sleep(for: .seconds(SkyHold.delay))
      if !Task.isCancelled, hold.held() == .listen { listen() }
    }
  }

  /// As `pressed`, without opening the panel.
  func holdForTest() -> Bool {
    _ = hold.press(open: false)
    return hold.held() == .listen
  }

  func released() {
    holding?.cancel()
    switch hold.release() {
    case .close: close()
    case .send: send()
    default: break
    }
  }

  func listen() {
    deaf = nil
    guard let ears, consented, !isBlocked, target != nil else { return hold.cancel() }
    // Talking over an answer stops it. Not `hush`, which would forget that the keys are held.
    stop()
    if let reason = ears.refusal() {
      hold.cancel()
      return deaf = reason
    }
    do {
      try ears.start()
      listening = true
      watchEscape()
      // A release that never arrives must not leave the microphone on.
      holding = Task {
        try? await Task.sleep(for: .seconds(60))
        if !Task.isCancelled { released() }
      }
    } catch {
      hold.cancel()
      deaf = error.localizedDescription
    }
  }

  private func send() {
    guard listening, let ears else { return }
    hearing = Task {
      do {
        let question = try await ears.finish()
        guard !Task.isCancelled else { return }
        listening = false
        if question.isEmpty { return deaf = "I didn’t hear a question." }
        draft = question
        ask()
      } catch {
        listening = false
        deaf = error.localizedDescription
      }
    }
  }

  private func stopListening() {
    holding?.cancel()
    hearing?.cancel()
    hold.cancel()
    ears?.cancel()
    if listening { listening = false }
  }

  /// The shortcut opens the panel, comes back to it from another app, or closes it.
  func toggle() { if panel?.isKey == true { close() } else { open() } }

  func open() {
    aim(SkyLook.front().map(SkyTarget.init))
    if panel == nil { panel = SkyPanel(self) }
    panel?.show()
  }

  func aim(_ target: SkyTarget?) {
    if !isRunning { self.target = target }
    problem = nil
    checkPermissions()
    // Started ahead of the question, so the answer comes sooner. It is told nothing yet.
    if consented, !isBlocked, session == nil { start() }
  }

  func checkPermissions() {
    let reads = Permission.accessibility.status == .allowed, sees = Permission.screen.status == .allowed
    missing = (reads ? [] : [.accessibility]) + (sees || (reads && !sendsPicture) ? [] : [.screen])
  }

  func close() {
    stop()
    stage?.clear()
    unwatchEscape()
    deaf = nil
    session?.end()
    session = nil
    panel?.close()
    panel = nil
    turns = []
    draft = ""
    problem = nil
  }

  /// Escape stops an answer, its voice and its drawings, and closes the panel when there are none.
  func escape() { if isRunning || speaking || listening { hush() } else { close() } }

  /// Everything an answer is doing stops at once.
  func hush() {
    stopListening()
    stop()
  }

  private func hushVoice() {
    speaker?.stop()
    saying = [:]
    if speaking { speaking = false }
  }

  // MARK: Asking

  var isRunning: Bool { turns.last?.isRunning == true }
  var canAsk: Bool {
    consented && !isBlocked && !isRunning && target != nil
      && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  func ask() {
    guard canAsk, let target else { return }
    hushVoice()
    stage?.clear()
    parser = SkyMarkParser()
    sentences = SkySentences()
    deaf = nil
    problem = nil
    if session == nil {
      // Claude can't remember what an earlier process was told.
      turns = []
      start()
    }
    // What was typed stays when Claude Code can't start.
    guard let session else { return }
    turns.append(SkyTurn(question: draft.trimmingCharacters(in: .whitespacesAndNewlines)))
    draft = ""
    let turn = turns[turns.count - 1]
    work = Task {
      // The window isn't even read until Claude Code has shown that it has no tools.
      while session.state != .idle {
        guard session.state != .ended, !Task.isCancelled else { return }
        try? await Task.sleep(for: .milliseconds(20))
      }
      guard !Task.isCancelled else { return }
      let screen = await look(target, sendsPicture)
      guard !Task.isCancelled, turns.last?.id == turn.id, session.state == .idle else { return }
      checkPermissions()
      // Drawings are placed on the picture, so without one there is nowhere to put them.
      stage?.aim(screen.picture == nil ? nil : screen.place)
      watchEscape()
      update { $0.looked = screen.looked; $0.state = .thinking }
      session.ask(SkyPrompt.message(SkyPrompt.text(turn.question, screen: screen), picture: screen.picture))
    }
  }

  func stop() {
    hushVoice()
    stage?.clear()
    work?.cancel()
    session?.stop()
    if isRunning { update { $0.state = .stopped } }
  }

  private func restart() {
    stop()
    session?.end()
    session = nil
  }

  private func update(_ change: (inout SkyTurn) -> Void) {
    if !turns.isEmpty { change(&turns[turns.count - 1]) }
  }

  // MARK: The answer

  /// Takes the markers out of what arrived, shows the words, and hands them on to be said and drawn.
  private func take(_ pieces: [SkyPiece]) {
    for piece in pieces {
      if case .text(let text) = piece {
        // Markers on their own lines must not leave gaps.
        update { $0.answer += $0.answer.isEmpty ? String(text.drop(while: \.isWhitespace)) : text }
      }
      say(sentences.add(piece))
    }
  }

  private func say(_ found: [SkySentences.Sentence]) {
    for sentence in found {
      if let speaker, speaksAnswers, !sentence.text.isEmpty {
        said += 1
        saying[said] = sentence.marks
        speaking = true
        speaker.say(sentence.text, id: said, voice: voice, speed: speed)
      } else if sentence.text.isEmpty, let last = saying.keys.max() {
        saying[last, default: []] += sentence.marks
      } else {
        draw(sentence.marks)
      }
    }
  }

  private func draw(_ marks: [SkyMark]) {
    guard !marks.isEmpty else { return }
    stage?.show(marks, drawing: draws, character: showsCharacter)
  }

  private func activity() {
    // The character shows that something is happening, even before anything is drawn.
    stage?.show([], drawing: draws, character: showsCharacter)
    stage?.update(SkyActivity(listening: listening, asking: isRunning, speaking: speaking))
  }

  /// Escape reaches Sweetmac even while you are in the app being asked about. It is only watched, not taken.
  private func watchEscape() {
    guard escapes == nil, stage != nil else { return }
    escapes = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard event.keyCode == 53 else { return }
      MainActor.assumeIsolated {
        self?.hush()
        self?.stage?.clear()
      }
    }
  }

  private func unwatchEscape() {
    escapes.map(NSEvent.removeMonitor)
    escapes = nil
  }

  private func start() {
    guard let agent = agent(model) else { return problem = .notInstalled }
    do {
      session = try SkySession(path: agent.path, arguments: agent.arguments) { [weak self] in self?.receive($0) }
    } catch { problem = .other(error.localizedDescription) }
  }

  private func receive(_ event: SkyAgent.Event) {
    if case .failed(let reason) = event {
      work?.cancel()
      session?.end()
      session = nil
      hushVoice()
      guard isRunning else { return problem = reason }
      update { $0.state = .failed(reason) }
      // Back in the field, so Return asks again.
      if draft.isEmpty { draft = turns.last?.question ?? "" }
      return
    }
    guard isRunning else { return }
    switch event {
    // Also what comes when a broken answer is started over.
    case .began:
      if turns.last?.answer.isEmpty == false {
        hushVoice()
        stage?.clear()
      }
      parser = SkyMarkParser()
      sentences = SkySentences()
      update { $0.answer = "" }
    case .text(let text):
      update { $0.state = .answering }
      take(parser.add(text))
    case .retrying: update { $0.state = .busy }
    case .finished(let text):
      if turns.last?.answer.isEmpty == true {
        parser = SkyMarkParser()
        sentences = SkySentences()
        take(parser.add(text))
      }
      take(parser.finish())
      say(sentences.finish())
      update {
        $0.answer = $0.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        $0.state = $0.answer.isEmpty ? .failed(.other("")) : .done
      }
    default: break
    }
  }
}

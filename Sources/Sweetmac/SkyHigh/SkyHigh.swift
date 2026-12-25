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
  static let shared = SkyHigh()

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

  @Published var draft = ""
  @Published var turns: [SkyTurn] = []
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

  init(
    defaults: UserDefaults = .standard,
    agent: @escaping (SkyModel) -> (path: String, arguments: [String])? = { model in
      Harness.claude.path.map { ($0, SkyAgent.arguments(model: model)) }
    },
    look: @escaping (SkyTarget, Bool) async -> SkyScreen = { target, picture in
      guard let app = target.app else { return SkyScreen(app: target.name) }
      return await SkyLook.read(app, picture: picture)
    }
  ) {
    self.defaults = defaults
    self.agent = agent
    self.look = look
    shortcut = .skyHigh
    model = SkyModel(rawValue: defaults.string(forKey: "skyHighModel") ?? "") ?? .opus
    sendsPicture = defaults.object(forKey: "skyHighPicture") as? Bool ?? true
    blocked = defaults.stringArray(forKey: "skyHighBlocked") ?? SkyBlocked.standard.keys.sorted()
    consented = defaults.bool(forKey: "skyHighConsent")
  }

  func observe() {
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
    session?.end()
    session = nil
    panel?.close()
    panel = nil
    turns = []
    draft = ""
    problem = nil
  }

  /// Escape stops an answer, and closes the panel when there is none. Twice always does both.
  func escape() { if isRunning { stop() } else { close() } }

  // MARK: Asking

  var isRunning: Bool { turns.last?.isRunning == true }
  var canAsk: Bool {
    consented && !isBlocked && !isRunning && target != nil
      && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  func ask() {
    guard canAsk, let target else { return }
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
      update { $0.looked = screen.looked; $0.state = .thinking }
      session.ask(SkyPrompt.message(SkyPrompt.text(turn.question, screen: screen), picture: screen.picture))
    }
  }

  func stop() {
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
      guard isRunning else { return problem = reason }
      update { $0.state = .failed(reason) }
      // Back in the field, so Return asks again.
      if draft.isEmpty { draft = turns.last?.question ?? "" }
      return
    }
    guard isRunning else { return }
    switch event {
    // Also what comes when a broken answer is started over.
    case .began: update { $0.answer = "" }
    case .text(let text): update { $0.answer += text; $0.state = .answering }
    case .retrying: update { $0.state = .busy }
    case .finished(let text):
      update {
        if $0.answer.isEmpty { $0.answer = text }
        $0.state = $0.answer.isEmpty ? .failed(.other("")) : .done
      }
    default: break
    }
  }
}

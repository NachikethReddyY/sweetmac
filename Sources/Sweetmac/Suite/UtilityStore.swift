import Combine
import Foundation

enum InstallationState: String, Codable {
  case available, enabled, disabled
}

/// Registration is local. The signed app contains all executable code.
final class UtilityStore: ObservableObject {
  static let shared = UtilityStore()
  private let defaults: UserDefaults
  private static let key = "installedUtilities.v1"
  @Published private(set) var installations: [String: String]

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    // Preserve the two working utilities when migrating from the original suite.
    installations =
      defaults.dictionary(forKey: Self.key) as? [String: String] ?? [
        "clipboard": InstallationState.enabled.rawValue, "care": InstallationState.enabled.rawValue,
      ]
    defaults.set(installations, forKey: Self.key)
  }

  private func identifier(_ tool: SuitePage) -> String? {
    switch tool {
    case .clipboard: return "clipboard"
    case .screenshot: return "screenshot"
    case .notes: return "notes"
    case .converter: return "converter"
    case .dockshelf: return "dockshelf"
    case .glance: return "glance"
    case .hyperkey: return "hyperkey"
    case .reminders: return "reminders"
    case .care: return "care"
    case .orbit: return "orbit"
    case .appring: return "appring"
    case .video: return "video"
    case .float: return "float"
    case .windows: return "windows"
    case .notch: return "notch"
    case .studio: return "studio"
    case .switches: return "switches"
    case .battery: return "battery"
    case .calendar: return "calendar"
    case .cleaning: return "cleaning"
    case .focus: return "focus"
    case .backdrop: return "backdrop"
    case .dictation: return "dictation"
    case .skyhigh: return "skyhigh"
    case .appkeys: return "appkeys"
    case .autocomplete: return "autocomplete"
    case .general, .library, .permissions: return nil
    }
  }

  func state(for tool: SuitePage) -> InstallationState {
    guard let id = identifier(tool), let value = installations[id] else { return .available }
    return InstallationState(rawValue: value) ?? .available
  }

  func isEnabled(_ tool: SuitePage) -> Bool { state(for: tool) == .enabled }
  func isInstalled(_ tool: SuitePage) -> Bool { state(for: tool) != .available }

  func install(_ tool: SuitePage) {
    guard !isInstalled(tool) else { return }
    set(.enabled, for: tool)
  }

  func setEnabled(_ enabled: Bool, for tool: SuitePage) {
    guard isInstalled(tool) else { return }
    set(enabled ? .enabled : .disabled, for: tool)
  }

  func uninstall(_ tool: SuitePage) { set(.available, for: tool) }

  private func set(_ state: InstallationState, for tool: SuitePage) {
    guard let id = identifier(tool), self.state(for: tool) != state else { return }
    installations[id] = state == .available ? nil : state.rawValue
    defaults.set(installations, forKey: Self.key)
  }

  var clipboardEnabled: AnyPublisher<Bool, Never> {
    $installations.map { $0["clipboard"] == InstallationState.enabled.rawValue }
      .removeDuplicates().eraseToAnyPublisher()
  }
}

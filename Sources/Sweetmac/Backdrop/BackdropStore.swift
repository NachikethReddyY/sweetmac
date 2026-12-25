import AppKit
import SwiftUI

/// How strongly the background steps back. All three go from 0 to 1.
struct BackdropLook: Codable, Equatable {
  var blur: Double
  var tint: Double
  var grain: Double

  /// In points, at the window server.
  var radius: Double { blur * 48 }
  var tintOpacity: Double { tint * 0.75 }
  var grainOpacity: Double { grain * 0.22 }
  var frostOpacity: Double { blur > 0 ? 0.35 + 0.65 * blur : 0 }
}

enum BackdropMode: String, CaseIterable, Identifiable {
  case light = "Light"
  case balanced = "Balanced"
  case deep = "Deep"
  var id: Self { self }
  var standard: BackdropLook {
    switch self {
    case .light: BackdropLook(blur: 0.15, tint: 0.1, grain: 0)
    case .balanced: BackdropLook(blur: 0.4, tint: 0.25, grain: 0.15)
    case .deep: BackdropLook(blur: 0.85, tint: 0.55, grain: 0.3)
    }
  }
  var next: Self {
    let all = Self.allCases
    return all[(all.firstIndex(of: self)! + 1) % all.count]
  }
}

enum BackdropTint: String, CaseIterable, Identifiable {
  case shade = "Dim"
  case appearance = "Match appearance"
  case accent = "Accent color"
  case warm = "Warm"
  case cool = "Cool"
  var id: Self { self }
  var color: NSColor {
    switch self {
    case .shade: .black
    case .appearance: .windowBackgroundColor
    case .accent: .controlAccentColor
    case .warm: NSColor(srgbRed: 0.45, green: 0.24, blue: 0.1, alpha: 1)
    case .cool: NSColor(srgbRed: 0.1, green: 0.22, blue: 0.42, alpha: 1)
    }
  }
}

enum BackdropBlur: String, CaseIterable, Identifiable {
  /// A plain blur whose strength can be set. macOS has no public call for this one.
  case soft = "Soft"
  /// The system material, which is public but only comes in one strength.
  case frosted = "Frosted"
  var id: Self { self }
}

enum BackdropScreens: String, CaseIterable, Identifiable {
  case each = "One window on each screen"
  case all = "One window in all"
  var id: Self { self }
}

enum BackdropReveal: String, CaseIterable, Identifiable {
  case fade = "Fade"
  case none = "None"
  var id: Self { self }
}

/// Apps that stay clear together.
struct BackdropGroup: Codable, Equatable, Identifiable {
  var id = UUID()
  var apps: [String]
}

/// Everything about Backdrop that is remembered.
@MainActor final class BackdropStore: ObservableObject {
  private let defaults: UserDefaults
  @Published var mode: BackdropMode { didSet { defaults.set(mode.rawValue, forKey: "backdropMode") } }
  @Published private(set) var looks: [String: BackdropLook] { didSet { save(looks, "backdropLooks") } }
  @Published var tint: BackdropTint { didSet { defaults.set(tint.rawValue, forKey: "backdropTint") } }
  @Published var blur: BackdropBlur { didSet { defaults.set(blur.rawValue, forKey: "backdropBlur") } }
  @Published var muted: Bool { didSet { defaults.set(muted, forKey: "backdropMuted") } }
  @Published var appWide: Bool { didSet { defaults.set(appWide, forKey: "backdropAppWide") } }
  @Published var screens: BackdropScreens { didSet { defaults.set(screens.rawValue, forKey: "backdropScreens") } }
  @Published var blursStrip: Bool { didSet { defaults.set(blursStrip, forKey: "backdropStrip") } }
  @Published var ignored: [String] { didSet { defaults.set(ignored, forKey: "backdropIgnored") } }
  @Published var groups: [BackdropGroup] { didSet { save(groups, "backdropGroups") } }
  @Published var reveal: BackdropReveal { didSet { defaults.set(reveal.rawValue, forKey: "backdropReveal") } }
  @Published var duration: Double { didSet { defaults.set(duration, forKey: "backdropDuration") } }
  @Published var shakes: Bool { didSet { defaults.set(shakes, forKey: "backdropShakes") } }
  @Published var sensitivity: Double { didSet { defaults.set(sensitivity, forKey: "backdropSensitivity") } }
  @Published var escape: Bool { didSet { defaults.set(escape, forKey: "backdropEscape") } }
  /// The two keys can't be the same, or one shake would mean two things.
  @Published var toggleKey: ShakeKey {
    didSet {
      defaults.set(toggleKey.rawValue, forKey: "backdropToggleKey")
      if toggleKey != .none, peekKey == toggleKey { peekKey = .none }
    }
  }
  /// No key means no peeking.
  @Published var peekKey: ShakeKey {
    didSet {
      defaults.set(peekKey.rawValue, forKey: "backdropPeekKey")
      if peekKey != .none, toggleKey == peekKey { toggleKey = .none }
    }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    func value<T: RawRepresentable>(_ key: String, _ standard: T) -> T where T.RawValue == String {
      defaults.string(forKey: key).flatMap(T.init(rawValue:)) ?? standard
    }
    func saved<T: Decodable>(_ key: String, _ standard: T) -> T {
      defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? standard
    }
    mode = value("backdropMode", .balanced)
    looks = saved("backdropLooks", [:])
    tint = value("backdropTint", .shade)
    blur = value("backdropBlur", .soft)
    muted = defaults.bool(forKey: "backdropMuted")
    appWide = defaults.bool(forKey: "backdropAppWide")
    screens = value("backdropScreens", .each)
    blursStrip = defaults.bool(forKey: "backdropStrip")
    ignored = defaults.stringArray(forKey: "backdropIgnored") ?? []
    groups = saved("backdropGroups", [])
    reveal = value("backdropReveal", .fade)
    duration = min(1, max(0.1, defaults.object(forKey: "backdropDuration") as? Double ?? 0.3))
    shakes = defaults.object(forKey: "backdropShakes") as? Bool ?? true
    sensitivity = min(1, max(0, defaults.object(forKey: "backdropSensitivity") as? Double ?? 0.5))
    escape = defaults.object(forKey: "backdropEscape") as? Bool ?? true
    toggleKey = value("backdropToggleKey", .none)
    peekKey = value("backdropPeekKey", .shift)
  }

  private func save(_ value: some Encodable, _ key: String) {
    defaults.set(try? JSONEncoder().encode(value), forKey: key)
  }

  /// Each mode keeps its own sliders.
  var look: BackdropLook {
    get { looks[mode.rawValue] ?? mode.standard }
    set { looks[mode.rawValue] = newValue }
  }
  var isStandard: Bool { look == mode.standard }
  func resetLook() { looks[mode.rawValue] = nil }

  var options: BackdropRules.Options {
    .init(appWide: appWide, groups: groups.map { Set($0.apps) }, ignored: Set(ignored), blursStrip: blursStrip)
  }

  /// Returns whether the app is ignored now.
  @discardableResult func toggleIgnored(_ app: String) -> Bool {
    if ignored.contains(app) {
      ignored.removeAll { $0 == app }
      return false
    }
    ignored.append(app)
    return true
  }

  func add(_ app: String, to group: BackdropGroup.ID) {
    guard let index = groups.firstIndex(where: { $0.id == group }), !groups[index].apps.contains(app) else { return }
    groups[index].apps.append(app)
  }

  /// A group with nobody left in it goes away.
  func remove(_ app: String, from group: BackdropGroup.ID) {
    guard let index = groups.firstIndex(where: { $0.id == group }) else { return }
    groups[index].apps.removeAll { $0 == app }
    if groups[index].apps.isEmpty { groups.remove(at: index) }
  }
}

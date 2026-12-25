import Foundation

/// A physical key that can start dictation.
public enum TriggerInput: Codable, Hashable, Sendable {
    /// fn / 🌐 or a right-hand modifier. Never `.none`.
    case modifier(TriggerKey)
    /// A plain key macOS leaves alone, such as F13.
    case key(keyCode: UInt16)

    public var title: String {
        switch self {
        case .modifier(let key): key.title
        case .key(let code): ShortcutCapture.keyName(for: code) ?? "Key \(code)"
        }
    }

    /// For use inside a sentence.
    public var shortTitle: String {
        if case .modifier(let key) = self { return key.shortTitle }
        return title
    }

    /// F1–F20, Help/Insert, keypad Clear and the ISO § key: keys that type
    /// nothing anyone would miss.
    public var isAllowedPlainKey: Bool {
        guard case .key(let code) = self else { return false }
        return Self.plainKeyCodes.contains(code)
    }

    private static let plainKeyCodes: Set<UInt16> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, // F1–F12
        105, 107, 113, 106, 64, 79, 80, 90, // F13–F20
        114, 71, 10,
    ]

    /// The modifier trigger that a `flagsChanged` event shows going down, or
    /// nil for a release or any other key.
    static func pressedModifier(keyCode: UInt16, flags: UInt64) -> TriggerInput? {
        TriggerKey.allCases
            .first { $0.keyCode == keyCode && $0.isDown(in: flags) }
            .map { .modifier($0) }
    }
}

/// What a dictation key does.
public enum TriggerLayer: Codable, Hashable, Sendable {
    /// Dictate, with the style chosen by the app rules.
    case dictate
    /// Dictate, always with this `DictationStyle`.
    case style(id: String)
    /// The same as Edit Selection by Voice.
    case editSelection

    var styleID: String? {
        if case .style(let id) = self { return id }
        return nil
    }
}

/// One dictation key and its action.
public struct TriggerBinding: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var input: TriggerInput
    public var layer: TriggerLayer
    public var isEnabled: Bool

    public init(id: UUID = UUID(), input: TriggerInput, layer: TriggerLayer = .dictate, isEnabled: Bool = true) {
        self.id = id
        self.input = input
        self.layer = layer
        self.isEnabled = isEnabled
    }

    /// The key a new or older installation starts with. Its identifier is fixed
    /// so that two sets of default settings compare equal.
    static func primary(_ key: TriggerKey) -> TriggerBinding {
        TriggerBinding(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 1)), input: .modifier(key))
    }

    /// fn and plain keys are never part of shortcuts, so pressing one can end
    /// hands-free at once.
    var finishesOnPress: Bool {
        switch input {
        case .modifier(let key): key == .fn
        case .key: true
        }
    }
}

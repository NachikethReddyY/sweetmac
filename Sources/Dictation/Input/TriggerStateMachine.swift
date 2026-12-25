import Foundation

/// Turns presses of the dictation key into recording commands.
///
/// - Hold the key: record; release: insert.
/// - Tap twice: hands-free; tap once more: insert.
/// - Another key while holding means the key was being used as a modifier, so
///   the recording is thrown away.
/// - Escape cancels.
public struct TriggerStateMachine: Equatable, Sendable {
    public enum Input: Equatable, Sendable {
        case keyDown
        case keyUp
        case otherKey
        case escape
        /// The wait for a second tap ran out.
        case tapTimeout
    }

    public enum Command: Equatable, Sendable {
        case start
        case finish
        case cancel
        case handsFree
        /// Call `tapTimeout` after `doubleTapWindow` unless something else happens.
        case awaitSecondTap
    }

    public enum State: Equatable, Sendable {
        case idle
        case holding(since: TimeInterval)
        case waitingForSecondTap(since: TimeInterval)
        /// Hands-free was just turned on and the key is still down.
        case locking(since: TimeInterval)
        case handsFree
        /// The closing tap is down; finishing happens on release so no modifier
        /// is held while pasting.
        case unlocking
    }

    /// A press shorter than this counts as a tap, not a dictation.
    public static let holdThreshold: TimeInterval = 0.4
    public static let doubleTapWindow: TimeInterval = 0.6
    /// Extra wait before `tapTimeout` is sent, so a second tap that is still
    /// queued behind a busy main thread is handled first.
    public static let timeoutGrace: TimeInterval = 0.15

    public private(set) var state: State = .idle
    public var doubleTapEnabled: Bool
    /// Ends hands-free as the key goes down, without waiting for it to come up.
    /// For keys that are not also used in shortcuts while talking.
    public var finishOnPress = false

    public init(doubleTapEnabled: Bool = true) {
        self.doubleTapEnabled = doubleTapEnabled
    }

    public var isActive: Bool { state != .idle }

    public mutating func handle(_ input: Input, at time: TimeInterval) -> [Command] {
        switch (state, input) {
        case (.idle, .keyDown):
            state = .holding(since: time)
            // Recording starts at once so the first word is not lost.
            return [.start]
        case (.holding(let since), .keyUp):
            if time - since >= Self.holdThreshold {
                state = .idle
                return [.finish]
            }
            if doubleTapEnabled {
                state = .waitingForSecondTap(since: time)
                return [.awaitSecondTap]
            }
            state = .idle
            return [.cancel]
        case (.holding, .otherKey):
            state = .idle
            return [.cancel]
        case (.waitingForSecondTap(let since), .keyDown):
            if time - since > Self.doubleTapWindow {
                // Too late for a double tap: this press is an ordinary hold.
                state = .holding(since: time)
                return [.start]
            }
            state = .locking(since: time)
            return [.handsFree]
        case (.waitingForSecondTap, .tapTimeout), (.waitingForSecondTap, .otherKey):
            state = .idle
            return [.cancel]
        case (.locking(let since), .keyUp):
            // A second press that is held was meant as hold-to-talk.
            if time - since >= Self.holdThreshold {
                state = .idle
                return [.finish]
            }
            state = .handsFree
            return []
        case (.handsFree, .keyDown):
            if finishOnPress {
                state = .idle
                return [.finish]
            }
            state = .unlocking
            return []
        case (.unlocking, .keyUp):
            state = .idle
            return [.finish]
        case (.unlocking, .otherKey):
            state = .handsFree
            return []
        case (.idle, .escape):
            return []
        case (_, .escape):
            state = .idle
            return [.cancel]
        default:
            return []
        }
    }

    /// Forgets the key state, when recording ended some other way.
    public mutating func reset() {
        state = .idle
    }

    /// Recording was started in hands-free mode by a shortcut or a button.
    public mutating func enterHandsFree() {
        state = .handsFree
    }
}

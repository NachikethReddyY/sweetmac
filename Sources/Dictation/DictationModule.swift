import AppKit
import Observation
import SwiftUI

/// The dictation pages shown at the top of the utility.
enum DictationSection: String, CaseIterable {
    case overview, history, dictionary, styles, cleanup, settings
    var title: String { rawValue.capitalized }
}

/// What the pages need from the app around them.
@MainActor
@Observable
final class DictationPageModel {
    var section = DictationSection.overview
    @ObservationIgnored var read: () -> Bool = { false }
    @ObservationIgnored var write: (Bool) -> Void = { _ in }

    var isOn: Binding<Bool> { Binding(get: { self.read() }, set: { self.write($0) }) }
}

/// The commands that have a global shortcut. The dictation key itself is chosen in Settings.
public enum DictationCommand: CaseIterable, Identifiable, Sendable {
    case edit, pasteLast, nextMicrophone

    public var id: Self { self }

    public var title: String {
        switch self {
        case .edit: "Edit Selection by Voice"
        case .pasteLast: "Paste Last Dictation"
        case .nextMicrophone: "Next Microphone"
        }
    }

    /// Held with ⌃⌥⇧, which keeps clear of the window snapping shortcuts.
    public var letter: String {
        switch self {
        case .edit: "E"
        case .pasteLast: "Z"
        case .nextMicrophone: "M"
        }
    }

    var keys: String { "⌃⌥⇧\(letter)" }
}

/// Voice dictation as the app sees it: switch it on or off, show its pages, run its commands.
@MainActor
public final class Dictation {
    public static let shared = Dictation()

    private lazy var controller = DictationController(settings: DictationSettingsStore(), services: .system())
    private let pages = DictationPageModel()
    private var running = false

    /// Menu items the app adds for a dictation's text, such as sending it to a note.
    public var textMenu: ((String) -> AnyView)?

    private init() {}

    /// Past dictations that contain the text, newest first. Empty while dictation is off.
    public func find(_ text: String, limit: Int) async -> [DictationEntry] {
        guard running, let history = controller.history else { return [] }
        return await Task.detached(priority: .userInitiated) {
            (try? history.entries(matching: text, limit: limit)) ?? []
        }.value
    }

    /// Codes of the keys that start dictation. Empty while dictation is off.
    public var heldKeys: [UInt16] {
        guard running else { return [] }
        return controller.settings.value.enabledTriggers.compactMap {
            switch $0.input {
            case .modifier(let key): key.keyCode
            case .key(let code): code
            }
        }
    }

    public func setRunning(_ on: Bool) {
        guard on != running else { return }
        running = on
        if on {
            UltraMacImport.runOnce()
            controller.settings.reload()
            controller.start()
        } else {
            controller.stop()
        }
    }

    public func run(_ command: DictationCommand) {
        guard running else { return }
        switch command {
        case .edit: controller.toggleEdit()
        case .pasteLast: controller.pasteLast()
        case .nextMicrophone: controller.nextMicrophone()
        }
    }

    /// Before the app quits: restore volume and free the models.
    public func shutdown() {
        if running { controller.shutdown() }
    }

    public func page(isOn: @escaping () -> Bool, setOn: @escaping (Bool) -> Void) -> AnyView {
        pages.read = isOn
        pages.write = setOn
        return AnyView(DictationFeatureView(model: pages, controller: controller))
    }
}

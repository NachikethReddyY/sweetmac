import AppKit
import AVFoundation
import FoundationModels
import ScreenCaptureKit
import SwiftUI

/// Spacing and corner steps the dictation pages are drawn with.
enum Look {
    enum Radius {
        static let row: CGFloat = 6
        static let tile: CGFloat = 10
        static let panel: CGFloat = 20
    }

    enum Space {
        static let tight: CGFloat = 4
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 16
    }
}

/// The alert shown before something is erased. Escape cancels.
@MainActor
enum Confirm {
    static func destructive(_ title: String, _ message: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let confirm = alert.addButton(withTitle: action)
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Screen Recording, used only to read names off the front window.
@MainActor
enum ScreenCapturer {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    static func requestPermission() { CGRequestScreenCaptureAccess() }

    static func captureWindow(id: UInt32) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let window = content.windows.first(where: { $0.windowID == id }) else {
            throw DictationError("That window is no longer available.")
        }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * 2)
        configuration.height = Int(window.frame.height * 2)
        configuration.showsCursor = false
        return try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
    }
}

/// Whether Apple's on-device language model can be used on this Mac.
public enum LocalModelStatus: Equatable, Sendable {
    case available, notEnabled, notEligible, notReady, unsupportedSystem

    public static var current: LocalModelStatus {
        guard #available(macOS 26.0, *) else { return .unsupportedSystem }
        switch SystemLanguageModel.default.availability {
        case .available: return .available
        case .unavailable(.deviceNotEligible): return .notEligible
        case .unavailable(.appleIntelligenceNotEnabled): return .notEnabled
        case .unavailable: return .notReady
        }
    }
}

enum PermissionKind {
    case microphone, accessibility

    var requestTitle: String { "Allow…" }

    @MainActor
    func request() {
        switch self {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                Task { _ = await AVCaptureDevice.requestAccess(for: .audio) }
                return
            }
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        let pane = self == .microphone ? "Privacy_Microphone" : "Privacy_Accessibility"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Markers clipboard managers, Sweetmac's included, use to leave a write alone.
enum ClipboardMarks {
    static let transient = "org.nspasteboard.TransientType"
    static let ownWrite = "com.nachikethreddyy.sweetmac.dictation"
}

struct FeatureIcon: View {
    let symbol: String
    let tint: Color
    let side: CGFloat

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: side * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: side * 0.22, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Names for the keys a dictation key can be, by Carbon virtual key code.
enum ShortcutCapture {
    static func keyName(for keyCode: UInt16) -> String? { keyNames[keyCode] }

    private static let keyNames: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
        27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
        37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".",
        36: "↩", 48: "⇥", 49: "Space", 50: "`", 51: "⌫",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11", 109: "F10",
        111: "F12", 118: "F4", 120: "F2", 122: "F1",
        115: "Home", 116: "Page Up", 119: "End", 121: "Page Down",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
        114: "Help", 71: "Clear", 10: "§",
    ]
}

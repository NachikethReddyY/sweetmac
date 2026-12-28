import AppKit
import ApplicationServices
import Carbon

/// An Accessibility element, compared by what it points at.
public struct AXHandle: Equatable, @unchecked Sendable {
    let element: AXUIElement
    init(_ element: AXUIElement) { self.element = element }
    public static func == (a: AXHandle, b: AXHandle) -> Bool { CFEqual(a.element, b.element) }
}

/// Marks key events Sweetmac posts itself, so its own event taps leave them alone.
public enum SyntheticEvent {
    public static let marker: Int64 = 0x554C_5452
}

/// Where dictated text is meant to go.
public struct FocusSnapshot: Equatable, Sendable {
    public var pid: pid_t
    public var bundleID: String?
    public var appName: String?
    public var windowTitle: String?
    public var websiteHost: String?
    /// A password field, or secure keyboard entry is on.
    public var isSecure: Bool
    public var selectedText: String?
    /// The character just before the cursor, when the app reports it.
    public var precedingText: String?
    public var window: AXHandle?
    public var field: AXHandle?
    /// Whether the focused thing takes text; nil when the app does not say.
    public var isEditable: Bool?
    /// Hands-free gestures must not follow focus into another field.
    var requiresSameField = false

    /// Why `now` is no longer the place `self` was taken from, or nil.
    /// A new field alone is allowed (web editors rebuild their nodes), as is a
    /// new title alone (unread counts, spinners). Both together means another
    /// tab or document.
    public func movement(to now: FocusSnapshot) -> String? {
        if requiresSameField && (field == nil || field != now.field || now.isEditable != true) {
            return "The original dictation field is no longer focused."
        }
        if pid != now.pid { return "You switched apps while dictating." }
        if let window, let other = now.window, window != other { return "You switched windows while dictating." }
        if let field, let other = now.field, field != other, windowTitle != now.windowTitle {
            return "You switched tabs or documents while dictating."
        }
        return nil
    }

    public init(
        pid: pid_t, bundleID: String? = nil, appName: String? = nil, windowTitle: String? = nil,
        isSecure: Bool = false, selectedText: String? = nil, precedingText: String? = nil
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.windowTitle = windowTitle
        self.isSecure = isSecure
        self.selectedText = selectedText
        self.precedingText = precedingText
    }
}

public enum InsertionOutcome: Equatable, Sendable {
    case inserted
    /// Not typed; the reason is shown and the text offered for copying.
    case refused(String)
}

@MainActor
public protocol TextInserting: AnyObject {
    func focus() -> FocusSnapshot?
    /// `replacing` is the selection an edit was made from; it must still be selected.
    func insert(_ text: String, expecting target: FocusSnapshot?, replacing: String?, method: InsertionMethod, smartSpacing: Bool, restoreClipboard: Bool) async -> InsertionOutcome
    func copy(_ text: String)
    /// The selected text, read through Accessibility or, failing that, a copy.
    func selection() async -> String?
    /// The whole text of a field seen earlier, or nil if it cannot be read.
    func text(in field: AXHandle) -> String?
    /// `handler` runs when a paste appears not to have changed the field.
    func onUnconfirmedPaste(_ handler: @escaping @MainActor () -> Void)
}

public extension TextInserting {
    func onUnconfirmedPaste(_ handler: @escaping @MainActor () -> Void) {}
}

/// Fits dictated text to what is already around the cursor.
public enum SmartSpacing {
    public static func fit(_ text: String, after preceding: String?, keepCapital: Set<String> = []) -> String {
        guard let preceding, let last = preceding.last, !text.isEmpty else { return text }
        var result = text
        let trimmed = preceding.trimmingCharacters(in: .whitespaces)
        // Mid-sentence: continue in lower case, except for "I", names and acronyms.
        if let previous = trimmed.last, previous.isLowercase || previous == "," {
            let first = String(result.prefix { $0.isLetter || $0 == "'" || $0 == "’" })
            let isI = first == "I" || first.hasPrefix("I'") || first.hasPrefix("I’")
            if let head = first.first, head.isUppercase, !isI,
               !first.dropFirst().contains(where: \.isUppercase), !keepCapital.contains(first),
               Self.commonStarters.contains(first.lowercased()) {
                result = head.lowercased() + result.dropFirst()
            }
        }
        let opensGroup = last.isWhitespace || last.isNewline || "([{\"“‘/@#-_".contains(last)
        let startsWithPunctuation = result.first.map { ",.!?;:)]}".contains($0) } ?? false
        if !opensGroup, !startsWithPunctuation, result.first?.isNewline != true {
            result = " " + result
        }
        return result
    }

    /// Only words that are clearly not names are lowered.
    static let commonStarters: Set<String> = [
        "a", "an", "and", "are", "as", "at", "because", "but", "by", "can", "could", "did", "do", "for", "from",
        "had", "has", "have", "he", "if", "in", "is", "it", "its", "just", "maybe", "my", "no", "not", "of", "on",
        "or", "our", "please", "she", "should", "so", "that", "the", "then", "there", "these", "they", "this",
        "those", "to", "was", "we", "were", "what", "when", "where", "which", "while", "who", "why", "will",
        "with", "would", "yes", "you", "your",
    ]
}

/// Pastes into the frontmost app and puts the clipboard back afterwards.
@MainActor
public final class SystemTextInserter: TextInserting {
    private static let vKey: CGKeyCode = 9
    private static let cKey: CGKeyCode = 8

    /// Puts the clipboard back after the last paste. Not tied to the dictation
    /// that pasted: cancelling must not restore before the app has read it.
    private var pendingRestore: Task<Void, Never>?

    public init() {}

    public func focus() -> FocusSnapshot? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        var snapshot = FocusSnapshot(
            pid: app.processIdentifier, bundleID: app.bundleIdentifier, appName: app.localizedName,
            isSecure: IsSecureEventInputEnabled()
        )
        // With secure keyboard entry on, nothing in the app is read.
        guard !snapshot.isSecure, AXIsProcessTrusted() else { return snapshot }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.15)
        // Electron apps build their Accessibility tree only when asked.
        _ = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if let window = Self.element(root, kAXFocusedWindowAttribute) {
            snapshot.window = AXHandle(window)
            snapshot.windowTitle = Self.string(window, kAXTitleAttribute)
            if let bundle = app.bundleIdentifier, StyleResolver.browserBundleIDs.contains(bundle),
               let address = Self.string(window, kAXDocumentAttribute),
               let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                snapshot.websiteHost = url.host?.lowercased()
            }
        }
        guard let field = Self.element(root, kAXFocusedUIElementAttribute) else { return snapshot }
        AXUIElementSetMessagingTimeout(field, 0.15)
        snapshot.field = AXHandle(field)
        snapshot.isEditable = Self.takesText(field)
        if Self.string(field, kAXSubroleAttribute) == kAXSecureTextFieldSubrole {
            snapshot.isSecure = true
            return snapshot
        }
        snapshot.selectedText = Self.string(field, kAXSelectedTextAttribute).flatMap { $0.isEmpty ? nil : $0 }
        var rangeValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
           let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(rangeValue as! AXValue, .cfRange, &range), range.location > 0 {
                let length = min(range.location, 200)
                var before = CFRange(location: range.location - length, length: length)
                var result: CFTypeRef?
                if let wanted = AXValueCreate(.cfRange, &before),
                   AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString, wanted, &result) == .success {
                    snapshot.precedingText = result as? String
                }
            }
        }
        return snapshot
    }

    private static func takesText(_ element: AXUIElement) -> Bool? {
        let role = string(element, kAXRoleAttribute) ?? ""
        if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) { return true }
        if ["AXButton", "AXLink", "AXImage", "AXStaticText", "AXList", "AXOutline", "AXTable", "AXRow", "AXCell",
            "AXWebArea", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXSlider", "AXTabGroup"].contains(role) { return false }
        var settable = DarwinBoolean(false)
        var range: CFTypeRef?
        if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue,
           AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success { return true }
        return nil
    }

    private var unconfirmed: (@MainActor () -> Void)?

    public func onUnconfirmedPaste(_ handler: @escaping @MainActor () -> Void) {
        unconfirmed = handler
    }

    private static func element(_ parent: AXUIElement, _ key: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, key as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func string(_ element: AXUIElement, _ key: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value as? String
    }

    public func insert(
        _ text: String, expecting target: FocusSnapshot?, replacing: String?, method: InsertionMethod,
        smartSpacing: Bool, restoreClipboard: Bool
    ) async -> InsertionOutcome {
        // An earlier paste still owns the clipboard until it is put back.
        await pendingRestore?.value
        if Task.isCancelled { return .refused("Dictation was cancelled.") }
        guard AXIsProcessTrusted() else { return .refused("Allow Accessibility so Sweetmac can type for you.") }
        guard let now = focus() else { return .refused("No app is in front.") }
        if now.isSecure { return .refused("A password field is focused.") }
        if now.pid == ProcessInfo.processInfo.processIdentifier { return .refused("Click into another app first.") }
        if let target, let reason = target.movement(to: now) { return .refused(reason) }
        if let replacing, now.selectedText != replacing, now.selectedText != nil || target?.selectedText != nil {
            return .refused("The selection changed while editing.")
        }
        if now.isEditable == false { return .refused("No text field is selected.") }

        let output = smartSpacing ? SmartSpacing.fit(text, after: now.precedingText) : text
        if method.shouldType(windowTitle: now.windowTitle) {
            await Self.type(output)
            return .inserted
        }
        // What the field held, to tell whether the paste arrived.
        let watched = now.isEditable == true ? now.field : nil
        let before = watched.flatMap { self.text(in: $0) }
        let pasteboard = NSPasteboard.general
        let saved = restoreClipboard ? Self.snapshot(pasteboard) : nil
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(output, forType: .string)
        // Keep this passing copy out of clipboard managers, including ours.
        item.setData(Data(), forType: .init(ClipboardMarks.transient))
        item.setData(Data(), forType: .init(ClipboardMarks.ownWrite))
        pasteboard.writeObjects([item])
        let ours = pasteboard.changeCount
        Self.press(Self.vKey)

        pendingRestore = Task { @MainActor [weak self] in
            // Long enough for slow web editors to read the pasteboard.
            try? await Task.sleep(for: .milliseconds(700))
            // Never overwrite something copied in the meantime.
            guard pasteboard.changeCount == ours else { return }
            if let self, let watched, let before, self.text(in: watched) == before {
                // Nothing changed: leave the text on the clipboard.
                pasteboard.clearContents()
                pasteboard.setString(output, forType: .string)
                self.unconfirmed?()
            } else if let saved {
                Self.restore(saved, to: pasteboard)
            }
        }
        return .inserted
    }

    public func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    public func selection() async -> String? {
        await pendingRestore?.value
        guard let start = focus(), !start.isSecure else { return nil }
        if let selected = start.selectedText { return selected }
        guard AXIsProcessTrusted() else { return nil }
        return await Self.copySelection(
            from: .general,
            press: { Self.press(Self.cKey) },
            stillInFront: { self.focus()?.pid == start.pid }
        )
    }

    /// Asks the app to copy, reads what it copied and puts the clipboard back.
    static func copySelection(
        from pasteboard: NSPasteboard, press: () -> Void, stillInFront: () -> Bool
    ) async -> String? {
        let saved = snapshot(pasteboard)
        let before = pasteboard.changeCount
        press()
        // Once the copy is asked for, the clipboard has to be put back, so this
        // wait ignores cancellation: a cancelled sleep would return at once.
        await Task { @MainActor in
            for _ in 0..<20 where pasteboard.changeCount == before {
                try? await Task.sleep(for: .milliseconds(25))
            }
        }.value
        // Several writes, or another app now in front, mean the clipboard is not
        // ours to read or to overwrite.
        let after = pasteboard.changeCount
        guard after != before, after <= before + 2, stillInFront() else { return nil }
        let copied = pasteboard.string(forType: .string)
        restore(saved, to: pasteboard)
        return copied.flatMap { $0.isEmpty ? nil : $0 }
    }

    public func text(in field: AXHandle) -> String? {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return nil }
        AXUIElementSetMessagingTimeout(field.element, 0.15)
        guard Self.string(field.element, kAXSubroleAttribute) != kAXSecureTextFieldSubrole,
              let value = Self.string(field.element, kAXValueAttribute),
              value.utf8.count < 200_000
        else { return nil }
        return value
    }

    private static func snapshot(_ pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    private static func restore(_ saved: [[(NSPasteboard.PasteboardType, Data)]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let items = saved.map { representations in
            let item = NSPasteboardItem()
            for (type, data) in representations { item.setData(data, forType: type) }
            // Putting it back is not a new copy.
            item.setData(Data(), forType: .init(ClipboardMarks.ownWrite))
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }

    /// Types the text as keystrokes, for places that refuse pasted text.
    public static func type(_ text: String) async {
        let source = CGEventSource(stateID: .privateState)
        for (index, character) in text.enumerated() {
            if Task.isCancelled { return }
            // Shift-Return breaks the line without sending a chat message.
            let isBreak = character.isNewline
            let key: CGKeyCode = isBreak ? 36 : character == " " ? 49 : 0
            var units = Array(String(character).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
                event?.flags = isBreak ? .maskShift : []
                if !isBreak { event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units) }
                event?.setIntegerValueField(.eventSourceUserData, value: SyntheticEvent.marker)
                event?.post(tap: .cghidEventTap)
            }
            // A short breath so slow pages keep every character in order.
            if index % 3 == 2 { try? await Task.sleep(for: .milliseconds(4)) }
        }
    }

    /// ⌘ plus a key. A private event source keeps keys the user is still
    /// holding out of the shortcut.
    private static func press(_ key: CGKeyCode) {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = .maskCommand
            event?.setIntegerValueField(.eventSourceUserData, value: SyntheticEvent.marker)
            event?.post(tap: .cghidEventTap)
        }
    }
}

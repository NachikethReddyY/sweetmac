import AppKit

/// How dictated text should read in a particular kind of app.
public struct DictationStyle: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Extra instructions for the cleanup model. Empty means no extra guidance.
    public var instructions: String
    /// When false the text skips the cleanup model and only basic rules apply.
    public var useModel: Bool
    public var lowercase: Bool
    public var dropFinalPeriod: Bool
    /// Joins lines. A newline in a terminal would run the command.
    public var singleLine: Bool
    /// Lets the model change the wording a lot, for custom styles such as
    /// "translate to French". Relaxes the safety check on its output.
    public var allowRewrite: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        instructions: String = "",
        useModel: Bool = true,
        lowercase: Bool = false,
        dropFinalPeriod: Bool = false,
        singleLine: Bool = false,
        allowRewrite: Bool = false
    ) {
        self.id = id
        self.name = name
        self.instructions = instructions
        self.useModel = useModel
        self.lowercase = lowercase
        self.dropFinalPeriod = dropFinalPeriod
        self.singleLine = singleLine
        self.allowRewrite = allowRewrite
    }

    public static let natural = DictationStyle(id: "natural", name: "Natural")
    public static let message = DictationStyle(
        id: "message", name: "Casual message",
        instructions: "This is a relaxed chat message. Keep the speaker's casual wording, slang and contractions.",
        dropFinalPeriod: true
    )
    public static let veryCasual = DictationStyle(
        id: "very-casual", name: "Very casual",
        instructions: "This is a very casual chat message. Keep the wording exactly and use light punctuation.",
        lowercase: true, dropFinalPeriod: true
    )
    public static let email = DictationStyle(
        id: "email", name: "Email",
        instructions: "This is an email. Put a greeting and a sign-off on their own lines, use short paragraphs and professional punctuation."
    )
    public static let formal = DictationStyle(
        id: "formal", name: "Formal",
        instructions: "Write formally and professionally. Use complete sentences and expand contractions."
    )
    public static let code = DictationStyle(
        id: "code", name: "Code and AI prompts",
        instructions: "This is for a developer tool or AI coding assistant. Keep technical terms, file names, commands and identifiers exactly, and write spoken identifiers in code form such as useEffect or snake_case when clearly meant."
    )
    public static let terminal = DictationStyle(
        id: "terminal", name: "Terminal",
        instructions: "This is typed into a terminal or a coding agent. Keep technical terms, file names, flags and commands exactly.",
        dropFinalPeriod: true, singleLine: true
    )
    public static let notes = DictationStyle(
        id: "notes", name: "Notes",
        instructions: "These are notes. When the speaker lists things, use a bulleted or numbered list. Keep it concise."
    )
    public static let verbatim = DictationStyle(id: "verbatim", name: "Verbatim", useModel: false)

    public static let builtIns: [DictationStyle] = [
        natural, message, veryCasual, email, formal, code, terminal, notes, verbatim,
    ]
}

/// Picks a style for an app, or for a website recognised by its window title.
public struct AppRule: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// `match` is the app's bundle identifier.
        case app
        /// `match` is text found in a web browser's window title.
        case website
    }

    public var id: UUID
    public var kind: Kind
    public var match: String
    public var label: String
    public var styleID: String

    public init(id: UUID = UUID(), kind: Kind, match: String, label: String, styleID: String) {
        self.id = id
        self.kind = kind
        self.match = match
        self.label = label
        self.styleID = styleID
    }

    private static func app(_ bundle: String, _ label: String, _ style: DictationStyle) -> AppRule {
        AppRule(kind: .app, match: bundle, label: label, styleID: style.id)
    }

    private static func site(_ title: String, _ style: DictationStyle) -> AppRule {
        AppRule(kind: .website, match: title, label: title, styleID: style.id)
    }

    public static let builtIns: [AppRule] = [
        app("com.tinyspeck.slackmacgap", "Slack", .message),
        app("com.apple.MobileSMS", "Messages", .message),
        app("net.whatsapp.WhatsApp", "WhatsApp", .message),
        app("ru.keepcoder.Telegram", "Telegram", .message),
        app("com.hnc.Discord", "Discord", .message),
        app("com.apple.mail", "Mail", .email),
        app("com.microsoft.Outlook", "Outlook", .email),
        app("com.superhuman.electron", "Superhuman", .email),
        app("com.microsoft.VSCode", "VS Code", .code),
        app("com.todesktop.230313mzl4w4u92", "Cursor", .code),
        app("com.apple.dt.Xcode", "Xcode", .code),
        app("dev.zed.Zed", "Zed", .code),
        app("com.anthropic.claudefordesktop", "Claude", .code),
        app("com.openai.chat", "ChatGPT", .code),
        app("com.apple.Terminal", "Terminal", .terminal),
        app("com.googlecode.iterm2", "iTerm", .terminal),
        app("com.mitchellh.ghostty", "Ghostty", .terminal),
        app("dev.warp.Warp-Stable", "Warp", .terminal),
        app("com.apple.Notes", "Notes", .notes),
        app("notion.id", "Notion", .notes),
        app("md.obsidian", "Obsidian", .notes),
        site("Gmail", .email),
        site("Slack", .message),
        site("WhatsApp", .message),
        site("ChatGPT", .code),
        site("Claude", .code),
        site("Notion", .notes),
    ]
}

public enum StyleResolver {
    /// The well-known browsers, plus whatever else on this Mac opens web links.
    public static let browserBundleIDs: Set<String> = knownBrowsers.union(
        NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!)
            .compactMap { Bundle(url: $0)?.bundleIdentifier }
    )

    private static let knownBrowsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "company.thebrowser.dia",
        "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.Browser", "app.zen-browser.zen",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "com.openai.atlas", "ai.perplexity.comet",
    ]

    /// Website rules win over app rules because they are more specific. They
    /// only apply inside a browser, so a file named "Gmail" elsewhere does not
    /// count.
    public static func style(
        bundleID: String?,
        windowTitle: String?,
        websiteHost: String? = nil,
        settings: DictationSettings
    ) -> DictationStyle {
        func find(_ id: String) -> DictationStyle? { settings.styles.first { $0.id == id } }
        let fallback = find(settings.defaultStyleID) ?? .natural
        guard let bundleID else { return fallback }
        if browserBundleIDs.contains(bundleID) {
            for rule in settings.appRules where rule.kind == .website && !rule.match.isEmpty {
                let ruleHost = URL(string: rule.match.contains("://") ? rule.match : "https://" + rule.match)?.host?.lowercased()
                let matches: Bool
                if let ruleHost, ruleHost.contains(".") {
                    matches = websiteHost.map { $0 == ruleHost || $0.hasSuffix("." + ruleHost) }
                        ?? (windowTitle?.localizedCaseInsensitiveContains(ruleHost) ?? false)
                } else {
                    matches = windowTitle?.localizedCaseInsensitiveContains(rule.match) ?? false
                }
                if matches, let style = find(rule.styleID) { return style }
            }
        }
        for rule in settings.appRules where rule.kind == .app {
            if rule.match.caseInsensitiveCompare(bundleID) == .orderedSame, let style = find(rule.styleID) {
                return style
            }
        }
        return fallback
    }
}

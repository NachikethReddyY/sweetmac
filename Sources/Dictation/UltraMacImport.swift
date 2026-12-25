import Foundation

/// Brings the dictation set up in Ultra Mac along: its settings, dictionary and styles, and the
/// cleanup model already downloaded. Runs once, copies only, and never replaces what is here.
@MainActor enum UltraMacImport {
    static let doneKey = "sweetmac.dictation.importedUltraMac"
    static let suite = "com.funmac.app"
    static let oldKey = "funmac.dictation.settings"

    static func runOnce(
        defaults: UserDefaults = .standard,
        old: UserDefaults? = UserDefaults(suiteName: suite),
        support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    ) {
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)
        if defaults.data(forKey: DictationSettingsStore.key) == nil, let data = old?.data(forKey: oldKey) {
            defaults.set(data, forKey: DictationSettingsStore.key)
        }
        let files = FileManager.default
        let source = support.appendingPathComponent("FunMac/Dictation/Models", isDirectory: true)
        let target = support.appendingPathComponent("Sweetmac/Dictation/Models", isDirectory: true)
        guard files.fileExists(atPath: source.path), !files.fileExists(atPath: target.path) else { return }
        try? files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A clone on APFS, so the model takes no extra space.
        try? files.copyItem(at: source, to: target)
    }
}

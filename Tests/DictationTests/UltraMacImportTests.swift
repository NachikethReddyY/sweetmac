import Foundation
import Testing
@testable import Dictation

@MainActor @Suite struct UltraMacImportTests {
    @Test func bringsSettingsAndTheModelOnceWithoutReplacingAnything() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let models = root.appendingPathComponent("FunMac/Dictation/Models")
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        try Data("model".utf8).write(to: models.appendingPathComponent("s1.gguf"))
        let mine = try #require(UserDefaults(suiteName: "test.mine." + UUID().uuidString))
        let theirs = try #require(UserDefaults(suiteName: "test.theirs." + UUID().uuidString))
        theirs.set(Data("old".utf8), forKey: UltraMacImport.oldKey)

        UltraMacImport.runOnce(defaults: mine, old: theirs, support: root)
        #expect(mine.data(forKey: DictationSettingsStore.key) == Data("old".utf8))
        let copied = root.appendingPathComponent("Sweetmac/Dictation/Models/s1.gguf")
        #expect(FileManager.default.fileExists(atPath: copied.path))
        // The originals are still Ultra Mac's.
        #expect(FileManager.default.fileExists(atPath: models.appendingPathComponent("s1.gguf").path))

        mine.set(Data("new".utf8), forKey: DictationSettingsStore.key)
        theirs.set(Data("older".utf8), forKey: UltraMacImport.oldKey)
        UltraMacImport.runOnce(defaults: mine, old: theirs, support: root)
        #expect(mine.data(forKey: DictationSettingsStore.key) == Data("new".utf8))
    }
}

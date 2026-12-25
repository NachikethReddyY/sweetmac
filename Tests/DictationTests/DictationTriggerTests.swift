import Foundation
import Testing
@testable import Dictation

struct DictationTriggerTests {
    private func decode(_ json: String) throws -> DictationSettings {
        try JSONDecoder().decode(DictationSettings.self, from: Data(json.utf8))
    }

    @Test func anOlderSingleKeyBecomesOneBinding() throws {
        let settings = try decode(#"{"trigger":"rightOption"}"#)
        #expect(settings.triggers.map(\.input) == [.modifier(.rightOption)])
        #expect(settings.triggers.first?.layer == .dictate)
        #expect(settings.triggers.first?.isEnabled == true)
        #expect(!settings.usesFn)
    }

    @Test func anOlderChoiceOfNoKeyStaysEmpty() throws {
        let settings = try decode(#"{"trigger":"none"}"#)
        #expect(settings.triggers.isEmpty)
        #expect(settings.primaryTrigger == nil)
    }

    @Test func noStoredKeyMeansFn() throws {
        let settings = try decode("{}")
        #expect(settings.triggers.map(\.input) == [.modifier(.fn)])
        #expect(settings.usesFn)
        #expect(settings == DictationSettings())
    }

    @Test func bindingsSurviveARoundTrip() throws {
        var settings = DictationSettings()
        settings.triggers = [
            TriggerBinding(input: .modifier(.rightCommand), layer: .editSelection),
            TriggerBinding(input: .key(keyCode: 105), layer: .style(id: "formal"), isEnabled: false),
        ]
        let data = try JSONEncoder().encode(settings)
        let read = try JSONDecoder().decode(DictationSettings.self, from: data)
        #expect(read.triggers == settings.triggers)
        #expect(read.enabledTriggers.map(\.input) == [.modifier(.rightCommand)])
    }

    @Test func removingEveryKeyIsRemembered() throws {
        var settings = DictationSettings()
        settings.triggers = []
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(DictationSettings.self, from: data).triggers.isEmpty)
    }

    @Test func onlySpareKeysCanBePlainTriggers() {
        #expect(TriggerInput.key(keyCode: 105).isAllowedPlainKey)
        #expect(TriggerInput.key(keyCode: 90).isAllowedPlainKey)
        #expect(TriggerInput.key(keyCode: 114).isAllowedPlainKey)
        #expect(!TriggerInput.key(keyCode: 0).isAllowedPlainKey)
        #expect(!TriggerInput.key(keyCode: 49).isAllowedPlainKey)
        #expect(!TriggerInput.modifier(.fn).isAllowedPlainKey)
    }

    @Test func keysHaveNames() {
        #expect(TriggerInput.modifier(.fn).title == "fn / 🌐")
        #expect(TriggerInput.modifier(.fn).shortTitle == "🌐")
        #expect(TriggerInput.key(keyCode: 105).title == "F13")
        #expect(TriggerInput.key(keyCode: 90).title == "F20")
        #expect(TriggerInput.key(keyCode: 200).title == "Key 200")
    }

    @Test func onlyAPressedModifierIsCaptured() {
        #expect(TriggerInput.pressedModifier(keyCode: 63, flags: TriggerKey.fn.flagMask) == .modifier(.fn))
        #expect(TriggerInput.pressedModifier(keyCode: 63, flags: 0) == nil)
        #expect(TriggerInput.pressedModifier(keyCode: 55, flags: 0x0010_0008) == nil)
    }
}

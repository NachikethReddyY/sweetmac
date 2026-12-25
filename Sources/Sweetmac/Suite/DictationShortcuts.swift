import Carbon.HIToolbox
import Combine
import Dictation

/// Switches dictation with its utility and holds its global shortcuts. The key you hold to
/// talk is separate: dictation watches for that itself.
@MainActor final class DictationShortcuts {
  static let shared = DictationShortcuts()
  static let ids: ClosedRange<UInt32> = 60...62

  private var keys: [EventHotKeyRef] = []
  private var enabled = false
  private var observation: AnyCancellable?

  func observe() {
    observation = UtilityStore.shared.$installations
      .map { $0["dictation"] == InstallationState.enabled.rawValue }
      .removeDuplicates()
      .sink { [weak self] on in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.enabled = on
          self.suspend()
          if on { self.resume() }
          Dictation.shared.setRunning(on)
        }
      }
  }

  func suspend() {
    keys.forEach { UnregisterEventHotKey($0) }
    keys = []
  }

  func resume() {
    guard enabled, keys.isEmpty else { return }
    let codes: [DictationCommand: Int] = [.edit: kVK_ANSI_E, .pasteLast: kVK_ANSI_Z, .nextMicrophone: kVK_ANSI_M]
    for (index, command) in DictationCommand.allCases.enumerated() {
      var ref: EventHotKeyRef?
      let id = EventHotKeyID(signature: 0x5357_4D43, id: Self.ids.lowerBound + UInt32(index))
      let flags = UInt32(controlKey | optionKey | shiftKey)
      if RegisterEventHotKey(UInt32(codes[command]!), flags, id, GetApplicationEventTarget(), 0, &ref) == noErr,
        let ref
      {
        keys.append(ref)
      }
    }
  }

  func handle(_ id: UInt32) {
    let commands = DictationCommand.allCases
    let index = Int(id - Self.ids.lowerBound)
    if commands.indices.contains(index) { Dictation.shared.run(commands[index]) }
  }
}

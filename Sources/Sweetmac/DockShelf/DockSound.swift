import AppKit

enum DockSound {
  /// The keyboard's play, next and previous keys, which go to whatever macOS has as playing.
  static func press(_ command: MediaCommand) {
    let key: Int32 = command == .next ? 17 : command == .previous ? 18 : 16
    for down in [true, false] {
      let state: Int32 = down ? 0xA : 0xB
      NSEvent.otherEvent(
        with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(state) << 8), timestamp: 0,
        windowNumber: 0, context: nil, subtype: 8, data1: Int((key << 16) | (state << 8)), data2: -1
      )?.cgEvent?.post(tap: .cghidEventTap)
    }
  }
}

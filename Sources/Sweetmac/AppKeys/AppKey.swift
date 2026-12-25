import Carbon.HIToolbox
import CoreGraphics

/// The key that is held to reach apps.
enum AppKey: String, CaseIterable, Identifiable {
  case rightOption = "Right Option ⌥"
  case rightCommand = "Right Command ⌘"
  case rightControl = "Right Control ⌃"
  case rightShift = "Right Shift ⇧"
  case function = "Fn"
  /// Caps Lock never says when it is let go. Hyper Key turns it into F18, which does.
  case capsLock = "Caps Lock"
  case controlOption = "Left ⌃⌥"
  case controlCommand = "Left ⌃⌘"
  case optionCommand = "Left ⌥⌘"
  var id: Self { self }

  /// The physical keys it uses.
  var codes: [Int64] {
    switch self {
    case .rightOption: [Int64(kVK_RightOption)]
    case .rightCommand: [Int64(kVK_RightCommand)]
    case .rightControl: [Int64(kVK_RightControl)]
    case .rightShift: [Int64(kVK_RightShift)]
    case .function: [Int64(kVK_Function)]
    case .capsLock: [Int64(kVK_CapsLock), HyperMachine.keyCode]
    case .controlOption: [Int64(kVK_Control), Int64(kVK_Option)]
    case .controlCommand: [Int64(kVK_Control), Int64(kVK_Command)]
    case .optionCommand: [Int64(kVK_Option), Int64(kVK_Command)]
    }
  }

  /// The flags apps see while it is held, which don't tell left from right.
  var flags: CGEventFlags {
    switch self {
    case .rightOption: .maskAlternate
    case .rightCommand: .maskCommand
    case .rightControl: .maskControl
    case .rightShift: .maskShift
    case .function: .maskSecondaryFn
    case .capsLock: []
    case .controlOption: [.maskControl, .maskAlternate]
    case .controlCommand: [.maskControl, .maskCommand]
    case .optionCommand: [.maskAlternate, .maskCommand]
    }
  }

  /// The bits set only while these exact keys are down.
  private var device: UInt64 {
    switch self {
    case .rightOption: 0x40
    case .rightCommand: 0x10
    case .rightControl: 0x2000
    case .rightShift: 0x4
    case .function: CGEventFlags.maskSecondaryFn.rawValue
    case .capsLock: 0
    case .controlOption: 0x1 | 0x20
    case .controlCommand: 0x1 | 0x8
    case .optionCommand: 0x20 | 0x8
    }
  }

  var isPair: Bool { [.controlOption, .controlCommand, .optionCommand].contains(self) }
  /// These keys have shortcuts of their own, so one App Keys has no use for goes through at once.
  var passesAtOnce: Bool { isPair || self == .capsLock }

  /// The modifier that, added to it, assigns a letter or takes a window along.
  var other: CGEventFlags {
    switch self {
    case .rightOption, .controlOption: .maskCommand
    case .optionCommand: .maskControl
    default: .maskAlternate
    }
  }
  var otherName: String { other == .maskCommand ? "⌘" : other == .maskControl ? "⌃" : "⌥" }

  func isDown(in flags: CGEventFlags) -> Bool {
    device != 0 && flags.rawValue & device == device
  }

  /// Whether this change is the key going down.
  func begins(code: Int64, flags: CGEventFlags) -> Bool {
    guard codes.contains(code), isDown(in: flags) else { return false }
    let all: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
    return !isPair || flags.intersection(all) == self.flags
  }

  // MARK: Clashes

  enum Clash: Equatable { case dial, dictation, hyper, needsHyper }

  /// What else already uses it. Two features on one key would both act, so App Keys waits.
  func clash(dial: Int64?, dictation: [Int64], hyper: HyperTrigger?) -> Clash? {
    if self == .capsLock {
      if hyper != .capsLock { return .needsHyper }
    } else if let hyper, codes.contains(hyper.code) {
      return .hyper
    }
    if codes.contains(where: dictation.contains) { return .dictation }
    return dial.map(codes.contains) == true ? .dial : nil
  }
}

extension HyperTrigger {
  var code: Int64 {
    switch self {
    case .capsLock: Int64(kVK_CapsLock)
    case .rightCommand: Int64(kVK_RightCommand)
    case .rightOption: Int64(kVK_RightOption)
    case .rightControl: Int64(kVK_RightControl)
    case .rightShift: Int64(kVK_RightShift)
    case .leftControl: Int64(kVK_Control)
    case .leftOption: Int64(kVK_Option)
    case .leftCommand: Int64(kVK_Command)
    case .leftShift: Int64(kVK_Shift)
    }
  }
}

extension WindowTrigger {
  /// The first key nothing else uses.
  static func free(besides taken: Set<Int64>) -> WindowTrigger? { allCases.first { !taken.contains($0.key) } }
}

/// What to do when the letter belongs to the app already in front.
enum AppAgain: String, CaseIterable, Identifiable {
  case window = "Next window, or hide if there’s one"
  case hide = "Hide the app"
  case app = "Next app with that letter"
  var id: Self { self }

  enum Step: Equatable { case hide, window, app(String) }

  /// `group` is every app the letter could mean, in order.
  func step(front: String, windows: Int, group: [String]) -> Step {
    if self == .hide { return .hide }
    if self == .app, group.count > 1 {
      let at = group.firstIndex(of: front) ?? -1
      return .app(group[(at + 1) % group.count])
    }
    return windows > 1 ? .window : .hide
  }
}

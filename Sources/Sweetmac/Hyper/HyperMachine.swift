import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// The physical key that becomes the hyper key.
enum HyperTrigger: String, CaseIterable, Identifiable {
  case capsLock = "Caps Lock"
  case rightCommand = "Right Command"
  case rightOption = "Right Option"
  case rightControl = "Right Control"
  case rightShift = "Right Shift"
  case leftControl = "Left Control"
  case leftOption = "Left Option"
  case leftCommand = "Left Command"
  case leftShift = "Left Shift"
  var id: Self { self }
  /// USB HID keyboard page and usage.
  var usage: UInt64 {
    switch self {
    case .capsLock: 0x7_0000_0039
    case .leftControl: 0x7_0000_00E0
    case .leftShift: 0x7_0000_00E1
    case .leftOption: 0x7_0000_00E2
    case .leftCommand: 0x7_0000_00E3
    case .rightControl: 0x7_0000_00E4
    case .rightShift: 0x7_0000_00E5
    case .rightOption: 0x7_0000_00E6
    case .rightCommand: 0x7_0000_00E7
    }
  }
}

enum HyperModifiers: String, CaseIterable, Identifiable {
  case all = "Hyper ⌃⌥⇧⌘"
  case noShift = "Hyper without Shift ⌃⌥⌘"
  case control = "Control ⌃"
  var id: Self { self }
  var symbols: [String] {
    switch self {
    case .all: ["⌃", "⌥", "⇧", "⌘"]
    case .noShift: ["⌃", "⌥", "⌘"]
    case .control: ["⌃"]
    }
  }
  /// Includes the left-hand device bits, which some apps read instead of the general flags.
  var flags: CGEventFlags {
    let control = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x1)
    let shift = CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x2)
    let command = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x8)
    let option = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20)
    switch self {
    case .all: return [control, shift, command, option]
    case .noShift: return [control, command, option]
    case .control: return control
    }
  }
}

/// What a tap does when no other key was pressed.
enum HyperTap: String, CaseIterable, Identifiable {
  case nothing = "Nothing"
  case capsLock = "Caps Lock"
  case escape = "Escape"
  case tab = "Tab"
  case enter = "Return"
  case delete = "Delete"
  case forwardDelete = "Forward Delete"
  var id: Self { self }
  var keyCode: CGKeyCode? {
    switch self {
    case .nothing, .capsLock: nil
    case .escape: CGKeyCode(kVK_Escape)
    case .tab: CGKeyCode(kVK_Tab)
    case .enter: CGKeyCode(kVK_Return)
    case .delete: CGKeyCode(kVK_Delete)
    case .forwardDelete: CGKeyCode(kVK_ForwardDelete)
    }
  }
}

/// Decides what happens to each event. It has no side effects, so tests can drive it.
struct HyperMachine {
  enum Outcome: Equatable {
    case pass, swallow, tap
    case add(CGEventFlags)
  }

  static let keyCode = Int64(kVK_F18)
  static let quickPress = 0.35
  var modifiers = HyperModifiers.all
  private(set) var held = false
  private var used = false
  private var pressed: TimeInterval = 0

  mutating func release() { held = false }

  /// Another feature took a key pressed with it, so letting go isn't a tap.
  mutating func markUsed() { used = true }

  mutating func handle(_ type: CGEventType, key: Int64, time: TimeInterval) -> Outcome {
    if key == Self.keyCode, type == .keyDown || type == .keyUp {
      if type == .keyDown {
        // Holding the key repeats it.
        if !held {
          held = true
          used = false
          pressed = time
        }
        return .swallow
      }
      let tapped = held && !used && time - pressed < Self.quickPress
      held = false
      return tapped ? .tap : .swallow
    }
    guard held else { return .pass }
    if type != .flagsChanged && type != .keyUp { used = true }
    return .add(modifiers.flags)
  }
}

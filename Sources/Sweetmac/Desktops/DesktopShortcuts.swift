import Carbon.HIToolbox

/// The keys for desktops and tiled windows, all on ⌃⌥. Held only while they can do something,
/// so they stay free for other apps otherwise.
@MainActor final class DesktopShortcuts {
  static let shared = DesktopShortcuts()
  nonisolated static let ids: ClosedRange<UInt32> = 20...59

  private static let numbers = [
    kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6,
  ]

  /// What the settings page lists.
  static let help: [(keys: String, does: String)] = [
    ("⌃⌥1 … ⌃⌥6", "Go to a desktop"),
    ("⌃⌥⇧1 … ⌃⌥⇧6", "Move the front app to a desktop"),
    ("⌃⌥Tab", "Go back to the last desktop"),
    ("⌃⌥⇧T", "Tiling on or off"),
    ("⌃⌥← / →", "Focus the window to the left or right"),
    ("⌃⌥⇧← / →", "Move the window left or right"),
    ("⌃⌥− / =", "Narrow or widen a column"),
  ]

  private var held: [EventHotKeyRef] = []
  private var wanted: (desktops: Bool, tiling: Bool) = (false, false)
  private var suspended = false

  func update(desktops: Bool, tiling: Bool) {
    guard wanted != (desktops, tiling) else { return }
    wanted = (desktops, tiling)
    register()
  }

  func suspend() {
    suspended = true
    register()
  }

  func resume() {
    suspended = false
    register()
  }

  private func register() {
    held.forEach { UnregisterEventHotKey($0) }
    held = []
    guard wanted.desktops, !suspended else { return }
    let plain = controlKey | optionKey, shifted = plain | shiftKey
    var keys: [(UInt32, Int, Int)] = [(40, kVK_Tab, plain), (41, kVK_ANSI_T, shifted)]
    for (index, code) in Self.numbers.enumerated() {
      keys.append((20 + UInt32(index), code, plain))
      keys.append((30 + UInt32(index), code, shifted))
    }
    if wanted.tiling {
      keys += [
        (50, kVK_LeftArrow, plain), (51, kVK_RightArrow, plain), (52, kVK_LeftArrow, shifted),
        (53, kVK_RightArrow, shifted), (54, kVK_ANSI_Minus, plain), (55, kVK_ANSI_Equal, plain),
      ]
    }
    for (id, code, flags) in keys {
      var ref: EventHotKeyRef?
      let status = RegisterEventHotKey(
        UInt32(code), UInt32(flags), EventHotKeyID(signature: 0x5357_4D43, id: id), GetApplicationEventTarget(), 0, &ref)
      // One another app holds is left to it.
      if status == noErr, let ref { held.append(ref) }
    }
  }

  func handle(_ id: UInt32) {
    let desktops = DesktopController.shared, tiler = WindowTiler.shared
    let all = desktops.store.desktops
    switch id {
    case 20..<26 where all.indices.contains(Int(id) - 20): desktops.go(to: all[Int(id) - 20].id)
    case 30..<36 where all.indices.contains(Int(id) - 30):
      if let app = desktops.frontApp {
        desktops.move(app, to: all[Int(id) - 30].id)
      } else {
        // Sweetmac's own window, which moves by itself.
        desktops.moveWindow(to: all[Int(id) - 30].id)
      }
    case 40: desktops.back()
    case 41: tiler.toggle()
    case 50: tiler.focus(-1)
    case 51: tiler.focus(1)
    case 52: tiler.move(-1)
    case 53: tiler.move(1)
    case 54: tiler.widen(-0.1)
    case 55: tiler.widen(0.1)
    default: break
    }
  }
}

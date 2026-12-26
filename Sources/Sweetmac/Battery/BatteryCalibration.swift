import Foundation

struct BatteryCalibration: Equatable {
  enum Stage: Int, CaseIterable {
    case firstCharge, discharge, secondCharge, hold, returnTo80

    var title: String {
      switch self {
      case .firstCharge, .secondCharge: "Charge to 100%"
      case .discharge: "Discharge to 10%"
      case .hold: "Hold for 1 hour"
      case .returnTo80: "Discharge to 80%"
      }
    }

    var instruction: String {
      switch self {
      case .firstCharge, .secondCharge: "Connect power. If charging is held, choose Charge to Full Now in the macOS battery menu."
      case .discharge: "Unplug and use your Mac normally. Reconnect power at 10%."
      case .hold: "Leave power connected for an hour. Unplugging or dropping below 100% resets the hold."
      case .returnTo80: "Unplug and let the battery reach 80%."
      }
    }
  }

  private(set) var stage: Stage = .firstCharge
  private(set) var holdUntil: Date?
  let dischargeOnly: Bool

  init(dischargeOnly: Bool = false) {
    self.dischargeOnly = dischargeOnly
    if dischargeOnly { stage = .discharge }
  }

  /// Returns true after the last stage has been measured.
  mutating func advance(_ reading: BatteryReading, now: Date) -> Bool {
    switch stage {
    case .firstCharge where reading.pluggedIn && reading.percent >= 100:
      stage = .discharge
    case .discharge where !reading.pluggedIn && reading.percent <= 10:
      if dischargeOnly { return true }
      stage = .secondCharge
    case .secondCharge where reading.pluggedIn && reading.percent >= 100:
      stage = .hold
      holdUntil = now.addingTimeInterval(3600)
    case .hold:
      if !reading.pluggedIn || reading.percent < 100 {
        holdUntil = nil
        stage = .secondCharge
      } else if let holdUntil, now >= holdUntil {
        self.holdUntil = nil
        stage = .returnTo80
      }
    case .returnTo80 where !reading.pluggedIn && reading.percent <= 80:
      return true
    default:
      break
    }
    return false
  }
}

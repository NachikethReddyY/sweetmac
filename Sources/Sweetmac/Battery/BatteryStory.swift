import Foundation

/// The battery’s state in words. Everything here follows from the reading alone.
enum BatteryStory {
  /// Two or three words, for beside the percentage.
  static func title(_ reading: BatteryReading) -> String {
    if !reading.pluggedIn { return "On battery" }
    if reading.batteryHelps { return "Plugged in, using battery" }
    if reading.charging { return "Charging" }
    if reading.full { return "Fully charged" }
    if reading.isHeld, let limit = reading.macLimit { return "Paused at the \(limit)% limit" }
    return "Plugged in, not charging"
  }

  /// What’s going on, in a few plain sentences.
  static func tell(_ reading: BatteryReading, keptAwake: Bool = false) -> String {
    var parts: [String] = []
    if !reading.pluggedIn {
      parts.append("Your Mac is running on its battery.")
      if reading.percent <= 10 {
        parts.append("The charge is very low, so plug in soon.")
      } else if reading.percent <= 20 {
        parts.append("The charge is getting low.")
      } else if let minutes = reading.minutesLeft {
        parts.append("At this pace it lasts about \(time(minutes)).")
      }
    } else if reading.batteryHelps {
      if let limit = reading.macLimit, reading.percent > limit {
        parts.append("The battery is above the \(limit)% limit set in macOS, so your Mac is using some of its charge first.")
      } else {
        parts.append("Your Mac needs more power than the adapter is giving, so the battery is helping.")
      }
    } else if reading.charging {
      parts.append("The power adapter is running your Mac and charging the battery.")
      if let minutes = reading.minutesToFull {
        let goal = reading.passesLimit ? nil : reading.macLimit.map { "the \($0)% limit set in macOS" }
        parts.append("About \(time(minutes)) to \(goal ?? "a full charge").")
      }
      if reading.passesLimit, let limit = reading.macLimit {
        parts.append("It is past the \(limit)% limit, which macOS allows now and then to keep its readings right.")
      }
    } else if reading.full {
      parts.append("The battery is full. Your Mac is running on the power adapter.")
    } else if reading.isHeld, let limit = reading.macLimit {
      parts.append("Charging is paused at the \(limit)% limit set in macOS. Your Mac is running on the power adapter.")
    } else {
      parts.append("Your Mac is running on the power adapter. The battery isn’t charging right now, which macOS does at times to protect it.")
    }
    if let celsius = reading.temperature, celsius >= BatteryReading.warm {
      parts.append("The battery is warm at \(degrees(celsius)), which wears it out faster.")
    }
    if reading.lowPower { parts.append("Low Power Mode is on.") }
    if keptAwake { parts.append("Keep Awake is on, so your Mac won’t go to sleep by itself.") }
    return parts.joined(separator: " ")
  }

  static func time(_ minutes: Int) -> String {
    let (hours, rest) = (minutes / 60, minutes % 60)
    if hours == 0 { return "\(rest) min" }
    return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
  }

  static func degrees(_ celsius: Double) -> String { "\(Int(celsius.rounded()))°C" }

  static func watts(_ watts: Double?) -> String {
    watts.map { $0.formatted(.number.precision(.fractionLength(1))) + " W" } ?? "—"
  }
}

/// One stream of power, from where it comes to where it goes.
struct PowerFlow: Equatable, Identifiable {
  enum End: String { case adapter = "Power adapter", battery = "Battery", mac = "Mac" }
  let from: End
  let to: End
  let watts: Double?
  var id: String { from.rawValue + to.rawValue }

  /// The Mac’s own supply first, then charging or the battery’s help.
  static func flows(_ reading: BatteryReading) -> [PowerFlow] {
    guard reading.pluggedIn else { return [.init(from: .battery, to: .mac, watts: reading.systemWatts)] }
    if reading.batteryHelps, let out = reading.batteryWatts.map({ -$0 }) {
      let rest = reading.systemWatts.map { max(0, $0 - out) }
      return [.init(from: .adapter, to: .mac, watts: rest), .init(from: .battery, to: .mac, watts: out)]
    }
    var flows = [PowerFlow(from: .adapter, to: .mac, watts: reading.systemWatts)]
    if reading.charging { flows.append(.init(from: .adapter, to: .battery, watts: reading.batteryWatts)) }
    return flows
  }
}

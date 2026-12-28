import SwiftUI

/// Something about the battery worth a banner.
enum BatteryNotice: Equatable {
  case warm(Double)
  case stillPluggedIn
  case charged(Int)
  case drained(Int)
  case calibration(String, String)

  var title: String {
    switch self {
    case .warm: "The battery is warm"
    case .stillPluggedIn: "Full for a while"
    case .charged(let percent): "Charged to \(percent)%"
    case .drained(let percent): "Down to \(percent)%"
    case .calibration(let title, _): title
    }
  }
  var detail: String {
    switch self {
    case .warm(let celsius): "It is at \(BatteryStory.degrees(celsius)). Give your Mac some air or a lighter load."
    case .stillPluggedIn: "You can unplug. Staying at 100% ages a battery."
    case .charged: "That’s the level you chose. You can unplug now."
    case .drained: "That’s the level you chose. Plug in when you can."
    case .calibration(_, let instruction): instruction
    }
  }
}

struct BatteryRules: Codable, Equatable {
  var warnsWhenWarm = false
  var warnsWhenFull = false
  var remindsCharged = false
  var remindsDrained = false
  /// The levels to be told about, charging and on battery.
  var upper = 80
  var lower = 20

  static let uppers = 50...100
  static let lowers = 5...45
}

/// Decides when a notice is due. Each is given once, and again only after things have changed.
struct BatteryWatch {
  /// How long a full battery stays plugged in before it is mentioned.
  static let long: TimeInterval = 4 * 3600
  private var last: BatteryReading?
  private var sawCharging = false
  private var saidWarm = false
  private var saidCharged = false
  private var saidDrained = false
  private var saidFull = false
  private(set) var fullSince: Date?

  mutating func notices(_ reading: BatteryReading, rules: BatteryRules, now: Date) -> [BatteryNotice] {
    defer { last = reading }
    var due: [BatteryNotice] = []

    if let celsius = reading.temperature {
      if celsius >= BatteryReading.warm, rules.warnsWhenWarm, !saidWarm {
        saidWarm = true
        due.append(.warm(celsius))
      } else if celsius < BatteryReading.warm - 4 {
        saidWarm = false
      }
    }

    if reading.full {
      let since = fullSince ?? now
      fullSince = since
      if rules.warnsWhenFull, !saidFull, now.timeIntervalSince(since) >= Self.long {
        saidFull = true
        due.append(.stillPluggedIn)
      }
    } else {
      fullSince = nil
      saidFull = false
    }

    if !reading.pluggedIn {
      (sawCharging, saidCharged) = (false, false)
      if rules.remindsDrained, !saidDrained, let last, last.percent > rules.lower, reading.percent <= rules.lower {
        saidDrained = true
        due.append(.drained(reading.percent))
      }
    } else {
      saidDrained = false
      if reading.charging && reading.percent < rules.upper { sawCharging = true }
      if reading.percent < rules.upper - 10 { saidCharged = false }
      // The limit in macOS can stop charging a few percent short, and that is as far as it goes.
      let stopped = reading.isHeld && rules.upper >= (reading.macLimit ?? 100)
      if rules.remindsCharged, sawCharging, !saidCharged, reading.percent >= rules.upper || stopped {
        (saidCharged, sawCharging) = (true, false)
        due.append(.charged(reading.percent))
      }
    }
    return due
  }
}

/// Routes battery notices to the Island when available, with a corner banner as a fallback.
@MainActor final class BatteryBanner {
  private var panel: Panel?
  private var expiry: DispatchWorkItem?
  private var usingIsland = false

  func show(_ notice: BatteryNotice) {
    dismiss()
    if NotchController.shared.presentBatteryNotice(notice) {
      usingIsland = true
      return
    }
    let host = FirstClickHostingView(rootView: BatteryBannerView(notice: notice) { [weak self] in self?.dismiss() })
    let size = host.fittingSize
    let screen = NSScreen.main?.visibleFrame ?? .zero
    let panel = Panel(
      contentRect: NSRect(x: screen.maxX - size.width - 12, y: screen.maxY - size.height - 12, width: size.width, height: size.height),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.contentView = host
    panel.orderFrontRegardless()
    self.panel = panel
    let expiry = DispatchWorkItem { [weak self] in self?.dismiss() }
    self.expiry = expiry
    DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: expiry)
  }

  func dismiss() {
    if usingIsland {
      NotchController.shared.dismissBatteryNotice()
      usingIsland = false
    }
    expiry?.cancel()
    panel?.orderOut(nil)
    panel = nil
  }
}

struct BatteryBannerView: View {
  let notice: BatteryNotice
  let close: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      UtilityIcon(tool: .battery, size: 34)
      VStack(alignment: .leading, spacing: 1) {
        Text(notice.title).font(.headline)
        Text(notice.detail).fixedSize(horizontal: false, vertical: true)
      }.frame(width: 230, alignment: .leading)
      Button("Dismiss", systemImage: "xmark", action: close).labelStyle(.iconOnly).controlSize(.large)
    }
    .padding(12)
    .widgetGlass(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .padding(8)
  }
}

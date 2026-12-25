import SwiftUI
import XCTest

@testable import Sweetmac

final class NotchStatsTests: XCTestCase {
  private static func share(_ metric: SystemMetric, _ share: Double, _ detail: String = "") -> SystemSampler.Reading {
    .init(metric: metric, value: "\(Int((share * 100).rounded()))%", fraction: share, detail: detail)
  }

  private static func rate(_ metric: SystemMetric, _ bytes: Double) -> SystemSampler.Reading {
    .init(metric: metric, value: SystemSampler.rate(bytes), fraction: nil, amount: bytes)
  }

  /// Made-up readings. `load` is 0 when idle and 1 when flat out.
  private static func readings(_ load: Double, laptop: Bool = true, wave: Double = 0) -> [SystemSampler.Reading] {
    let celsius = 45 + load * 53
    var list = [
      share(.cpu, 0.14 + load * 0.8 + wave * 0.1), share(.gpu, 0.08 + load * 0.88),
      share(.memory, 0.57 + load * 0.38 + wave * 0.01, load > 0.5 ? "121.6 GB of 128 GB" : "9.1 GB of 16 GB"),
    ]
    if laptop {
      list.append(
        .init(metric: .temperature, value: "\(Int(celsius))°C", fraction: (celsius - 30) / 75, detail: "Sensors"))
    }
    list += [
      rate(.down, 2_400_000 + load * 110_000_000 + wave * 1_800_000), rate(.up, 320_000 + load * 24_000_000 + wave * 90_000),
      share(.disk, 0.76 + load * 0.18, load > 0.5 ? "31.2 GB free" : "120 GB free"),
      .init(metric: .swap, value: load > 0.5 ? "12.4 GB" : "0 MB", fraction: nil, detail: "Memory moved to disk"),
    ]
    if laptop {
      var battery = share(.battery, load > 0.5 ? 0.09 : 0.82)
      battery.charging = load < 0.5
      battery.pluggedIn = load < 0.5
      list.append(battery)
    }
    return list
  }

  private static func stats(_ load: Double, laptop: Bool = true, count: Int = 30) -> NotchStats {
    var stats = NotchStats()
    for second in 0..<count {
      stats.take(readings(load, laptop: laptop, wave: sin(Double(second) * 0.9) * cos(Double(second) * 0.37)))
    }
    return stats
  }

  func testHistoryKeepsTheLatestAndSkipsWhatIsNotMeasuredYet() {
    var stats = NotchStats()
    stats.take([.init(metric: .cpu, value: "–", fraction: 0)])
    XCTAssertNil(stats.past[.cpu])
    XCTAssertEqual(stats[.cpu]?.notchSpoken, "Measuring")
    for value in 1...40 { stats.take([Self.share(.cpu, Double(value) / 100), Self.rate(.down, Double(value))]) }
    XCTAssertEqual(stats.past[.cpu]?.count, NotchStats.length)
    XCTAssertEqual(stats.past[.cpu]?.last, 0.4)
    XCTAssertEqual(stats.past[.down]?.last, 40)
    // A quiet network stays near the bottom of its graph.
    XCTAssertEqual(stats.busiest, 100_000)
  }

  func testWhatTheMacLacksIsLeftOut() {
    XCTAssertEqual(Self.stats(0, count: 1).tiles.map(\.metric), [.gpu, .temperature, .disk, .battery])
    XCTAssertEqual(Self.stats(0, laptop: false, count: 1).tiles.map(\.metric), [.gpu, .disk])
    // Swap makes up the pair when there is an odd one out.
    var stats = NotchStats()
    stats.take(Self.readings(0).filter { $0.metric != .battery })
    XCTAssertEqual(stats.tiles.map(\.metric), [.gpu, .temperature, .disk, .swap])
  }

  func testFiguresAreSaidInWords() {
    XCTAssertEqual(Self.share(.memory, 0.57, "9.1 GB of 16 GB").notchSpoken, "57%, 9.1 GB of 16 GB")
    XCTAssertEqual(Self.share(.memory, 0.95, "15 GB of 16 GB").notchSpoken, "95%, 15 GB of 16 GB, Very high")
    XCTAssertEqual(Self.share(.gpu, 0.7).notchSpoken, "70%, Busy")
    var battery = Self.share(.battery, 0.1)
    XCTAssertEqual(battery.notchSpoken, "10%, On battery, Low")
    XCTAssertEqual(battery.notchTint, LoadColor.red)
    battery.pluggedIn = true
    battery.charging = true
    XCTAssertEqual(battery.notchSpoken, "10%, Charging")
    XCTAssertEqual(battery.notchTint, NotchStyle.green)
  }

  @MainActor func testASavedArrangementGainsTheStatsPage() throws {
    let suite = "notch-stats-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let saved = #"{"pages":["Tray","Agents","Nook","Prompter","Music","Plugins","Flow","Calendar"],"hiddenPages":["Music"]}"#
    defaults.set(Data(saved.utf8), forKey: "notchLayout")
    let controller = NotchController(defaults: defaults)
    XCTAssertEqual(
      controller.arrangement.orderedPages, [.tray, .agents, .nook, .prompter, .music, .plugins, .flow, .calendar, .stats])
    XCTAssertEqual(controller.arrangement.hiddenPages, ["Music"])
    XCTAssertEqual(controller.pages.last, .stats)
    // It hides and moves like the rest, and stays that way.
    controller.arrangement.hiddenPages.insert("Stats")
    XCTAssertFalse(NotchController(defaults: defaults).pages.contains(.stats))
    controller.arrangement.hiddenPages.remove("Stats")
    var list = controller.arrangement.orderedPages.map(\.rawValue)
    NotchLayout.move("Stats", onto: "Tray", in: &list)
    controller.arrangement.pages = list
    XCTAssertEqual(NotchController(defaults: defaults).pages.first, .stats)
  }

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawStats`
  @MainActor func testDrawStats() throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw the Stats page.")
    }
    _ = NSApplication.shared
    var first = NotchStats()
    first.take(Self.readings(0).compactMap {
      if $0.metric == .cpu { return .init(metric: .cpu, value: "–", fraction: 0) }
      return $0.metric == .down || $0.metric == .up ? nil : $0
    })
    var noBattery = NotchStats()
    noBattery.take(Self.readings(0.55).filter { $0.metric != .battery })
    let cases: [(String, NotchStats, NotchScale)] = [
      ("normal", Self.stats(0), .standard), ("heavy", Self.stats(1), .standard), ("high", Self.stats(0.6), .standard),
      ("desktop", Self.stats(0, laptop: false), .standard), ("no-battery", noBattery, .standard),
      ("first-second", first, .standard), ("ten-seconds", Self.stats(0, count: 10), .standard),
      ("compact", Self.stats(1), .compact), ("spacious", Self.stats(0), .spacious),
    ]
    for (name, stats, scale) in cases {
      let base = CGSize(width: 700, height: 146)
      let size = CGSize(width: base.width * scale.factor, height: base.height * scale.factor)
      let host = NSHostingView(
        rootView: StatsPage(stats: stats)
          .padding(.horizontal, 36).padding(.top, 32).padding(.bottom, 16)
          .frame(width: base.width, height: base.height)
          .scaleEffect(scale.factor)
          .frame(width: size.width, height: size.height)
          .environment(\.colorScheme, .dark).background(.black))
      host.safeAreaRegions = []
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: .darkAqua)
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "stats-\(name).png"))
      window.close()
    }
  }
}

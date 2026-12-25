import SwiftUI
import XCTest

@testable import Sweetmac

/// A page drawn in memory, with its own clock. Nothing here scrolls or looks at the real screen.
@MainActor private final class FakePage: ShotScrollStage {
  let width = 240
  let height = 300
  var scale: CGFloat = 1
  var now: TimeInterval = 0

  /// Gray values, row by row.
  var rows: [[UInt8]]
  var offset: Double = 0
  /// Fixed rows drawn over the page.
  var header: [[UInt8]] = []
  var footer: [[UInt8]] = []
  /// Rows that arrive some time after the bottom is reached.
  var more: [(delay: TimeInterval, rows: [[UInt8]])] = []
  private var bottomSince: TimeInterval?
  /// Makes another stretch of page whenever the bottom comes near.
  var endless: ((Int) -> [[UInt8]])?
  /// Blocks that stay blank until this long after they come into view.
  var late: [(range: Range<Int>, delay: TimeInterval)] = []
  private var seen: [Int: TimeInterval] = [:]
  /// How far it may be pulled past the end before springing back.
  var stretch = 0.0
  /// Share of each scroll that arrives per hundredth of a second; one means at once.
  var speed = 1.0
  var target = 0.0
  var pixelsPerPoint = 1.0
  var scrolls = true
  var ticker = false
  /// Asked before every step.
  var interrupt: (FakePage) -> ShotScrollInterruption? = { _ in nil }
  private(set) var sent: [Int] = []

  init(_ rows: [[UInt8]], at offset: Double = 0) {
    self.rows = rows
    self.offset = offset
    target = offset
  }

  private var end: Double { Double(rows.count - height) }

  func scroll(by points: Int) {
    XCTAssertNil(interrupt(self), "scrolled after an interruption")
    sent.append(points)
    guard scrolls else { return }
    target = min(max(target + Double(points) * pixelsPerPoint, -stretch), end + stretch)
    if speed == 1 { offset = target }
  }

  func interruption() -> ShotScrollInterruption? { interrupt(self) }

  func wait(_ seconds: TimeInterval) async {
    now += seconds
    if speed < 1 {
      for _ in 0..<max(1, Int(seconds * 100)) { offset += (target - offset) * speed }
      if abs(target - offset) < 0.6 { offset = target }
    }
    // The elastic edge lets go again.
    if target > end { target = max(end, target - seconds * 300) }
    if target < 0 { target = min(0, target + seconds * 300) }
    if speed == 1 { offset = target }
    if let endless, offset > end - 200 { rows += endless(rows.count) }
    if offset >= end, let next = more.first {
      let since = bottomSince ?? now
      bottomSince = since
      if now - since >= next.delay {
        rows += next.rows
        more.removeFirst()
        bottomSince = nil
      }
    }
  }

  func frame() async throws -> CGImage {
    now += 0.01
    let top = Int(offset.rounded())
    var view = (top..<(top + height)).map {
      rows.indices.contains($0) ? rows[$0] : [UInt8](repeating: 245, count: width)
    }
    for (index, block) in late.enumerated() {
      let shown = block.range.clamped(to: top..<(top + height))
      guard !shown.isEmpty else { continue }
      let since = seen[index] ?? now
      seen[index] = since
      guard now - since < block.delay else { continue }
      for row in shown { view[row - top] = [UInt8](repeating: 225, count: width) }
    }
    for (index, row) in header.enumerated() { view[index] = row }
    for (index, row) in footer.enumerated() { view[height - footer.count + index] = row }
    if ticker {
      for row in 120..<180 { for x in 60..<140 { view[row][x] = UInt8(Int(now * 700) % 200) } }
    }
    return Self.image(view)
  }

  static func image(_ rows: [[UInt8]]) -> CGImage {
    var bytes = [UInt8]()
    bytes.reserveCapacity(rows.count * rows[0].count * 4)
    for row in rows { for value in row { bytes += [value, value, value, 255] } }
    return CGImage(
      width: rows[0].count, height: rows.count, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: rows[0].count * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(
        rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue),
      provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
      shouldInterpolate: false, intent: .defaultIntent)!
  }
}

@MainActor final class ShotAutoScrollTests: XCTestCase {
  private let width = 240
  private let height = 300

  /// Lines of irregular gray words.
  private func text(_ count: Int, seed: UInt64 = 7) -> [[UInt8]] {
    var state = seed
    func next(_ n: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(n))
    }
    var page = [[UInt8]](repeating: [UInt8](repeating: 245, count: width), count: count)
    var y = 6
    while y + 12 < count {
      var x = 8
      while x < width - 30 {
        let word = 6 + next(24)
        for row in y..<(y + 9) {
          for column in x..<min(x + word, width - 10) { page[row][column] = UInt8(20 + next(150)) }
        }
        x += word + 5
      }
      y += 14 + next(8)
    }
    return page
  }

  private func pixels(_ image: CGImage?) throws -> [[UInt8]] {
    let image = try XCTUnwrap(image)
    let data = try XCTUnwrap(image.dataProvider?.data) as Data
    return (0..<image.height).map { y in
      (0..<image.width).map { data[data.startIndex + y * image.bytesPerRow + $0 * 4] }
    }
  }

  private func check(
    _ result: [[UInt8]], _ page: [[UInt8]], _ range: Range<Int>? = nil, line: UInt = #line
  ) {
    XCTAssertEqual(result.count, page.count, "height", line: line)
    let range = range ?? 0..<page.count
    if let row = range.first(where: { $0 >= result.count || $0 >= page.count || result[$0] != page[$0] }) {
      XCTFail("row \(row) differs", line: line)
    }
  }

  private func run(
    _ page: FakePage, _ engine: ShotScrollEngine = ShotScrollEngine(),
    pace: ShotScrollPace = .normal, fromTop: Bool = false, limit: Int = .max
  ) async throws -> (ShotAutoScroll.Outcome, [[UInt8]]) {
    let outcome = await ShotAutoScroll(stage: page, engine: engine).run(
      fromTop: fromTop, limitRows: limit, pace: { pace }, progress: { _ in })
    return (outcome, try pixels(await engine.image()))
  }

  func testEverySpeedRebuildsThePage() async throws {
    let rows = text(2600)
    var times: [ShotScrollPace: TimeInterval] = [:]
    for pace in ShotScrollPace.allCases {
      let page = FakePage(rows)
      let (outcome, result) = try await run(page, pace: pace)
      XCTAssertEqual(outcome, .end)
      check(result, rows)
      XCTAssertTrue(page.sent.allSatisfy { $0 > 0 && $0 <= pace.glide })
      times[pace] = page.now
    }
    XCTAssertLessThan(times[.fast]!, times[.normal]!)
    XCTAssertLessThan(times[.normal]!, times[.slow]!)
  }

  func testStickyHeaderAndFooter() async throws {
    let rows = text(2000)
    let page = FakePage(rows)
    page.header = Array(text(300, seed: 99)[0..<40])
    page.footer = Array(text(300, seed: 55)[0..<30])
    let (outcome, result) = try await run(page, pace: .fast)
    XCTAssertEqual(outcome, .end)
    check(result, page.header + rows[40..<1970] + page.footer)
  }

  func testStartsPartwayDownOrGoesToTheTop() async throws {
    let rows = text(2000)
    var (outcome, result) = try await run(FakePage(rows, at: 700))
    XCTAssertEqual(outcome, .end)
    check(result, Array(rows[700...]))
    let engine = ShotScrollEngine()
    let page = FakePage(rows, at: 1100)
    page.stretch = 60
    // A frame taken before scrolling began must not end up in the picture.
    _ = await engine.add(try await page.frame())
    (outcome, result) = try await run(page, engine, fromTop: true)
    XCTAssertEqual(outcome, .end)
    check(result, rows)
  }

  func testPageThatLoadsMoreAtTheBottom() async throws {
    let rows = text(3000)
    let page = FakePage(Array(rows[0..<1000]))
    page.more = [(1.2, Array(rows[1000..<1900])), (0.5, Array(rows[1900...]))]
    let (outcome, result) = try await run(page, pace: .automatic)
    XCTAssertEqual(outcome, .end)
    check(result, rows)
  }

  /// Pictures that appear after the text must not leave their placeholders behind.
  func testPicturesThatLoadLate() async throws {
    var rows = text(2600)
    let blocks = [420..<560, 1000..<1120, 1500..<1660, 2300..<2420]
    for block in blocks {
      for y in block { for x in 0..<width { rows[y][x] = UInt8((x * 3 + y * 7 + x * y / 9) % 220) } }
    }
    for pace in ShotScrollPace.allCases {
      let page = FakePage(rows)
      page.late = blocks.map { ($0, 0.45) }
      let (outcome, result) = try await run(page, pace: pace)
      XCTAssertEqual(outcome, .end, pace.rawValue)
      check(result, rows)
    }
  }

  func testSmoothScrollingAndElasticEnd() async throws {
    let rows = text(1700)
    let page = FakePage(rows)
    page.speed = 0.12
    page.stretch = 90
    let (outcome, result) = try await run(page)
    XCTAssertEqual(outcome, .end)
    check(result, rows)
  }

  func testAreaThatCannotScroll() async throws {
    let rows = text(1000)
    let page = FakePage(rows)
    page.scrolls = false
    let (outcome, result) = try await run(page)
    XCTAssertEqual(outcome, .cannotScroll)
    check(result, Array(rows[0..<height]))
    XCTAssertLessThan(page.now, 5)
  }

  func testEndlessFeedStopsAtTheLimit() async throws {
    let page = FakePage(text(900, seed: 1))
    page.endless = { [self] in text(700, seed: UInt64($0)) }
    let (outcome, result) = try await run(page, pace: .fast, limit: 5000)
    XCTAssertEqual(outcome, .limit)
    XCTAssertEqual(result.count, 5000)
    check(result, Array(page.rows[0..<5000]))
  }

  func testHeightLimitClipsScrollOvershoot() async throws {
    let rows = text(900)
    let page = FakePage(rows)
    page.pixelsPerPoint = 2
    let (outcome, result) = try await run(page, limit: height + 25)
    XCTAssertEqual(outcome, .limit)
    check(result, Array(rows.prefix(height + 25)))
  }

  /// Every row of this table looks like the others apart from one small mark.
  func testRowsThatLookAlike() async throws {
    let line = Array(text(300, seed: 3)[0..<20])
    var rows = (0..<120).flatMap { _ in line }
    for row in 0..<120 {
      for y in 8..<14 { for x in 0..<8 { rows[row * 20 + y][200 + x] = UInt8((row * 37) % 200) } }
    }
    let (outcome, result) = try await run(FakePage(rows))
    XCTAssertEqual(outcome, .end)
    check(result, rows)
  }

  func testIdenticalRowsUseTheMovementAskedFor() async throws {
    let line = Array(text(300, seed: 3)[0..<20])
    let rows = (0..<200).flatMap { _ in line }
    let (outcome, result) = try await run(FakePage(rows), limit: 2000)
    XCTAssertEqual(outcome, .limit)
    check(result, Array(rows[0..<2000]))
  }

  func testAppsThatScaleOrReverseScrolling() async throws {
    let rows = text(2400)
    for factor in [0.4, 1.8, 3.0] {
      let page = FakePage(rows)
      page.pixelsPerPoint = factor
      let (outcome, result) = try await run(page, pace: .fast)
      XCTAssertEqual(outcome, .end, "\(factor)")
      check(result, rows)
    }
    let page = FakePage(rows, at: 900)
    page.pixelsPerPoint = -1
    let (outcome, result) = try await run(page)
    XCTAssertEqual(outcome, .end)
    check(result, Array(rows[900...]))
  }

  func testMovingPictureDoesNotHoldItUp() async throws {
    let page = FakePage(text(1800))
    page.ticker = true
    let (outcome, result) = try await run(page)
    XCTAssertEqual(outcome, .end)
    XCTAssertEqual(result.count, 1800)
    XCTAssertLessThan(page.now, 25)
  }

  func testInputPausesAtOnceAndItCarriesOn() async throws {
    let rows = text(2200)
    for reason: ShotScrollInterruption in [
      .scrolled, .clicked, .typed, .pointerLeft, .appChanged, .covered, .stopped,
    ] {
      let page = FakePage(rows)
      page.interrupt = { $0.sent.count >= 13 ? reason : nil }
      let engine = ShotScrollEngine()
      let auto = ShotAutoScroll(stage: page, engine: engine)
      let first = await auto.run(pace: { .normal }, progress: { _ in })
      XCTAssertEqual(first, .paused(reason))
      XCTAssertEqual(page.sent.count, 13, "nothing is sent afterwards")
      let kept = try pixels(await engine.image())
      check(kept, Array(rows[0..<kept.count]))
      XCTAssertGreaterThan(kept.count, height)
      // Scrolled by hand in the meantime.
      page.interrupt = { _ in nil }
      page.scroll(by: 60)
      _ = await engine.add(try await page.frame())
      let second = await auto.run(pace: { .normal }, progress: { _ in })
      XCTAssertEqual(second, .end)
      check(try pixels(await engine.image()), rows)
    }
  }

  func testJumpTooFarIsReportedAndKeepsThePicture() async throws {
    let rows = text(4000)
    let page = FakePage(rows)
    var jumped = false
    page.interrupt = {
      if $0.sent.count == 20, !jumped {
        jumped = true
        $0.rows = self.text(4000, seed: 1234)
      }
      return nil
    }
    let (outcome, result) = try await run(page)
    XCTAssertEqual(outcome, .lost)
    check(result, Array(rows[0..<result.count]))
  }

  // MARK: Around the engine

  func testTargetWindow() throws {
    typealias Window = ShotScrollTarget.Window
    let region = CGRect(x: 100, y: 100, width: 400, height: 400)
    let page = Window(id: 5, layer: 0, frame: CGRect(x: 50, y: 50, width: 600, height: 600))
    let bar = Window(id: 1, layer: 1000, frame: CGRect(x: 0, y: 0, width: 2000, height: 2000))
    let overlay = Window(id: 2, layer: 25, frame: CGRect(x: 0, y: 0, width: 2000, height: 2000))
    let behind = Window(id: 9, layer: 0, frame: CGRect(x: 0, y: 0, width: 2000, height: 2000))
    let windows = [bar, overlay, page, behind]
    let target = try XCTUnwrap(ShotScrollTarget(region: region, windows: windows, own: [1]))
    XCTAssertEqual(target.id, 5)
    let point = CGPoint(x: 300, y: 300)
    XCTAssertTrue(target.isHit(at: point, windows: windows, own: [1]))
    XCTAssertFalse(target.isHit(at: CGPoint(x: 20, y: 20), windows: windows, own: [1]))
    let dialog = Window(id: 7, layer: 0, frame: CGRect(x: 250, y: 250, width: 100, height: 100))
    let banner = Window(id: 8, layer: 25, frame: CGRect(x: 250, y: 250, width: 100, height: 100))
    XCTAssertFalse(target.isHit(at: point, windows: [bar, overlay, dialog, page], own: [1]))
    XCTAssertFalse(target.isHit(at: point, windows: [bar, overlay, banner, page], own: [1]))
    XCTAssertTrue(
      target.isHit(at: CGPoint(x: 120, y: 120), windows: [bar, dialog, page], own: [1]))
    XCTAssertFalse(target.isHit(at: point, windows: [bar, overlay, behind], own: [1]))
    XCTAssertNil(ShotScrollTarget(region: region, windows: [bar, overlay], own: [1]))
  }

  /// Made, never sent.
  func testScrollEvent() throws {
    let event = try XCTUnwrap(ShotScrollScreen.event(30, source: nil))
    XCTAssertEqual(event.type, .scrollWheel)
    XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -30)
    XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), 0)
    XCTAssertEqual(event.flags, [])
    XCTAssertTrue(ShotScrollScreen.isOwn(event))
    XCTAssertTrue(ShotScrollScreen.isOwn(NSEvent(cgEvent: event)?.cgEvent))
    XCTAssertFalse(ShotScrollScreen.isOwn(nil))
  }

  func testSettingsAreRemembered() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "autoscroll-tests"))
    defaults.removePersistentDomain(forName: "autoscroll-tests")
    defer { defaults.removePersistentDomain(forName: "autoscroll-tests") }
    let settings = ShotScrollSettings(defaults: defaults)
    XCTAssertFalse(settings.auto)
    XCTAssertEqual(settings.pace, .automatic)
    XCTAssertEqual(settings.limitRows(scale: 2), .max)
    settings.auto = true
    settings.pace = .fast
    settings.fromTop = true
    settings.limit = 5000
    let again = ShotScrollSettings(defaults: defaults)
    XCTAssertTrue(again.auto && again.fromTop)
    XCTAssertEqual(again.pace, .fast)
    XCTAssertEqual(again.limitRows(scale: 2), 10_000)
  }

  /// `TOGETHER_SHOTS=folder swift test --filter testDrawAutoScroll`
  func testDrawAutoScroll() async throws {
    guard let folder = ProcessInfo.processInfo.environment["TOGETHER_SHOTS"] else {
      throw XCTSkip("Set TOGETHER_SHOTS to a folder to draw these.")
    }
    _ = NSApplication.shared
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "autoscroll-draw"))
    defer { defaults.removePersistentDomain(forName: "autoscroll-draw") }
    let settings = ShotScrollSettings(defaults: defaults)

    // The window is never put on screen.
    func draw(_ view: some View, _ name: String, _ dark: Bool) throws {
      let host = NSHostingView(rootView: view.background(dark ? Color(white: 0.14) : Color(white: 0.86)))
      let size = host.fittingSize
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered,
        defer: true)
      window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.isReleasedWhenClosed = false
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
      let bitmap = try XCTUnwrap(
        NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
      bitmap.size = size
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(dark ? "dark" : "light").png"))
    }
    func status(_ auto: ShotScrollStatus.Auto, _ points: Int, _ finishing: Bool = false)
      -> ShotScrollStatus
    {
      let status = ShotScrollStatus()
      status.show(.started, points: points)
      status.auto = auto
      status.autoStarted = auto != .off && auto != .waiting && auto != .needsAccess
      status.finishing = finishing
      return status
    }
    let states: [(String, ShotScrollStatus)] = [
      ("waiting", status(.waiting, 640)), ("top", status(.goingToTop, 640)),
      ("scrolling", status(.scrolling, 3240)),
      ("pointer-left", status(.paused(.pointerLeft), 3240)),
      ("paused", status(.paused(.scrolled), 3240)),
      ("app-changed", status(.paused(.appChanged), 12_240)),
      ("cannot-scroll", status(.cannotScroll, 640)), ("lost", status(.lost, 5120)),
      ("access", status(.needsAccess, 640)), ("no-window", status(.noWindow, 640)),
      ("limit", status(.reachedLimit, 10_000, true)), ("finishing", status(.scrolling, 7800, true)),
    ]
    for dark in [false, true] {
      settings.auto = false
      try draw(
        ShotScrollControls(status: status(.off, 1280), settings: settings, cancel: {}, done: {})
          .padding(20), "bar-manual", dark)
      settings.auto = true
      for (name, status) in states {
        try draw(
          ShotScrollControls(status: status, settings: settings, cancel: {}, done: {}).padding(20),
          "bar-\(name)", dark)
      }
      try draw(
        Form { ShotScrollSection(settings: settings) }.formStyle(.grouped).frame(width: 560, height: 260),
        "settings", dark)
      let page = try sample(dark: dark)
      let engine = ShotScrollEngine()
      let outcome = await ShotAutoScroll(stage: page, engine: engine).run(
        pace: { .automatic }, progress: { _ in })
      XCTAssertEqual(outcome, .end)
      let image = await engine.image()
      let result = try XCTUnwrap(image)
      XCTAssertEqual(result.height, page.page.height)
      for (name, image) in [("stitched", result), ("original", page.page), ("one-frame", try await page.frame())] {
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
          .write(to: URL(fileURLWithPath: folder).appending(path: "sample-\(name)-\(dark ? "dark" : "light").png"))
      }
    }
  }

  private func sample(dark: Bool) throws -> PicturePage {
    let page = VStack(alignment: .leading, spacing: 18) {
      Color.clear.frame(height: 44)
      ForEach(1..<13) { index in
        VStack(alignment: .leading, spacing: 8) {
          Text("Part \(index): a made-up heading").font(.title2.bold())
          Text(
            "This page was drawn for a test, number \(index * 7919 % 997). "
              + String(repeating: "Words wrap over several lines here. ", count: 2 + index % 4))
          if index % 3 == 0 {
            LinearGradient(
              colors: [.teal, .indigo, .pink], startPoint: .topLeading, endPoint: .bottomTrailing
            ).frame(height: 130).clipShape(RoundedRectangle(cornerRadius: 12))
              .overlay(Image(systemName: "photo").font(.largeTitle).foregroundStyle(.white))
          }
        }
      }
    }
    .padding(24).frame(width: 520)
    .background(dark ? Color(white: 0.11) : .white).environment(\.colorScheme, dark ? .dark : .light)
    let header = HStack { Text("A sticky header").font(.headline); Spacer(); Text("Menu") }
      .padding(.horizontal, 24).frame(width: 520, height: 48)
      .background(dark ? Color(white: 0.2) : Color(white: 0.92))
      .environment(\.colorScheme, dark ? .dark : .light)
    func image(_ view: some View) throws -> CGImage {
      let renderer = ImageRenderer(content: view)
      renderer.scale = 2
      return try XCTUnwrap(renderer.cgImage)
    }
    return PicturePage(page: try image(page), header: try image(header))
  }
}

/// A drawn page behind a sticky header, at Retina scale.
@MainActor private final class PicturePage: ShotScrollStage {
  let page: CGImage
  let header: CGImage
  let scale: CGFloat = 2
  var now: TimeInterval = 0
  private var offset = 0

  init(page: CGImage, header: CGImage) {
    self.page = page
    self.header = header
  }
  func scroll(by points: Int) { offset = min(max(offset + points * 2, 0), page.height - 900) }
  func interruption() -> ShotScrollInterruption? { nil }
  func wait(_ seconds: TimeInterval) async { now += seconds }
  func frame() async throws -> CGImage {
    now += 0.01
    let context = CGContext(
      data: nil, width: page.width, height: 900, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
    context.draw(
      page.cropping(to: CGRect(x: 0, y: offset, width: page.width, height: 900))!,
      in: CGRect(x: 0, y: 0, width: page.width, height: 900))
    context.draw(
      header, in: CGRect(x: 0, y: 900 - header.height, width: header.width, height: header.height))
    return context.makeImage()!
  }
}

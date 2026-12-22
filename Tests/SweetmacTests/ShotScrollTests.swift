import AppKit
import XCTest

@testable import Sweetmac

final class ShotScrollTests: XCTestCase {
  private typealias Pixels = [[UInt8]]  // Gray values, row by row.
  private let width = 160
  private let height = 200

  /// Text-like lines with irregular words; every row records where it came from.
  private func page(_ rows: Int, seed: UInt64 = 7) -> Pixels {
    var state = seed
    func next(_ n: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(n))
    }
    var page = Pixels(repeating: [UInt8](repeating: 245, count: width), count: rows)
    var y = 6
    while y + 12 < rows {
      var x = 8
      while x < width - 30 {
        let word = 6 + next(24)
        for row in y..<(y + 9) {
          for column in x..<min(x + word, width - 10) {
            page[row][column] = UInt8(20 + next(150))
          }
        }
        x += word + 5
      }
      y += 14 + next(8)
    }
    return page
  }

  private func image(_ rows: Pixels) -> CGImage {
    var bytes: [UInt8] = []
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

  private func pixels(_ image: CGImage?) throws -> Pixels {
    let image = try XCTUnwrap(image)
    let data = try XCTUnwrap(image.dataProvider?.data) as Data
    return (0..<image.height).map { y in
      (0..<image.width).map { data[y * image.bytesPerRow + $0 * 4] }
    }
  }

  private func view(_ page: Pixels, _ y: Int) -> Pixels { Array(page[y..<(y + height)]) }

  func testRebuildsPageExactly() throws {
    let page = page(900)
    let stitcher = ShotScrollStitcher()
    XCTAssertEqual(stitcher.add(image(view(page, 0))), .started)
    var last = 0
    for y in [1, 18, 90, 90, 210, 333, 460, 590, 700] {
      XCTAssertEqual(
        stitcher.add(image(view(page, y))), y == last ? .unchanged : .moved(y - last))
      last = y
    }
    XCTAssertEqual(try pixels(stitcher.image()), page)
  }

  func testScrollingBackAddsNothing() throws {
    let page = page(700)
    let stitcher = ShotScrollStitcher()
    // Starts partway down, goes above the start, then further than before.
    for y in [100, 200, 300, 220, 120, 40, 0, 110, 230, 340, 400] {
      XCTAssertNotEqual(stitcher.add(image(view(page, y))), .lost)
    }
    XCTAssertEqual(try pixels(stitcher.image()), Array(page[100..<600]))
  }

  func testRecoversAfterJump() throws {
    let page = page(1000)
    let stitcher = ShotScrollStitcher()
    _ = stitcher.add(image(view(page, 0)))
    XCTAssertEqual(stitcher.add(image(view(page, 600))), .lost)
    XCTAssertEqual(stitcher.rows, height)
    XCTAssertEqual(stitcher.add(image(view(page, 100))), .moved(100))
    XCTAssertEqual(try pixels(stitcher.image()), Array(page[0..<300]))
  }

  func testFixedBarsSidebarAndScroller() throws {
    let page = page(700)
    let bars = self.page(60, seed: 99)
    let side = self.page(height, seed: 42)
    func frame(_ y: Int) -> Pixels {
      var frame = view(page, y)
      for row in 0..<24 { frame[row] = bars[row] }
      for row in 0..<20 { frame[height - 20 + row] = bars[30 + row] }
      for row in 0..<height {
        for x in 0..<40 { frame[row][x] = side[row][x] }
        frame[row][width - 3] = (row > y / 4 && row < y / 4 + 40) ? 120 : 245
      }
      return frame
    }
    let stitcher = ShotScrollStitcher()
    for y in stride(from: 0, through: 480, by: 60) {
      XCTAssertEqual(stitcher.add(image(frame(y))), y == 0 ? .started : .moved(60))
    }
    let result = try pixels(stitcher.image())
    guard result.count == 480 + height else { return XCTFail("height \(result.count)") }
    for y in 24..<(480 + height - 20) {
      XCTAssertEqual(result[y][40..<(width - 4)], page[y][40..<(width - 4)], "row \(y)")
    }
    XCTAssertEqual(result.last?[40..<100], bars[49][40..<100])
    XCTAssertEqual(result[0][40..<100], bars[0][40..<100])
  }

  func testTranslucentFooterDoesNotRepeat() throws {
    let page = page(700)
    func frame(_ y: Int) -> Pixels {
      var frame = view(page, y)
      for row in (height - 24)..<height { frame[row] = frame[row].map { $0 / 4 + 60 } }
      return frame
    }
    let stitcher = ShotScrollStitcher()
    for y in stride(from: 0, through: 400, by: 50) { _ = stitcher.add(image(frame(y))) }
    let result = try pixels(stitcher.image())
    XCTAssertEqual(Array(result[0..<(400 + height - 24)]), Array(page[0..<(400 + height - 24)]))
  }

  func testNoiseAndLocalAnimation() {
    let page = page(600)
    let stitcher = ShotScrollStitcher()
    for (index, y) in stride(from: 0, through: 400, by: 80).enumerated() {
      var frame = view(page, y)
      for row in 0..<height {
        for x in 0..<width { frame[row][x] &+= UInt8((row * 7 + x * 3 + index) % 4) }
      }
      for row in 90..<110 { for x in 60..<80 { frame[row][x] = UInt8(index * 40) } }
      XCTAssertEqual(stitcher.add(image(frame)), index == 0 ? .started : .moved(80))
    }
  }

  func testElasticEndIsTrimmed() throws {
    let page = page(500)
    let over = page + Pixels(repeating: [UInt8](repeating: 245, count: width), count: 80)
    let stitcher = ShotScrollStitcher()
    for y in [0, 100, 200, 300, 340, 360, 330, 300, 300] { _ = stitcher.add(image(view(over, y))) }
    XCTAssertEqual(try pixels(stitcher.image()), page)
  }

  func testUnrelatedBlankAndResizedFrames() {
    let stitcher = ShotScrollStitcher()
    let first = view(page(300), 0)
    _ = stitcher.add(image(first))
    XCTAssertEqual(stitcher.add(image(view(page(300, seed: 1234), 0))), .lost)
    XCTAssertEqual(
      stitcher.add(
        image(Pixels(repeating: [UInt8](repeating: 245, count: width), count: height))), .lost)
    XCTAssertEqual(stitcher.add(image(Array(first.prefix(100)))), .lost)
    XCTAssertEqual(stitcher.rows, height)
  }

  func testSizeLimit() {
    let page = page(600)
    let stitcher = ShotScrollStitcher(maxRows: 350)
    _ = stitcher.add(image(view(page, 0)))
    XCTAssertEqual(stitcher.add(image(view(page, 100))), .moved(100))
    XCTAssertEqual(stitcher.add(image(view(page, 200))), .full)
    XCTAssertEqual(stitcher.rows, 300)
  }

  @MainActor func testCancelCompletesOnce() {
    _ = NSApplication.shared
    var results: [NSImage?] = []
    let scroll = ShotScroll.shared
    scroll.start { results.append($0) }
    scroll.cancel()
    scroll.cancel()
    XCTAssertEqual(results.count, 1)
    XCTAssertNil(results[0])
    XCTAssertFalse(scroll.isActive)
  }

  @MainActor func testSelectionAndControlPlacement() {
    let bounds = NSRect(x: 0, y: 0, width: 1000, height: 800)
    XCTAssertEqual(
      ShotScrollSelection.region(
        NSPoint(x: 300.4, y: 500), NSPoint(x: -20, y: 100.6), in: bounds),
      NSRect(x: 0, y: 100, width: 301, height: 400))
    let size = NSSize(width: 380, height: 60)
    for region in [
      NSRect(x: 100, y: 300, width: 400, height: 300), NSRect(x: 0, y: 0, width: 500, height: 600),
      NSRect(x: 0, y: 0, width: 400, height: 800), bounds,
    ] {
      let frame = ShotScroll.controlFrame(size, beside: region, in: bounds)
      XCTAssertTrue(bounds.contains(frame))
      if region != bounds { XCTAssertFalse(frame.intersects(region)) }
    }
  }
}

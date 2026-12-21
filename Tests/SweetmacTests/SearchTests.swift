import SwiftUI
import XCTest

@testable import Sweetmac

final class SearchTests: XCTestCase {
  func testFilters() {
    let history = History()
    history.clips = [
      Clip(payload: .text("https://example.org"), source: "Safari", icon: nil),
      Clip(payload: .text("Dinner tonight"), source: "Messages", icon: nil),
      Clip(
        payload: .image(Data()), source: "Preview", icon: nil,
        index: ImageIndex(text: "Ferry ticket", labels: ["mountain", "lake"])),
    ]
    for (query, app) in [
      ("Safari", "Safari"), ("show me links from Safari today", "Safari"),
      ("texts from messages", "Messages"), ("images with mountains", "Preview"),
      ("ferry", "Preview"), ("photos from Preview", "Preview"),
    ] {
      history.query = query
      XCTAssertEqual(history.visible.map(\.source), [app], query)
    }
    history.query = "links from Messages"
    XCTAssertTrue(history.visible.isEmpty)
  }

  func testTabChanges() {
    let history = History()
    history.insert(.text("example"))
    history.clips[0].collection = history.collections[0]
    history.editTab(history.collections[0], to: "Travel")
    XCTAssertEqual(history.clips[0].collection, "Travel")
    history.editTab("Travel", to: nil)
    XCTAssertNil(history.clips[0].collection)
  }

  func testHeaderContrast() throws {
    for color in [
      NSColor.systemYellow, .systemOrange, .systemGreen, .systemBlue, .systemRed, .white, .black,
      .gray,
    ] {
      let palette = IconPalette(base: color)
      let fill = try XCTUnwrap(NSColor(palette.fill).usingColorSpace(.sRGB))
      let light = IconPalette.luminance(fill)
      let ratio = palette.foreground == .white ? 1.05 / (light + 0.05) : (light + 0.05) / 0.05
      XCTAssertGreaterThanOrEqual(ratio, 4.5)
    }
    XCTAssertEqual(IconPalette(base: .systemBlue).foreground, .white)
    XCTAssertEqual(IconPalette(base: .white).foreground, .black)
  }
}

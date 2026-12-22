import AppKit
import SwiftUI
import XCTest

@testable import Sweetmac

final class ShotBackgroundTests: XCTestCase {
  func testTwentyDistinctOpaqueGradients() throws {
    XCTAssertEqual(ShotBackground.gradients.count, 20)
    XCTAssertEqual(Set(ShotBackground.gradients.map(\.id)).count, 20)
    for item in ShotBackground.gradients {
      XCTAssertEqual(item.colors.count, 6, item.name)
      let output = try render(ShotBackdrop(background: item.id))
      XCTAssertEqual(try pixel(output, 0, 0)[3], 255, item.name)
      XCTAssertEqual(try pixel(output, output.width - 1, output.height - 1)[3], 255, item.name)
    }
  }

  func testBackdropKeepsCapturePixelsExact() throws {
    let backdrop = ShotBackdrop(background: "silk", padding: 20, shadow: 0.5, corners: 0)
    let output = try render(backdrop)
    XCTAssertEqual([output.width, output.height], [100, 80])
    let source = try makeSource()
    for (x, y) in [(0, 0), (59, 0), (0, 39), (59, 39), (31, 17)] {
      XCTAssertEqual(try pixel(output, x + 20, y + 20), try pixel(source, x, y), "\(x),\(y)")
    }
  }

  func testCornersShadowAndTransparency() throws {
    var backdrop = ShotBackdrop(background: "clear", padding: 20, shadow: 0, corners: 12)
    XCTAssertEqual(try pixel(render(backdrop), 20, 20), [0, 0, 0, 0], "Corners are cut away")
    XCTAssertEqual(try pixel(render(backdrop), 50, 65), [0, 0, 0, 0])
    backdrop.shadow = 1
    let below = try pixel(render(backdrop), 50, 65)[3]
    XCTAssertGreaterThan(below, 40)
    XCTAssertGreaterThan(below, try pixel(render(backdrop), 50, 15)[3], "The shadow falls downward")
  }

  func testLayoutRatioRimAndUnit() {
    var backdrop = ShotBackdrop(background: "silk", padding: 10, corners: 500)
    backdrop.frame = .glass
    let content = CGSize(width: 200, height: 100)
    let plain = ShotBackdropLayout(content: content, backdrop: backdrop, unit: 2)
    XCTAssertEqual(plain.size, CGSize(width: 272, height: 172))
    XCTAssertEqual(plain.card, CGRect(x: 36, y: 36, width: 200, height: 100))
    XCTAssertEqual(plain.radius, 50, "Corners never exceed half the height")
    for ratio in ShotBackdrop.Ratio.allCases {
      guard let value = ratio.value else { continue }
      backdrop.ratio = ratio
      let layout = ShotBackdropLayout(content: content, backdrop: backdrop, unit: 2)
      XCTAssertEqual(layout.size.width / layout.size.height, value, accuracy: 0.01)
      XCTAssertGreaterThanOrEqual(layout.card.minX, 36)
      XCTAssertGreaterThanOrEqual(layout.card.minY, 36)
    }
  }

  @MainActor func testPresetsPersistReplaceAndDelete() async throws {
    let suite = "ShotBackgroundTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let presets = ShotBackdropPresets(defaults: defaults)
    var backdrop = ShotBackdrop(background: "ember", padding: 80, frame: .glass, ratio: .wide)
    presets.save(backdrop, name: "  Blog ")
    presets.save(backdrop, name: " ")
    XCTAssertEqual(ShotBackdropPresets(defaults: defaults).items.map(\.name), ["Blog"])
    XCTAssertEqual(ShotBackdropPresets(defaults: defaults).items.first?.backdrop, backdrop)
    backdrop.shadow = 0
    presets.save(backdrop, name: "blog")
    XCTAssertEqual(presets.items.map(\.backdrop), [backdrop])
    presets.delete(presets.items[0].id)
    XCTAssertTrue(ShotBackdropPresets(defaults: defaults).items.isEmpty)
  }

  @MainActor func testSessionPreviewMatchesExportAndSliderIsOneUndoStep() async throws {
    let session = ShotSession(
      image: NSImage(cgImage: try makeSource(), size: NSSize(width: 60, height: 40)))
    session.setBackground("silk")
    var backdrop = session.document.backdrop
    for padding in [CGFloat(20), 25, 30] {
      backdrop.padding = padding
      session.setBackdrop(backdrop, live: true)
    }
    session.commitDraft()
    XCTAssertEqual(session.visible, CGRect(x: -30, y: -30, width: 120, height: 100))
    let output = try XCTUnwrap(session.export().flatMap(ShotRenderer.bitmap))
    XCTAssertEqual(CGSize(width: output.width, height: output.height), session.outputSize)
    session.undo()
    XCTAssertEqual(session.document.backdrop.padding, 56)
    session.setTool(.crop)
    XCTAssertEqual(session.visible, session.bounds, "Cropping shows only the capture")
    session.setBackground(nil)
    XCTAssertEqual(session.outputSize, CGSize(width: 60, height: 40))
  }

  /// Set SHOT_PREVIEW_DIR to write images of the editor for visual review.
  @MainActor func testWritePreviews() async throws {
    guard let path = ProcessInfo.processInfo.environment["SHOT_PREVIEW_DIR"] else {
      throw XCTSkip("SHOT_PREVIEW_DIR is not set")
    }
    let folder = URL(fileURLWithPath: path)
    func write(_ image: CGImage, _ name: String) throws {
      let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
      try XCTUnwrap(data).write(to: folder.appendingPathComponent(name))
    }
    _ = NSApplication.shared
    let shot = NSImage(size: NSSize(width: 700, height: 420), flipped: true) { rect in
      NSColor.white.setFill()
      rect.fill()
      for (row, text) in ["Observability", "The system processes user requests",
        "Important: ensure all critical events", "are monitored and handled correctly",
        "Card 4242 4242 4242 4242"].enumerated() {
        (text as NSString).draw(
          at: NSPoint(x: 40, y: 40 + row * 62),
          withAttributes: [
            .font: NSFont.systemFont(ofSize: row == 0 ? 34 : 24), .foregroundColor: NSColor.black,
          ])
      }
      return true
    }
    let source = try XCTUnwrap(shot.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let image = NSImage(cgImage: source, size: shot.size)

    let sheet = try XCTUnwrap(
      ShotRenderer.makeContext(like: source, size: CGSize(width: 1500, height: 960)))
    for (index, item) in ShotBackground.gradients.enumerated() {
      sheet.draw(
        try XCTUnwrap(item.texture()),
        in: CGRect(x: index % 5 * 300, y: 720 - index / 5 * 240, width: 296, height: 236))
    }
    try write(try XCTUnwrap(sheet.makeImage()), "gradients.png")

    let session = ShotSession(image: image)
    session.setTool(.highlight)
    for _ in 0..<100 where session.textLines.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    XCTAssertGreaterThanOrEqual(session.textLines.count, 5)
    let unit = session.strokeUnit
    func add(_ tool: ShotTool, _ a: CGPoint, _ b: CGPoint) {
      session.setTool(tool)
      guard var mark = session.newMark(at: a) else { return }
      mark.end = b
      var next = session.history.present
      next.marks.append(session.fitted(mark))
      session.commit(next)
    }
    let s = session.pixelsPerPoint
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
    add(.highlight, p(36, 165), p(520, 258))
    add(.line, p(40, 118), p(420, 118))
    add(.pixelate, p(95, 286), p(330, 322))
    add(.step, p(560, 180), p(560, 180))
    add(.step, p(560, 300), p(560, 300))
    add(.arrow, p(620, 380), p(480, 240))
    for (name, backdrop) in [
      ("glass", ShotBackdrop(background: "silk", frame: .glass)),
      ("outline", ShotBackdrop(background: "midnight", shadow: 1, corners: 24, frame: .outline)),
      ("plain", ShotBackdrop(background: "#CFE3FF", ratio: .square)),
    ] {
      var document = session.document
      document.backdrop = backdrop
      if name == "outline" {
        document.marks.append(
          ShotMark(kind: .spotlight, start: p(30, 155), end: p(600, 265), width: 5 * unit))
      }
      try write(
        try XCTUnwrap(ShotRenderer.render(source, document: document, unit: unit)), "\(name).png")
    }

    for (name, size, setup) in [
      ("editor-min", NSSize(width: 780, height: 420), { $0.toggleBackgrounds() }),
      ("editor", NSSize(width: 1080, height: 720), { $0.toggleBackgrounds() }),
      ("editor-crop", NSSize(width: 780, height: 420), { $0.setTool(.crop) }),
    ] as [(String, NSSize, (ShotSession) -> Void)] {
      let session = ShotSession(image: image)
      session.setBackground("silk")
      setup(session)
      let host = NSHostingView(rootView: ShotEditor(session: session))
      let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.setContentSize(size)
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(300))
      XCTAssertEqual(host.frame.size, size, "The editor fits its minimum window")
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      try write(try XCTUnwrap(rep.cgImage), "\(name).png")
      window.close()
    }
  }

  // MARK: Helpers

  private func render(_ backdrop: ShotBackdrop) throws -> CGImage {
    let source = try makeSource()
    let document = ShotDocument(
      crop: CGRect(x: 0, y: 0, width: source.width, height: source.height), backdrop: backdrop)
    return try XCTUnwrap(ShotRenderer.render(source, document: document))
  }

  private func makeSource() throws -> CGImage {
    var bytes: [UInt8] = []
    for y in 0..<40 { for x in 0..<60 { bytes += [UInt8(x * 4), UInt8(y * 6), 200, 255] } }
    let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
    return try XCTUnwrap(
      CGImage(
        width: 60, height: 40, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 240,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
  }

  private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 4)
    let one = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
    let context = try XCTUnwrap(
      CGContext(
        data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return bytes
  }
}

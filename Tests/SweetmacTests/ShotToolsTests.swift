import AppKit
import SwiftUI
import XCTest

@testable import Sweetmac

final class ShotToolsTests: XCTestCase {
  func testZoomKeepsCenterAndStaysOnScreen() {
    let visible = CGRect(x: 0, y: 0, width: 1000, height: 500)
    let size = CGSize(width: 400, height: 300)
    let zoomed = ShotViewport(
      visible: visible, in: size, pixelsPerPoint: 2, zoom: 4, center: CGPoint(x: 500, y: 250))
    XCTAssertEqual(zoomed.toView(CGPoint(x: 500, y: 250)), CGPoint(x: 200, y: 150))
    let corner = ShotViewport(
      visible: visible, in: size, pixelsPerPoint: 2, zoom: 4, center: CGPoint(x: -900, y: 900))
    XCTAssertEqual(corner.frame.minX, 28, "The edge can't be dragged past the margin")
    XCTAssertEqual(corner.frame.maxY, 272)
  }

  func testPixelReadoutAndMeasuredSpan() throws {
    let image = try picture(100, 60) { context in
      context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
      context.fill(CGRect(x: 20, y: 10, width: 50, height: 30))
    }
    XCTAssertEqual(ShotPixels.hex(at: CGPoint(x: 20, y: 10), in: image), "#FF0000")
    XCTAssertEqual(ShotPixels.hex(at: CGPoint(x: 19, y: 10), in: image), "#FFFFFF")
    XCTAssertNil(ShotPixels.hex(at: CGPoint(x: 100, y: 0), in: image))
    XCTAssertEqual(ShotPixels.span(at: CGPoint(x: 40, y: 20), horizontal: true, in: image), 20...70)
    XCTAssertEqual(ShotPixels.span(at: CGPoint(x: 40, y: 20), horizontal: false, in: image), 10...40)
  }

  func testEraseAndBlurAndLensNeverShowCoveredPixels() throws {
    // A black secret on white.
    let image = try picture(200, 100) { context in
      context.setFillColor(CGColor(gray: 0, alpha: 1))
      context.fill(CGRect(x: 30, y: 30, width: 20, height: 20))
    }
    var erase = mark(.pixelate, 25, 25, 55, 55)
    erase.hide = .erase
    var lens = mark(.magnify, 40, 40, 52, 40)
    lens.lens = CGSize(width: 100, height: 0)
    var document = ShotDocument(crop: CGRect(x: 0, y: 0, width: 200, height: 100))
    for cover in [erase, mark(.redact, 25, 25, 55, 55)] {
      document.marks = [cover, lens]
      let output = try XCTUnwrap(ShotRenderer.render(image, document: document))
      let expected = cover.kind == .redact ? "#000000" : "#FFFFFF"
      for x in [40.0, 140.0] {
        XCTAssertEqual(ShotPixels.hex(at: CGPoint(x: x, y: 40), in: output), expected)
      }
    }
    var blur = mark(.pixelate, 20, 20, 80, 80)
    blur.hide = .blur
    document.marks = [blur]
    let output = try XCTUnwrap(ShotRenderer.render(image, document: document))
    XCTAssertNotEqual(ShotPixels.hex(at: CGPoint(x: 31, y: 31), in: output), "#000000")
  }

  func testSensitiveText() {
    let text = "mail ana@example.com card 4242 4242 4242 4242 key sk-live_abcdef123456 ok"
    XCTAssertEqual(
      ShotRecognition.sensitive(in: text).map { String(text[$0]).trimmingCharacters(in: .whitespaces) }
        .filter { !$0.allSatisfy { $0.isNumber || $0 == " " } }.sorted(),
      ["ana@example.com", "sk-live_abcdef123456"])
    XCTAssertFalse(ShotRecognition.sensitive(in: "card 4242 4242 4242 4242").isEmpty)
    XCTAssertTrue(ShotRecognition.sensitive(in: "Meet at nine on Friday").isEmpty)
  }

  @MainActor func testToolOptionsAreRememberedPerTool() throws {
    let name = "ShotToolsTests"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let image = NSImage(cgImage: try picture(100, 60) { _ in }, size: NSSize(width: 100, height: 60))
    let first = ShotSession(image: image, defaults: defaults)
    first.setColor(.blue)
    first.setSize(.large)
    first.setTool(.rectangle)
    XCTAssertEqual(first.currentColor, .red)
    first.setStyle { $0.oval = true }
    let second = ShotSession(image: image, defaults: defaults)
    XCTAssertEqual([second.style.color.rawValue, "\(second.size)"], ["blue", "large"])
    second.setTool(.rectangle)
    XCTAssertTrue(second.style.oval)
    XCTAssertEqual(second.newMark(at: .zero)?.oval, true)
  }

  @MainActor func testKeysFinishNudgeMeasureAndGuardClose() throws {
    _ = NSApplication.shared
    let image = NSImage(cgImage: try picture(200, 100) { _ in }, size: NSSize(width: 200, height: 100))
    let session = ShotSession(image: image)
    let canvas = ShotCanvasView(session: session)
    canvas.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
    var finished = 0
    var closed = 0
    session.finish = { finished += 1 }
    session.closeWindow = { closed += 1 }
    func press(_ code: UInt16, _ characters: String = "") throws {
      canvas.keyDown(
        with: try XCTUnwrap(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code)))
    }
    try press(36)
    XCTAssertEqual(finished, 1)
    try press(32, "u")
    XCTAssertEqual(session.tool, .ruler)
    session.pointer.point = CGPoint(x: 10, y: 10)
    try press(124)
    XCTAssertEqual(session.document.marks.first?.measurement, "200 px")
    session.selection = session.document.marks.first?.id
    try press(125)
    XCTAssertEqual(session.document.marks.first?.start.y, 11.5)
    try press(53)  // Deselects first.
    try press(53)
    XCTAssertEqual(closed, 0, "Unsaved edits take a second Escape")
    try press(53)
    XCTAssertEqual(closed, 1)
    canvas.zoom(to: 8)
    XCTAssertEqual(canvas.viewport.zoom, 8)
    canvas.zoom(to: nil)
    XCTAssertNil(session.zoom)
  }

  @MainActor func testEditorWindowFitsTheImageAndScreen() {
    let screen = NSSize(width: 1500, height: 900)
    XCTAssertEqual(
      ScreenshotController.editorSize(NSSize(width: 300, height: 200), on: screen),
      NSSize(width: 820, height: 500))
    XCTAssertEqual(
      ScreenshotController.editorSize(NSSize(width: 1000, height: 600), on: screen),
      NSSize(width: 1056, height: 767))
    XCTAssertEqual(
      ScreenshotController.editorSize(NSSize(width: 3000, height: 2000), on: screen),
      NSSize(width: 1350, height: 810))
  }

  /// Set SHOT_RENDER to a folder to look at the editor.
  @MainActor func testRenderEditor() async throws {
    guard let path = ProcessInfo.processInfo.environment["SHOT_RENDER"] else {
      throw XCTSkip("Set SHOT_RENDER to render the editor")
    }
    _ = NSApplication.shared
    let folder = URL(fileURLWithPath: path)
    let source = try picture(1800, 1100) { context in
      context.setFillColor(CGColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 1800, height: 1100))
      context.setFillColor(CGColor(gray: 1, alpha: 1))
      context.fill(CGRect(x: 100, y: 100, width: 1100, height: 800))
      context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.9, alpha: 1))
      context.fill(CGRect(x: 160, y: 760, width: 320, height: 90))
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
      for (index, line) in [
        "Account settings", "Email: ana@example.com", "Phone: +1 415 555 0134",
        "API key: sk-live_9f8a7b6c5d4e3f2a", "Meet at the ferry terminal at nine.",
      ].enumerated() {
        NSAttributedString(
          string: line,
          attributes: [.font: NSFont.systemFont(ofSize: index == 0 ? 56 : 36), .foregroundColor: NSColor.black]
        ).draw(at: CGPoint(x: 160, y: 160 + index * 110))
      }
    }
    let image = NSImage(cgImage: source, size: NSSize(width: 900, height: 550))

    let session = ShotSession(image: image)
    await session.hideSensitive()?.value
    func add(_ tool: ShotTool, _ a: CGPoint, _ b: CGPoint, _ change: (inout ShotMark) -> Void = { _ in }) {
      session.setTool(tool)
      var mark = session.newMark(at: a)!
      mark.end = b
      change(&mark)
      var next = session.history.present
      next.marks.append(session.fitted(mark))
      session.commit(next)
    }
    add(.rectangle, CGPoint(x: 140, y: 740), CGPoint(x: 500, y: 870)) { $0.oval = true }
    add(.arrow, CGPoint(x: 900, y: 880), CGPoint(x: 520, y: 800)) { $0.bend = CGSize(width: 0, height: 90) }
    add(.arrow, CGPoint(x: 1500, y: 150), CGPoint(x: 1240, y: 300)) { $0.arrow = .double }
    add(.magnify, CGPoint(x: 260, y: 605), CGPoint(x: 340, y: 605)) { $0.lens = CGSize(width: 1100, height: 0) }
    add(.text, CGPoint(x: 700, y: 180), CGPoint(x: 700, y: 180)) { $0.text = "Look here"; $0.filled = true }
    add(.step, CGPoint(x: 120, y: 190), CGPoint(x: 120, y: 190))
    add(.pen, CGPoint(x: 1300, y: 900), CGPoint(x: 1700, y: 950)) {
      $0.points = [CGPoint(x: 1300, y: 900), CGPoint(x: 1400, y: 980), CGPoint(x: 1500, y: 890), CGPoint(x: 1700, y: 950)]
    }
    add(.ruler, CGPoint(x: 100, y: 960), CGPoint(x: 1200, y: 960))

    func shoot(_ name: String, _ size: NSSize, dark: Bool = false) async throws {
      let host = NSHostingView(rootView: ShotEditor(session: session))
      let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.contentView = host
      window.setContentSize(size)
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(400))
      XCTAssertEqual(host.frame.size, size)
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        .write(to: folder.appendingPathComponent("\(name).png"))
      window.close()
    }
    session.setTool(.arrow)
    session.selection = session.document.marks.first { $0.kind == .arrow }?.id
    session.pointer.point = CGPoint(x: 200, y: 780)
    session.pointer.hex = "#3366E6"
    try await shoot("editor", NSSize(width: 1000, height: 720))
    session.selection = nil
    session.setTool(.pixelate)
    session.toggleBackgrounds()
    session.setBackground("silk")
    try await shoot("background-dark", NSSize(width: 1000, height: 640), dark: true)
    session.toggleBackgrounds()
    session.setBackground(nil)
    session.setTool(.crop)
    try await shoot("min-crop", NSSize(width: 780, height: 420))
    session.cancelCrop()
    session.setTool(.ruler)
    session.zoom = 2
    session.center = CGPoint(x: 330, y: 800)
    session.pointer.point = CGPoint(x: 300, y: 780)
    try await shoot("min-zoom", NSSize(width: 780, height: 420))
  }

  private func mark(
    _ kind: ShotMark.Kind, _ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat
  ) -> ShotMark {
    ShotMark(kind: kind, start: CGPoint(x: x0, y: y0), end: CGPoint(x: x1, y: y1))
  }

  /// A white picture drawn with a top-left origin.
  private func picture(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) throws -> CGImage {
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    draw(context)
    NSGraphicsContext.current = nil
    return try XCTUnwrap(context.makeImage())
  }
}

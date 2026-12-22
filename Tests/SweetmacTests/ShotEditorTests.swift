import AppKit
import XCTest

@testable import Sweetmac

final class ShotEditorTests: XCTestCase {
  // MARK: Rendering

  func testUneditedExportReturnsSourcePixels() throws {
    let source = try makeSource(width: 40, height: 30)
    let output = try XCTUnwrap(ShotRenderer.render(source, document: document(source)))
    XCTAssertTrue(output === source)
  }

  func testMarksKeepResolutionOrientationAndUntouchedPixels() throws {
    let source = try makeSource(width: 40, height: 30)
    var edited = document(source)
    edited.marks = [mark(.redact, 10, 10, 20, 20)]
    let output = try XCTUnwrap(ShotRenderer.render(source, document: edited))
    XCTAssertEqual([output.width, output.height], [40, 30])
    XCTAssertEqual(output.colorSpace?.name, source.colorSpace?.name)
    for (x, y) in [(0, 0), (39, 0), (0, 29), (39, 29), (9, 10), (20, 19)] {
      XCTAssertEqual(try pixel(output, x, y), try pixel(source, x, y), "\(x),\(y)")
    }
  }

  func testRedactionIsOpaqueAcrossPartialPixels() throws {
    let source = try makeSource(width: 40, height: 30)
    var edited = document(source)
    // Drawn backwards with fractional corners: covers x 10..<21, y 5..<13.
    edited.marks = [mark(.redact, 20.4, 12.6, 10.7, 5.3)]
    let output = try XCTUnwrap(ShotRenderer.render(source, document: edited))
    for y in 5..<13 {
      for x in 10..<21 { XCTAssertEqual(try pixel(output, x, y), [0, 0, 0, 255], "\(x),\(y)") }
    }
    XCTAssertEqual(try pixel(output, 21, 8), try pixel(source, 21, 8))
    XCTAssertEqual(try pixel(output, 15, 13), try pixel(source, 15, 13))
  }

  func testCropKeepsExactPixelsAndMarkPositions() throws {
    let source = try makeSource(width: 40, height: 30)
    var edited = document(source)
    edited.crop = CGRect(x: 8, y: 6, width: 20, height: 12)
    let plain = try XCTUnwrap(ShotRenderer.render(source, document: edited))
    edited.marks = [mark(.redact, 10, 10, 14, 14)]
    let marked = try XCTUnwrap(ShotRenderer.render(source, document: edited))
    for output in [plain, marked] {
      XCTAssertEqual([output.width, output.height], [20, 12])
      XCTAssertEqual(try pixel(output, 0, 0), try pixel(source, 8, 6))
      XCTAssertEqual(try pixel(output, 19, 11), try pixel(source, 27, 17))
    }
    XCTAssertEqual(try pixel(marked, 2, 4), [0, 0, 0, 255])
    XCTAssertEqual(try pixel(marked, 6, 4), try pixel(source, 14, 10))
  }

  func testArrowRectangleAndTextDraw() throws {
    let source = try makeSource(width: 200, height: 120)
    var edited = document(source)
    edited.marks = [mark(.arrow, 10, 20, 100, 20), mark(.rectangle, 20, 50, 80, 100)]
    edited.marks[0].color = .blue
    var text = mark(.text, 110, 40, 110, 40)
    text.text = "■■"
    text.color = .green
    edited.marks.append(text)
    let output = try XCTUnwrap(ShotRenderer.render(source, document: edited))
    XCTAssertEqual(try pixel(output, 85, 20), rgba(.blue))
    XCTAssertEqual(try pixel(output, 20, 75), rgba(.red))
    XCTAssertEqual(try pixel(output, 50, 75), try pixel(source, 50, 75), "Rectangle stays hollow")
    var found = false
    for y in 40..<80 where !found {
      for x in 110..<190 where try pixel(output, x, y) == rgba(.green) { found = true }
    }
    XCTAssertTrue(found, "Text draws below and right of its origin")
  }

  // MARK: Geometry

  func testArrowTipLandsOnEndAtAnyLength() {
    for end in [CGPoint(x: 90, y: 60), CGPoint(x: 12, y: 21), CGPoint(x: -40, y: 20)] {
      let start = CGPoint(x: 10, y: 20)
      let path = ShotGeometry.arrow(from: start, to: end, width: 6)
      XCTAssertTrue(path.boundingBox.insetBy(dx: -0.01, dy: -0.01).contains(end))
      XCTAssertTrue(
        path.contains(CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)))
    }
    XCTAssertTrue(ShotGeometry.arrow(from: .zero, to: .zero, width: 6).isEmpty)
  }

  func testViewportFitsRoundTripsAndNeverUpscales() {
    let visible = CGRect(x: 100, y: 50, width: 2000, height: 1000)
    let fitted = ShotViewport(
      visible: visible, in: CGSize(width: 800, height: 600), pixelsPerPoint: 2)
    XCTAssertTrue(CGRect(x: 0, y: 0, width: 800, height: 600).contains(fitted.frame))
    let point = CGPoint(x: 640, y: 333)
    let back = fitted.toImage(fitted.toView(point))
    XCTAssertEqual(back.x, point.x, accuracy: 0.001)
    XCTAssertEqual(back.y, point.y, accuracy: 0.001)
    let small = ShotViewport(
      visible: CGRect(x: 0, y: 0, width: 200, height: 100), in: CGSize(width: 800, height: 600),
      pixelsPerPoint: 2)
    XCTAssertEqual(small.zoom, 0.5)
  }

  func testConstraintsAndCropGeometry() {
    XCTAssertEqual(
      ShotGeometry.square(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 0, y: 40)),
      CGPoint(x: 0, y: 20))
    let snapped = ShotGeometry.snapAngle(from: .zero, to: CGPoint(x: 100, y: 8))
    XCTAssertEqual(snapped.y, 0, accuracy: 0.001)

    let bounds = CGRect(x: 0, y: 0, width: 100, height: 80)
    XCTAssertNil(ShotGeometry.cropRect(CGRect(x: 200, y: 0, width: 5, height: 5), in: bounds))
    XCTAssertEqual(
      ShotGeometry.cropRect(CGRect(x: 90.5, y: 70.5, width: 50, height: 50), in: bounds),
      CGRect(x: 90, y: 70, width: 10, height: 10))

    let crop = CGRect(x: 20, y: 20, width: 40, height: 30)
    XCTAssertEqual(
      ShotGeometry.edge(at: CGPoint(x: 61, y: 49), of: crop, tolerance: 4), ShotEdge(x: 1, y: 1))
    XCTAssertEqual(
      ShotGeometry.edge(at: CGPoint(x: 40, y: 19), of: crop, tolerance: 4), ShotEdge(x: 0, y: -1))
    XCTAssertNil(ShotGeometry.edge(at: CGPoint(x: 40, y: 35), of: crop, tolerance: 4))
    XCTAssertEqual(
      ShotGeometry.resize(crop, edge: ShotEdge(x: -1, y: 0), to: CGPoint(x: 70, y: 0)),
      CGRect(x: 60, y: 20, width: 10, height: 30), "Dragging past the far side flips the rect")
    XCTAssertEqual(
      ShotGeometry.move(crop, by: CGSize(width: 900, height: -900), in: bounds),
      CGRect(x: 60, y: 0, width: 40, height: 30))
  }

  func testHitTestingPrefersTopMarkAndHollowRectangles() {
    let box = mark(.rectangle, 0, 0, 100, 100)
    let cover = mark(.redact, 40, 40, 60, 60)
    var edited = ShotDocument(crop: CGRect(x: 0, y: 0, width: 200, height: 200))
    edited.marks = [box, cover, mark(.arrow, 0, 150, 100, 150)]
    XCTAssertEqual(edited.mark(at: CGPoint(x: 50, y: 50), tolerance: 4)?.id, cover.id)
    XCTAssertEqual(edited.mark(at: CGPoint(x: 1, y: 50), tolerance: 4)?.id, box.id)
    XCTAssertNil(edited.mark(at: CGPoint(x: 25, y: 25), tolerance: 4))
    XCTAssertEqual(edited.mark(at: CGPoint(x: 50, y: 154), tolerance: 4)?.kind, .arrow)
  }

  // MARK: Session

  func testHistoryBranches() {
    var history = ShotHistory(ShotDocument(crop: .zero))
    let first = ShotDocument(marks: [mark(.arrow, 0, 0, 1, 1)], crop: .zero)
    history.commit(first)
    history.commit(first)
    history.undo()
    XCTAssertFalse(history.canUndo, "An unchanged commit adds no step")
    history.redo()
    XCTAssertEqual(history.present, first)
    history.undo()
    history.commit(ShotDocument(marks: [mark(.redact, 0, 0, 1, 1)], crop: .zero))
    XCTAssertFalse(history.canRedo)
  }

  @MainActor func testRetinaExportKeepsPixelsAndPointSize() async throws {
    let source = try makeSource(width: 80, height: 60)
    let session = ShotSession(
      image: NSImage(cgImage: source, size: NSSize(width: 40, height: 30)))
    XCTAssertEqual(session.pixelsPerPoint, 2)
    session.setTool(.crop)
    session.pendingCrop = CGRect(x: 10, y: 10, width: 50, height: 40)
    let image = try XCTUnwrap(session.export())
    XCTAssertEqual(image.size, NSSize(width: 25, height: 20))
    let output = try XCTUnwrap(ShotRenderer.bitmap(from: image))
    XCTAssertEqual([output.width, output.height], [50, 40])
    XCTAssertEqual(session.tool, .arrow, "Exporting applies the pending crop")
    let saved = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    XCTAssertEqual([saved.pixelsWide, saved.pixelsHigh], [50, 40])
    session.undo()
    XCTAssertEqual(session.document.crop, session.bounds)
  }

  @MainActor func testStrokeScalesWithCapture() async throws {
    let small = ShotSession(
      image: NSImage(cgImage: try makeSource(width: 200, height: 100), size: NSSize(width: 100, height: 50)))
    XCTAssertEqual(small.strokeWidth, 10, "Retina captures double the stroke")
    let context = try XCTUnwrap(
      ShotRenderer.makeContext(like: try XCTUnwrap(small.source), size: CGSize(width: 4000, height: 10)))
    let wide = ShotSession(
      image: NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: NSSize(width: 4000, height: 10)))
    XCTAssertEqual(wide.strokeWidth, 20, "Large captures stay legible when fitted to the window")
  }

  @MainActor func testCanvasDrawsSelectsMovesAndDeletes() async throws {
    let (session, canvas, window) = try makeCanvas()
    defer { window.close() }
    try drag(canvas, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 120, y: 60))
    let arrow = try XCTUnwrap(session.document.marks.first)
    XCTAssertEqual(arrow.kind, .arrow)
    XCTAssertEqual(arrow.end.x, 120, accuracy: 1)
    XCTAssertEqual(arrow.end.y, 60, accuracy: 1)

    try drag(canvas, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 21, y: 20))
    XCTAssertEqual(session.document.marks.count, 1, "A click doesn't leave a stray mark")

    session.setTool(.select)
    try drag(canvas, from: CGPoint(x: 70, y: 40), to: CGPoint(x: 80, y: 50))
    let moved = try XCTUnwrap(session.document.marks.first)
    XCTAssertEqual(moved.start.x, arrow.start.x + 10, accuracy: 1)
    XCTAssertEqual(session.selection, arrow.id)
    session.deleteSelection()
    XCTAssertTrue(session.document.marks.isEmpty)
    session.undo()
    session.undo()
    XCTAssertEqual(session.document.marks, [arrow])
  }

  @MainActor func testCanvasTextCommitsOnExport() async throws {
    let (session, canvas, window) = try makeCanvas()
    defer { window.close() }
    session.setTool(.text)
    try drag(canvas, from: CGPoint(x: 40, y: 60), to: CGPoint(x: 40, y: 60))
    let field = try XCTUnwrap(canvas.subviews.first as? NSTextField)
    field.stringValue = "Look here"
    XCTAssertNotNil(session.export())
    XCTAssertEqual(session.document.marks.map(\.text), ["Look here"])
    XCTAssertTrue(canvas.subviews.isEmpty)
    XCTAssertNil(session.editing)
  }

  // MARK: Newer tools

  func testPixelateHidesSourceAndOnlyTouchesItsArea() throws {
    let source = try makeSource(width: 60, height: 40)
    var edited = document(source)
    var blocks = mark(.pixelate, 10, 10, 34, 34)
    blocks.width = 5  // 12-pixel blocks
    edited.marks = [blocks]
    let output = try XCTUnwrap(ShotRenderer.render(source, document: edited))
    let first = try pixel(output, 10, 10)
    XCTAssertEqual(try pixel(output, 21, 21), first, "A block is one flat color")
    XCTAssertNotEqual(try pixel(output, 22, 10), first)
    XCTAssertEqual(Int(first[0]), 15, accuracy: 3, "Blocks average the area they cover")
    XCTAssertEqual(Int(first[1]), 15, accuracy: 3, "Blocks stay upright")
    for (x, y) in [(9, 10), (34, 20), (20, 9), (20, 34)] {
      XCTAssertEqual(try pixel(output, x, y), try pixel(source, x, y))
    }
  }

  func testRedactionCoversEarlierMarksAndPixelation() throws {
    let source = try makeSource(width: 60, height: 40)
    var edited = document(source)
    edited.marks = [
      mark(.line, 0, 20, 59, 20), mark(.redact, 10, 10, 40, 30), mark(.pixelate, 0, 0, 60, 40),
      mark(.spotlight, 10, 10, 40, 30),
    ]
    let output = try XCTUnwrap(ShotRenderer.render(source, document: edited))
    XCTAssertEqual(try pixel(output, 25, 20), [0, 0, 0, 255])
  }

  func testSpotlightsDimEverythingElseOnce() throws {
    let source = try makeSource(width: 100, height: 60)
    var edited = document(source)
    edited.marks = [mark(.spotlight, 10, 10, 50, 40), mark(.spotlight, 30, 20, 80, 50)]
    let output = try XCTUnwrap(ShotRenderer.render(source, document: edited))
    for (x, y) in [(20, 25), (40, 30), (70, 35)] {
      XCTAssertEqual(try pixel(output, x, y), try pixel(source, x, y), "\(x),\(y)")
    }
    XCTAssertEqual(Int(try pixel(output, 95, 5)[2]), 80, accuracy: 2)
  }

  func testLineStepAndHighlightDraw() throws {
    let source = try makeSource(width: 200, height: 120)
    var edited = document(source)
    var step = mark(.step, 100, 80, 100, 80)
    step.color = .blue
    edited.marks = [mark(.line, 20, 20, 90, 20), step, mark(.highlight, 140, 20, 180, 60)]
    edited.marks[2].color = .yellow
    let output = try XCTUnwrap(ShotRenderer.render(source, document: edited))
    XCTAssertEqual(try pixel(output, 50, 20), rgba(.red))
    XCTAssertEqual(try pixel(output, 100 - 12, 80), rgba(.blue))
    let tinted = try pixel(output, 160, 40)
    XCTAssertEqual(Int(tinted[0]), 160, accuracy: 2, "Yellow leaves red alone")
    XCTAssertEqual(Int(tinted[2]), 120, accuracy: 3, "and tints blue without hiding it")
  }

  func testHighlightSnapsToTextLines() {
    let lines = [
      CGRect(x: 10, y: 10, width: 100, height: 10), CGRect(x: 10, y: 30, width: 60, height: 10),
      CGRect(x: 10, y: 50, width: 100, height: 10),
    ]
    let hits = ShotGeometry.textLines(lines, in: CGRect(x: 40, y: 12, width: 100, height: 27))
    XCTAssertEqual(hits.count, 2)
    XCTAssertEqual(hits[0].minX, 40, accuracy: 2)
    XCTAssertEqual(hits[1].maxX, 70, accuracy: 2)
    XCTAssertEqual(hits[1].midY, 35)
  }

  @MainActor func testStepsCountUpAndRenumber() async throws {
    let (session, canvas, window) = try makeCanvas()
    defer { window.close() }
    session.setTool(.step)
    for x in [30, 80, 130] {
      try drag(canvas, from: CGPoint(x: x, y: 60), to: CGPoint(x: x, y: 60))
    }
    XCTAssertEqual(session.document.marks.map(\.number), [1, 2, 3])
    session.setTool(.select)
    try drag(canvas, from: CGPoint(x: 80, y: 60), to: CGPoint(x: 80, y: 60))
    session.deleteSelection()
    XCTAssertEqual(session.document.marks.map(\.number), [1, 2])
    session.undo()
    XCTAssertEqual(session.document.marks.map(\.number), [1, 2, 3])
  }

  @MainActor func testEveryDrawingToolMakesItsOwnMark() async throws {
    let (session, canvas, window) = try makeCanvas()
    defer { window.close() }
    for tool in [ShotTool.line, .highlight, .spotlight, .pixelate] {
      session.setTool(tool)
      try drag(canvas, from: CGPoint(x: 20, y: 40), to: CGPoint(x: 120, y: 42))
    }
    let marks = session.document.marks
    XCTAssertEqual(marks.map(\.kind), [.line, .highlight, .spotlight, .pixelate])
    XCTAssertEqual(marks[0].start.y, marks[0].end.y, "Nearly level lines straighten")
    XCTAssertEqual(marks[1].color, .yellow)
    XCTAssertEqual(marks[0].color, .red)
  }

  func testRatioResizeStaysInBoundsAndHoldsTheAnchor() {
    let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
    let crop = CGRect(x: 20, y: 20, width: 40, height: 40)
    let corner = ShotGeometry.resize(
      crop, edge: ShotEdge(x: 1, y: 1), to: CGPoint(x: 400, y: 50), ratio: 1, in: bounds)
    XCTAssertEqual(corner, CGRect(x: 20, y: 20, width: 80, height: 80))
    let side = ShotGeometry.resize(
      crop, edge: ShotEdge(x: -1, y: 0), to: CGPoint(x: 0, y: 0), ratio: 2, in: bounds)
    XCTAssertEqual(side, CGRect(x: 0, y: 25, width: 60, height: 30))
    XCTAssertEqual(
      ShotGeometry.fit(16.0 / 9, in: CGRect(x: 0, y: 0, width: 160, height: 100)),
      CGRect(x: 0, y: 5, width: 160, height: 90))
  }

  @MainActor func testExactCropSizeAndResizedExport() async throws {
    let source = try makeSource(width: 200, height: 100)
    let session = ShotSession(
      image: NSImage(cgImage: source, size: NSSize(width: 100, height: 50)))
    session.setTool(.crop)
    session.setCropRatio(1)
    XCTAssertEqual(session.pendingCrop, CGRect(x: 50, y: 0, width: 100, height: 100))
    session.setCropSize(width: 80)
    XCTAssertEqual(session.pendingCrop?.size, CGSize(width: 80, height: 80))
    session.setCropSize(height: 900)
    XCTAssertEqual(session.pendingCrop?.size, CGSize(width: 100, height: 100))
    session.applyCrop()
    session.setScale(0.5)
    XCTAssertEqual(session.outputSize, CGSize(width: 50, height: 50))
    let image = try XCTUnwrap(session.export())
    let output = try XCTUnwrap(ShotRenderer.bitmap(from: image))
    XCTAssertEqual([output.width, output.height], [50, 50])
    XCTAssertEqual(image.size, NSSize(width: 25, height: 25))
    session.undo()
    XCTAssertEqual(session.document.scale, 1)
  }

  // MARK: Helpers

  @MainActor private func makeCanvas() throws -> (ShotSession, ShotCanvasView, NSWindow) {
    _ = NSApplication.shared
    let source = try makeSource(width: 200, height: 120)
    let session = ShotSession(
      image: NSImage(cgImage: source, size: NSSize(width: 200, height: 120)))
    let canvas = ShotCanvasView(session: session)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = canvas
    return (session, canvas, window)
  }

  @MainActor private func drag(
    _ canvas: ShotCanvasView, from: CGPoint, to: CGPoint
  ) throws {
    func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: canvas.convert(canvas.viewport.toView(point), to: nil),
          modifierFlags: [], timestamp: 0, windowNumber: canvas.window?.windowNumber ?? 0,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    canvas.mouseDown(with: try event(.leftMouseDown, from))
    if from != to { canvas.mouseDragged(with: try event(.leftMouseDragged, to)) }
    canvas.mouseUp(with: try event(.leftMouseUp, to))
  }

  private func mark(
    _ kind: ShotMark.Kind, _ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat
  ) -> ShotMark {
    ShotMark(kind: kind, start: CGPoint(x: x0, y: y0), end: CGPoint(x: x1, y: y1))
  }

  private func document(_ image: CGImage) -> ShotDocument {
    ShotDocument(crop: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  }

  private func rgba(_ color: ShotColor) -> [UInt8] {
    let c = color.nsColor
    return [c.redComponent, c.greenComponent, c.blueComponent, 1].map { UInt8(($0 * 255).rounded()) }
  }

  /// Every pixel encodes its own top-left coordinates, so flips and shifts can't go unnoticed.
  private func makeSource(width: Int, height: Int) throws -> CGImage {
    var bytes: [UInt8] = []
    for y in 0..<height {
      for x in 0..<width { bytes += [UInt8(x), UInt8(y), 200, 255] }
    }
    let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
    return try XCTUnwrap(
      CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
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

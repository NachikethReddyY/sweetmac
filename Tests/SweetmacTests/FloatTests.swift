import SwiftUI
import XCTest

@testable import Sweetmac

final class FloatTests: XCTestCase {
  func testZoomKeepsThePointedSpotAndShape() {
    let zoomed = FloatCrop.zoom(FloatCrop.whole, by: 2, at: CGPoint(x: 1, y: 0))
    XCTAssertEqual(zoomed, CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
    XCTAssertEqual(FloatCrop.zoom(zoomed, by: 0.1, at: .zero), FloatCrop.whole)
    let strip = FloatCrop.zoom(CGRect(x: 0, y: 0, width: 0.8, height: 0.2), by: 100, at: .zero)
    XCTAssertEqual(strip.width / strip.height, 4, accuracy: 0.001)
    XCTAssertEqual(strip.height, 0.1, accuracy: 0.001)
  }

  private func frames(_ changes: [CGRect], width: Int = 160, height: Int = 100) -> [[UInt8]] {
    var after = [UInt8](repeating: 40, count: width * height)
    let before = after
    for rect in changes {
      for y in Int(rect.minY)..<Int(rect.maxY) { for x in Int(rect.minX)..<Int(rect.maxX) { after[y * width + x] = 200 } }
    }
    return [before, after]
  }

  func testFindsTheMovingVideoAndIgnoresSmallThings() throws {
    // A video, with a spinner and a cursor elsewhere.
    let found = try XCTUnwrap(
      FloatVideo.find(
        frames([
          CGRect(x: 16, y: 20, width: 96, height: 56), CGRect(x: 140, y: 4, width: 8, height: 8),
          CGRect(x: 4, y: 90, width: 2, height: 8),
        ]), width: 160, height: 100))
    XCTAssertEqual(found, CGRect(x: 0.1, y: 0.2, width: 0.6, height: 0.56))
  }

  func testStillPatchesDoNotSplitAVideo() throws {
    let found = try XCTUnwrap(
      FloatVideo.find(
        frames([CGRect(x: 16, y: 20, width: 40, height: 56), CGRect(x: 60, y: 20, width: 40, height: 56)]),
        width: 160, height: 100))
    XCTAssertEqual(found, CGRect(x: 0.1, y: 0.2, width: 0.525, height: 0.56))
  }

  func testNoVideoWhenStillOrOnlySlivers() {
    XCTAssertNil(FloatVideo.find(frames([]), width: 160, height: 100))
    XCTAssertNil(FloatVideo.find(frames([CGRect(x: 8, y: 8, width: 8, height: 12)]), width: 160, height: 100))
    XCTAssertNil(FloatVideo.find(frames([CGRect(x: 0, y: 8, width: 160, height: 12)]), width: 160, height: 100))
  }

  func testGreyKeepsTheTopRowFirst() throws {
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    // White along the top; contexts count up from the bottom.
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 2, width: 4, height: 2))
    let grey = try XCTUnwrap(FloatVideo.grey(try XCTUnwrap(context.makeImage()), width: 4, height: 4))
    XCTAssertGreaterThan(grey[0], 200)
    XCTAssertLessThan(grey[15], 50)
  }

  func testPanStaysInside() {
    let crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
    XCTAssertEqual(FloatCrop.pan(crop, by: CGSize(width: 1, height: -1)), crop)
    XCTAssertEqual(FloatCrop.pan(crop, by: CGSize(width: -0.5, height: 0.5)).origin, CGPoint(x: 0.25, y: 0.25))
  }

  /// The crop counts from the top; this checks the picture really shows that end.
  @MainActor func testCropShowsTheTopOfThePicture() throws {
    guard let path = ProcessInfo.processInfo.environment["FLOAT_CAPTURE"] else {
      throw XCTSkip("Set FLOAT_CAPTURE to a folder to capture a cropped picture.")
    }
    _ = NSApplication.shared
    let properties: [IOSurfacePropertyKey: Any] = [.width: 200, .height: 200, .bytesPerElement: 4, .pixelFormat: 0x4247_5241]
    let surface = try XCTUnwrap(IOSurface(properties: properties))
    surface.lock(options: [], seed: nil)
    let pixels = surface.baseAddress.assumingMemoryBound(to: UInt32.self)
    let row = surface.bytesPerRow / 4
    // Red on top, blue underneath.
    for y in 0..<200 { for x in 0..<200 { pixels[y * row + x] = y < 100 ? 0xFFFF_0000 : 0xFF00_00FF } }
    surface.unlock(options: [], seed: nil)
    let view = FloatView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    view.show(surface: surface)
    view.show(crop: CGRect(x: 0, y: 0, width: 1, height: 0.5))
    window.center()
    window.orderFrontRegardless()
    RunLoop.current.run(until: Date().addingTimeInterval(1))
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    process.arguments = ["-x", "-o", "-l", String(window.windowNumber), path + "/float.png"]
    try process.run()
    process.waitUntilExit()
    window.close()
  }
}

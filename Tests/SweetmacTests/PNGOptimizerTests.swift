import ImageIO
import XCTest

@testable import Sweetmac

final class PNGOptimizerTests: XCTestCase {
  private func context(_ width: Int, _ height: Int, _ space: CFString = CGColorSpace.sRGB) throws -> CGContext {
    try XCTUnwrap(CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: try XCTUnwrap(CGColorSpace(name: space)),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  }

  private func pixels(_ image: CGImage) throws -> [UInt8] {
    let copy = try context(image.width, image.height)
    copy.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = try XCTUnwrap(copy.data).assumingMemoryBound(to: UInt8.self)
    return Array(UnsafeBufferPointer(start: data, count: image.width * image.height * 4))
  }

  private func decode(_ data: Data) throws -> (CGImage, [CFString: Any]) {
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    return (
      try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)),
      try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]))
  }

  func testFewColorsAreLosslessAndKeepTransparencyProfileAndSize() throws {
    let canvas = try context(120, 80, CGColorSpace.displayP3)
    canvas.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    canvas.fill(CGRect(x: 0, y: 0, width: 60, height: 80))
    canvas.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 0.5))
    canvas.fill(CGRect(x: 60, y: 0, width: 30, height: 80))
    let image = try XCTUnwrap(canvas.makeImage())
    let (result, properties) = try decode(try XCTUnwrap(PNGOptimizer.palette(image, dpi: 144)))
    XCTAssertEqual(try pixels(result), try pixels(image))
    XCTAssertEqual(try XCTUnwrap(properties[kCGImagePropertyDPIWidth] as? Double), 144, accuracy: 0.1)
    XCTAssertTrue(try XCTUnwrap(properties[kCGImagePropertyProfileName] as? String).contains("P3"))
  }

  func testGradientStaysCloseAndNoiseStaysInFullColor() throws {
    let canvas = try context(400, 300)
    let gradient = try XCTUnwrap(CGGradient(
      colorsSpace: canvas.colorSpace,
      colors: [CGColor(red: 0.1, green: 0.2, blue: 0.6, alpha: 1), CGColor(red: 0.9, green: 0.5, blue: 0.3, alpha: 1)] as CFArray,
      locations: nil))
    canvas.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 400, y: 300), options: [])
    let image = try XCTUnwrap(canvas.makeImage())
    let (result, _) = try decode(try XCTUnwrap(PNGOptimizer.palette(image, dpi: nil)))
    let error = zip(try pixels(result), try pixels(image)).map { abs(Int($0) - Int($1)) }
    XCTAssertLessThan(Double(error.reduce(0, +)) / Double(error.count), 3)

    var random = SystemRandomNumberGenerator()
    let data = try XCTUnwrap(canvas.data).assumingMemoryBound(to: UInt8.self)
    for i in 0..<(400 * 300 * 4) { data[i] = i % 4 == 3 ? 255 : UInt8.random(in: 0...255, using: &random) }
    XCTAssertNil(try PNGOptimizer.palette(try XCTUnwrap(canvas.makeImage()), dpi: nil))
  }
}

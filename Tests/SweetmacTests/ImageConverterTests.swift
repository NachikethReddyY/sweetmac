import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import Sweetmac

final class ImageConverterTests: XCTestCase {
  private func fixture(_ format: ImageFormat = .png, orientation: Int = 1) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("Test." + format.rawValue.lowercased())
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 120, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: format == .png ? 0.5 : 1)
    context.fill(CGRect(x: 0, y: 0, width: 120, height: 64))
    let writer = try XCTUnwrap(
      CGImageDestinationCreateWithURL(
        url as CFURL, format.type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(
      writer, try XCTUnwrap(context.makeImage()),
      [kCGImagePropertyOrientation: orientation] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(writer))
    return url
  }

  @MainActor private func convert(_ input: URL, to format: ImageFormat) async throws -> URL {
    let model = ConverterModel()
    model.imageFormat = format
    var completions = 0
    model.start(input) { url, error in
      completions += 1
      XCTAssertFalse(model.busy)
      XCTAssertNil(error)
      XCTAssertEqual(url, model.output)
    }
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(completions, 1)
    let file = try XCTUnwrap(model.output, model.error ?? "No output")
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
    XCTAssertEqual(CGImageSourceGetType(source) as String?, format.type.identifier)
    return file
  }

  @MainActor func testHEICtoJPGAppliesOrientation() async throws {
    let input = try fixture(.heic, orientation: 6)
    let output = try await convert(input, to: .jpg)
    XCTAssertEqual(output.lastPathComponent, "Test.jpg")
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    XCTAssertEqual(image.width, 64)
    XCTAssertEqual(image.height, 120)
  }

  @MainActor func testPNGtoWebPKeepsTransparency() async throws {
    let input = try fixture()
    let output = try await convert(input, to: .webp)
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          | CGBitmapInfo.byteOrder32Big.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let pixel = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    XCTAssertEqual(Int(pixel[0]), 128, accuracy: 2)
    XCTAssertEqual(Int(pixel[3]), 128, accuracy: 2)
    let roundTrip = try await convert(output, to: .png)
    XCTAssertEqual(roundTrip.lastPathComponent, "Test (converted).png")
  }

  @MainActor func testCancelAndOtherFormats() async throws {
    let input = try fixture()
    let original = try Data(contentsOf: input)
    let model = ConverterModel()
    model.start(input)
    model.cancel()
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertNil(model.output)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(
        atPath: input.deletingLastPathComponent().path), ["Test.png"])
    _ = try await convert(input, to: .heic)
    _ = try await convert(input, to: .tiff)
    XCTAssertEqual(try Data(contentsOf: input), original)
  }

  @MainActor func testRejectsMultipageImagesWithoutLeavingPartialFiles() async throws {
    let input = try fixture()
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(input as CFURL, nil))
    let pages = input.deletingPathExtension().appendingPathExtension("tiff")
    let writer = try XCTUnwrap(
      CGImageDestinationCreateWithURL(
        pages as CFURL, UTType.tiff.identifier as CFString, 2, nil))
    for _ in 0..<2 { CGImageDestinationAddImageFromSource(writer, source, 0, nil) }
    XCTAssertTrue(CGImageDestinationFinalize(writer))
    let model = ConverterModel()
    model.start(pages)
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertNil(model.output)
    XCTAssertEqual(model.error, ImageConverter.Failure.multipleFrames.localizedDescription)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(
        atPath: input.deletingLastPathComponent().path
      ).sorted(), ["Test.png", "Test.tiff"])
  }

  func testImageWheel() {
    XCTAssertEqual(WheelGeometry.imageFormats, [.jpg, .png, .webp])
    XCTAssertTrue(ImageConverter.recognizes(URL(fileURLWithPath: "/Test.HEIC")))
    XCTAssertFalse(ImageConverter.recognizes(URL(fileURLWithPath: "/Test.MOV")))
  }
}

import AVFoundation
import CoreImage
import SwiftUI
import XCTest
@testable import Sweetmac

final class ShotWorkflowTests: XCTestCase {
  @MainActor func testArchiveAndRevert() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = CaptureArchive(folder: folder)
    let image = NSImage(size: CGSize(width:600,height:240), flipped:false) { rect in
      NSColor.systemPurple.setFill()
      rect.fill()
      return true
    }
    let data = try ScreenshotController.png(image)
    let url = try store.archive(data,kind:"Window")
    XCTAssertEqual(CaptureArchive(folder:folder).files.map(\.url.lastPathComponent), [url.lastPathComponent])
    let optimizer = ShotOptimizer()
    defer { optimizer.clean() }
    let job = try XCTUnwrap(optimizer.add(url,manual:true))
    let second = try store.archive(data, kind:"Window")
    let queued = try XCTUnwrap(optimizer.add(second,manual:true))
    queued.revert()
    try await wait(job)
    XCTAssertEqual(job.current.pathExtension, "png")
    XCTAssertNil(queued.output)
    XCTAssertLessThanOrEqual(ConverterModel.bytes(job.current), Int64(data.count))
    job.format = "JPG"
    optimizer.optimize(job)
    try await wait(job)
    XCTAssertEqual(job.current.pathExtension, "jpg")
    job.revert()
    XCTAssertEqual(job.current, url)
    XCTAssertEqual(try Data(contentsOf:url),data)
    XCTAssertEqual(store.files.count,2)
  }

  @MainActor private func wait(_ job:ShotJob) async throws {
    let start = Date()
    while job.pending && Date().timeIntervalSince(start) < 45 { try await Task.sleep(for:.milliseconds(100)) }
    XCTAssertFalse(job.pending)
    print("Optimization:", job.source.lastPathComponent, job.originalBytes, ConverterModel.bytes(job.current), job.status)
  }

  @MainActor func testShelfSearch() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = CaptureArchive(folder: folder)
    func shot(_ text: String) throws -> Data {
      try ScreenshotController.png(NSImage(size: CGSize(width:600,height:160), flipped:false) { rect in
        NSColor.white.setFill()
        rect.fill()
        (text as NSString).draw(at: CGPoint(x:30,y:40), withAttributes: [.font: NSFont.systemFont(ofSize:56), .foregroundColor: NSColor.black])
        return true
      })
    }
    let invoice = try archive.archive(shot("Invoice total"), kind:"Window")
    try archive.archive(shot("Holiday plan"), kind:"Select Area")
    let shelf = CaptureShelf(archive: archive)
    XCTAssertEqual(archive.files.map(\.kind), ["Select Area","Window"])
    archive.index()
    let start = Date()
    while archive.text.count < 2 && Date().timeIntervalSince(start) < 30 { try await Task.sleep(for:.milliseconds(50)) }
    shelf.query = "invoice"
    XCTAssertEqual(shelf.results.map(\.url), [invoice])
    shelf.query = ""
    shelf.filter = .movies
    XCTAssertTrue(shelf.results.isEmpty)
    shelf.filter = .all
    shelf.select(shelf.results[0])
    XCTAssertEqual(shelf.batch(for: shelf.results[0]).count, 1)
    shelf.select(shelf.results[1], modifiers: .shift)
    XCTAssertEqual(shelf.batch(for: shelf.results[0]).count, 2)
    // The index survives a relaunch and forgets deleted captures.
    let again = CaptureArchive(folder: folder)
    XCTAssertEqual(again.text.count, 2)
    try FileManager.default.removeItem(at: invoice)
    again.reload()
    XCTAssertEqual(again.text.count, 1)
    XCTAssertEqual(CaptureArchive(folder: folder).text.count, 1)
  }

  @MainActor func testEditedImageIsOptimized() async throws {
    let image = NSImage(size: CGSize(width:600,height:240), flipped:false) { rect in
      NSColor.systemPurple.setFill()
      rect.fill()
      return true
    }
    let optimizer = ShotOptimizer()
    defer { optimizer.clean() }
    let data = try ScreenshotController.png(image)
    let job = try XCTUnwrap(optimizer.add(data, name:"Edited"))
    try await wait(job)
    XCTAssertEqual(job.saveName, "Edited")
    XCTAssertLessThan(ConverterModel.bytes(job.current), Int64(data.count))
    let next = try XCTUnwrap(optimizer.add(data, name:"Edited"))
    XCTAssertFalse(next === job)
    // Cancelling a running job keeps the original.
    next.revert()
    try await wait(next)
    XCTAssertEqual(next.current, next.source)
    // The queue moves on after a cancel.
    try await wait(try XCTUnwrap(optimizer.add(data, name:"Third")))
    XCTAssertEqual(optimizer.jobs.count, 3)
  }

  func testQRPayload() async throws {
    let qr = try XCTUnwrap(CIFilter(name:"CIQRCodeGenerator"))
    let text = "https://example.com/sweetmac"
    qr.setValue(Data(text.utf8), forKey:"inputMessage")
    let code = try XCTUnwrap(qr.outputImage).transformed(by:CGAffineTransform(scaleX:12,y:12))
    let padded = code.composited(over: CIImage(color:.white)).cropped(to:code.extent.insetBy(dx:-50,dy:-50))
    let pixels = try XCTUnwrap(CIContext().createCGImage(padded,from:padded.extent))
    let result = try await ScreenshotController.recognize(pixels)
    XCTAssertEqual(result,text)
  }

  @MainActor func testSampleWindows() async throws {
    guard let path = ProcessInfo.processInfo.environment["SWEET_SHOT_SAMPLE"] else { return }
    _ = NSApplication.shared
    let folder = URL(fileURLWithPath:path)
    let input = folder.appendingPathComponent("Input")
    let optimizer = ShotOptimizer()
    defer { optimizer.clean() }
    func render<V: View>(_ view: V, _ name: String, _ width: Int, _ height: Int) async throws {
      let host = NSHostingView(rootView:view)
      host.sizingOptions = []
      host.frame = CGRect(x:0,y:0,width:width,height:height)
      let window = NSWindow(contentRect:host.frame,styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
      window.title = "Sweetmac · " + name
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.appearance = NSAppearance(named:.aqua)
      window.center()
      let live = CGPreflightScreenCaptureAccess()
      if live { window.orderFrontRegardless() }
      defer { window.close() }
      try await Task.sleep(for:.milliseconds(name == "Studio" ? 2200 : 650))
      host.layoutSubtreeIfNeeded()
      let file = folder.appendingPathComponent(name + ".png")
      if live {
        let process = Process()
        process.executableURL = URL(fileURLWithPath:"/usr/sbin/screencapture")
        process.arguments = ["-x","-o","-l",String(window.windowNumber),file.path]
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus == 0 { print("Captured window",name); return }
      }
      print("Rendered view",name)
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in:host.bounds))
      host.cacheDisplay(in:host.bounds,to:rep)
      try rep.representation(using:.png,properties:[:])?.write(to:file)
    }
    let archive = CaptureArchive(folder:folder.appendingPathComponent("History"))
    let movie = input.appendingPathComponent("Recipe.mp4")
    let original = try Data(contentsOf:movie)
    let video = try XCTUnwrap(optimizer.add(movie,manual:true))
    let file = input.appendingPathComponent("Recording.png")
    let job = try XCTUnwrap(optimizer.add(file,manual:true))
    let source = input.appendingPathComponent("Observability.png")
    let text = try await ShotRecognition.readFile(source)
    XCTAssertTrue(text.localizedCaseInsensitiveContains("Observability"))
    try text.write(to:folder.appendingPathComponent("Recognized.txt"),atomically:true,encoding:.utf8)
    let image = try XCTUnwrap(NSImage(contentsOf:source))
    let session = ShotSession(image:image)
    let width = session.bounds.width
    let scale = width / 760
    func point(_ x:CGFloat,_ y:CGFloat) -> CGPoint { CGPoint(x:x*scale,y:y*scale) }
    var doc = session.document
    doc.crop = CGRect(x:65*scale,y:64*scale,width:630*scale,height:536*scale)
    doc.marks = [ShotMark(kind:.step,start:point(661,122),end:point(661,122),width:8*scale),
      ShotMark(kind:.arrow,start:point(646,147),end:point(563,211),width:5*scale)]
    session.commit(doc)
    session.toggleBackgrounds()
    session.setBackground("prism")
    let export = try XCTUnwrap(session.export())
    let data = try ScreenshotController.png(export)
    try data.write(to:folder.appendingPathComponent("Result.png"))
    try archive.archive(data,kind:"Editor")
    try await render(ShotEditor(session:session),"Editor",1120,730)
    try await render(ShotStudio(url:movie),"Studio",1060,710)
    try await wait(video)
    try await wait(job)
    XCTAssertEqual(try Data(contentsOf:movie),original)
    let small = try XCTUnwrap(optimizer.add(source,manual:true))
    try await wait(small)
    try await render(ShotOptimizeView(optimizer:optimizer),"Optimize",760,430)
    try await render(ShotVideoPage(onRecorded:{ _ in }),"Record",700,610)
    try archive.archive(Data(contentsOf:source),kind:"Window")
    try archive.archive(Data(contentsOf:file),kind:"Display")
    try FileManager.default.copyItem(at:movie,to:archive.folder.appendingPathComponent("Recording 2026-12-21T09-00-00Z ABCDEF.mp4"))
    archive.reload()
    try await render(CaptureHistoryView(history:archive),"History",800,430)
    let edited = try XCTUnwrap(job.output)
    let shot = try XCTUnwrap(NSImage(contentsOf:source))
    let wide = try XCTUnwrap(NSImage(contentsOf:file))
    try await render(HStack(spacing:20) {
      ShotPreview(image:wide,controller:.shared,job:job)
      ShotPreview(image:wide,controller:.shared,job:job,hover:true)
      ShotPreview(image:shot,controller:.shared,job:small,hover:true)
    }.padding(24),"Card",880,250)
    try await render(ScreenshotPage(),"Capture",820,470)
    try await render(CaptureShelfView(shelf:CaptureShelf(archive:archive),archive:archive),"Shelf",1400,328)
    ScreenshotController.shared.tab = "Settings"
    try await render(ScreenshotPage(),"Settings",820,900)
    ScreenshotController.shared.tab = "Capture"
    try? FileManager.default.removeItem(at:folder.appendingPathComponent("Compressed.webp"))
    try FileManager.default.copyItem(at:edited,to:folder.appendingPathComponent("Compressed.webp"))
    job.revert()
    XCTAssertEqual(job.current,file)
  }
}

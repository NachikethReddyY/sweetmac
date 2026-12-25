import AppKit
import SwiftUI
import XCTest

@testable import Sweetmac

final class AgentCharacterTests: XCTestCase {
  func testEveryFrameFillsItsGrid() throws {
    for mark in AgentLogo.Mark.allCases {
      let art = AgentSprite.of(mark)
      for pose in AgentSprite.Pose.allCases {
        let rows = try XCTUnwrap(art.poses[pose])
        XCTAssertEqual(rows.count, art.rows)
        for (index, row) in rows.enumerated() {
          XCTAssertEqual(row.count, art.columns, "\(mark) \(pose) row \(index)")
          XCTAssertTrue(row.allSatisfy { $0 == "." || art.colors[$0] != nil }, "\(mark) \(pose) row \(index)")
        }
        XCTAssertEqual(art.image(pose)?.width, art.columns)
        XCTAssertEqual(art.image(pose, flipped: true)?.height, art.rows)
      }
    }
  }

  func testPacingStaysInsideAndTurnsRound() {
    for (room, stride) in [(12, 1), (24, 2), (13, 2), (1, 2), (0, 1), (-5, 1)] {
      let steps = DanceStep.pacing(room: room, stride: stride)
      let most = max(0, room)
      XCTAssertTrue(steps.allSatisfy { (0...most).contains($0.x) && (0...2).contains($0.y) })
      XCTAssertEqual(steps.first?.x, 0)
      XCTAssertEqual(steps.last?.x, 0)
      XCTAssertEqual(steps.map(\.x).max(), most)
      // It never jumps, and looks where it is going.
      for (step, next) in zip(steps, steps.dropFirst()) {
        XCTAssertLessThanOrEqual(abs(next.x - step.x), stride)
        if next.x > step.x { XCTAssertFalse(next.flipped) }
        if next.x < step.x { XCTAssertTrue(next.flipped) }
      }
    }
  }

  func testCharactersFitBesideTheNotch() {
    for mark in AgentLogo.Mark.allCases {
      let art = AgentSprite.of(mark)
      XCTAssertGreaterThan(AgentCharacter.stage.width - CGFloat(art.columns) * art.unit, 15)
      // With a hop, under the shortest menu bar.
      XCTAssertLessThanOrEqual(CGFloat(art.rows + 2) * art.unit, 24)
    }
  }

  @MainActor func testOnlyMovesWhileItCanBeSeen() {
    let stage = AgentStageView(frame: CGRect(origin: .zero, size: AgentCharacter.stage))
    stage.show(.claude, .pacing)
    XCTAssertFalse(stage.dancing)
  }

  /// Writes pictures of every frame and of the closed notch when given a folder.
  @MainActor func testDrawPictures() throws {
    guard let folder = ProcessInfo.processInfo.environment["MASCOT_PICTURES"] else { throw XCTSkip("Only on request") }
    func save(_ name: String, _ size: CGSize, _ zoom: CGFloat, _ draw: (CGContext) -> Void) throws {
      let bitmap = try XCTUnwrap(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * zoom), pixelsHigh: Int(size.height * zoom), bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
      let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext)
      context.scaleBy(x: zoom, y: zoom)
      context.interpolationQuality = .none
      draw(context)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appending(path: name))
    }
    try save("frames.png", CGSize(width: 300, height: 90), 6) { context in
      context.setFillColor(gray: 0, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: 300, height: 90))
      for (row, mark) in AgentLogo.Mark.allCases.enumerated() {
        let art = AgentSprite.of(mark)
        for (index, pose) in (AgentSprite.Pose.allCases + AgentSprite.Pose.allCases).enumerated() {
          guard let image = art.image(pose, flipped: index > 4) else { continue }
          context.draw(image, in: CGRect(
            x: 4 + CGFloat(index) * 29, y: 64 - CGFloat(row) * 29, width: CGFloat(art.columns) * art.unit,
            height: CGFloat(art.rows) * art.unit))
        }
      }
    }
    // The closed notch at each step, on a pale menu bar, in the places the app uses.
    for mark in [AgentLogo.Mark.claude, .codex] {
      let art = AgentSprite.of(mark)
      let width = CGFloat(art.columns) * art.unit
      let height = CGFloat(art.rows) * art.unit
      let steps = DanceStep.pacing(room: Int((AgentCharacter.stage.width - width) / art.unit), stride: art.stride)
      for zoom in [CGFloat(2), 4] {
        try save("notch-\(mark)-\(Int(zoom))x.png", CGSize(width: 960, height: CGFloat((steps.count + 2) / 3) * 40), zoom) { context in
          context.setFillColor(gray: 0.85, alpha: 1)
          context.fill(CGRect(x: 0, y: 0, width: 960, height: 2000))
          for (index, step) in steps.enumerated() {
            let corner = CGPoint(x: 5 + CGFloat(index % 3) * 318, y: CGFloat((steps.count - 1) / 3 - index / 3) * 40 + 8)
            context.saveGState()
            context.translateBy(x: corner.x, y: corner.y + 32)
            context.scaleBy(x: 1, y: -1)
            context.addPath(NotchShape(radius: 16, flare: 10).path(in: CGRect(x: 0, y: 0, width: 305, height: 32)).cgPath)
            context.setFillColor(gray: 0, alpha: 1)
            context.fillPath()
            context.restoreGState()
            guard let image = art.image(step.pose, flipped: step.flipped) else { continue }
            context.draw(image, in: CGRect(
              x: corner.x + 15 + CGFloat(step.x) * art.unit,
              y: corner.y + ((32 - height)).rounded(.down) / 2 + CGFloat(step.y) * art.unit, width: width, height: height))
          }
        }
      }
    }
    // The live activity and completion views use made-up sessions and an unordered window.
    _ = NSApplication.shared
    let working = AgentSession(id: "sample-claude", kind: .claude, title: "Organize notes", state: .working)
    let finished = AgentSession(id: "sample-codex", kind: .codex, title: "Review the changes", state: .done)
    let size = CGSize(width: 340, height: 60)
    let host = NSHostingView(rootView: HStack {
      LiveIcon(item: .agent(.claude, [working]), artwork: nil)
      IslandBanner(flash: .agent(finished))
    }.frame(width: size.width, height: size.height).background(.black).environment(\.colorScheme, .dark))
    host.frame = CGRect(origin: .zero, size: size)
    let window = NSWindow(
      contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      .write(to: URL(fileURLWithPath: folder).appending(path: "view.png"))
  }
}

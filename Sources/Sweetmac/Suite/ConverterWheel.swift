import Combine
import SwiftUI
import UniformTypeIdentifiers

struct DragGestureTracker {
  private var extreme: CGFloat?
  private var direction = 0
  private var turns: [TimeInterval] = []

  mutating func moved(to x: CGFloat, at time: TimeInterval) -> Bool {
    guard let last = extreme else {
      extreme = x
      return false
    }
    let delta = x - last
    if (direction == 1 && delta > 0) || (direction == -1 && delta < 0) {
      extreme = x
      return false
    }
    guard abs(delta) >= 26 else { return false }
    if direction != 0 { turns.append(time) }
    direction = delta > 0 ? 1 : -1
    extreme = x
    turns.removeAll { time - $0 > 0.58 }
    return turns.count >= 2
  }
}

enum WheelGeometry {
  static let side: CGFloat = 316
  static let inner: CGFloat = 55
  static let outer: CGFloat = 145
  // Angles start at the top and increase clockwise in SwiftUI coordinates.
  static func preset(at point: CGPoint) -> VideoSize? {
    let x = point.x - side / 2
    let y = point.y - side / 2
    guard (inner...outer).contains(hypot(x, y)) else { return nil }
    let angle = (atan2(x, -y) * 180 / .pi + 420).truncatingRemainder(dividingBy: 360)
    return VideoSize.allCases[Int(angle / 120) % 3]
  }

  static func frame(near point: CGPoint, in screen: CGRect) -> CGRect {
    CGRect(
      x: max(screen.minX, min(point.x - side / 2, screen.maxX - side)),
      y: max(screen.minY, min(point.y - side / 2, screen.maxY - side)), width: side, height: side)
  }
}

private struct Slice: Shape {
  let index: Int
  func path(in rect: CGRect) -> Path {
    let center = CGPoint(x: rect.midX, y: rect.midY)
    let start = Double(index) * 120 - 150
    var path = Path()
    path.addArc(
      center: center, radius: WheelGeometry.outer, startAngle: .degrees(start + 0.6),
      endAngle: .degrees(start + 119.4), clockwise: false)
    path.addArc(
      center: center, radius: WheelGeometry.inner, startAngle: .degrees(start + 118.5),
      endAngle: .degrees(start + 1.5), clockwise: true)
    path.closeSubpath()
    return path
  }
}

private final class WheelState: ObservableObject {
  @Published var selection: VideoSize?
  @Published var showing = false
}

private struct WheelFace: View {
  @ObservedObject var state: WheelState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    ZStack {
      Circle().fill(.ultraThinMaterial).frame(width: 292, height: 292)
      ForEach(Array(VideoSize.allCases.enumerated()), id: \.offset) { index, preset in
        let selected = state.selection == preset
        let angle = Double(index) * 2 * .pi / 3
        Slice(index: index).fill(
          selected ? Color.blue.gradient : Color.black.opacity(0.69).gradient
        )
        .overlay(Slice(index: index).stroke(.white.opacity(0.24), lineWidth: 1))
        .scaleEffect(selected && !reduceMotion ? 1.035 : 1)
        VStack(spacing: 3) {
          Text(preset.rawValue).font(.system(size: 18, weight: .semibold, design: .rounded))
          Text(["Full HD", "HD", "Compact"][index]).font(.caption).opacity(0.8)
        }.foregroundStyle(.white).offset(x: sin(angle) * 99, y: -cos(angle) * 99)
      }
      VStack(spacing: 4) {
        Image(systemName: state.selection == nil ? "film" : "arrow.down.circle.fill").font(.title2)
        Text("MP4").font(.headline)
        Text(state.selection == nil ? "Choose size" : "Release").font(.caption2)
      }.frame(width: 102, height: 102).background(.regularMaterial, in: Circle())
    }
    .animation(reduceMotion ? nil : .spring(duration: 0.16), value: state.selection)
    .scaleEffect(state.showing || reduceMotion ? 1 : 0.8)
    .opacity(state.showing ? 1 : 0)
    .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.1), value: state.showing)
    .frame(width: WheelGeometry.side, height: WheelGeometry.side)
  }
}

private final class WheelTarget: NSView {
  let state = WheelState()
  var convert: ((URL, VideoSize) -> Void)?
  override var isFlipped: Bool { true }

  init() {
    super.init(frame: CGRect(x: 0, y: 0, width: WheelGeometry.side, height: WheelGeometry.side))
    let face = NSHostingView(rootView: WheelFace(state: state))
    face.frame = bounds
    addSubview(face)
    registerForDraggedTypes([.fileURL])
  }
  required init?(coder: NSCoder) { fatalError() }

  static func video(_ board: NSPasteboard) -> URL? {
    guard let items = board.pasteboardItems, items.count == 1,
      let path = items[0].string(forType: .fileURL),
      let url = URL(string: path), url.isFileURL,
      let type = UTType(filenameExtension: url.pathExtension),
      type.conforms(to: .movie) || type.conforms(to: .video)
    else { return nil }
    return url
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    draggingUpdated(sender)
  }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    let size = WheelGeometry.preset(at: convert(sender.draggingLocation, from: nil))
    if state.selection != size { state.selection = size }
    return size == nil ? [] : .copy
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { state.selection = nil }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard let file = Self.video(sender.draggingPasteboard),
      let size = WheelGeometry.preset(at: convert(sender.draggingLocation, from: nil))
    else { return false }
    convert?(file, size)
    return true
  }
}

@MainActor final class ConverterWheel {
  private var timer: Timer?
  private var observation: AnyCancellable?
  private var tracker = DragGestureTracker()
  private let board = NSPasteboard(name: .drag)
  private var previous = -1
  private var active = false
  private var dismissed = false
  private let target = WheelTarget()
  private let panel = NSPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: false)
  private let model: ConverterModel

  init(model: ConverterModel, open: @escaping () -> Void) {
    self.model = model
    panel.contentView = target
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    target.convert = { [weak self] input, size in
      guard let self, !model.busy, UtilityStore.shared.isEnabled(.converter) else { return }
      dismissed = true
      model.size = size
      model.start(input)
      DispatchQueue.main.async {
        self.hide()
        open()
      }
    }
    observation = UtilityStore.shared.$installations.map {
      $0["converter"] == InstallationState.enabled.rawValue
    }
    .removeDuplicates().sink { [weak self] enabled in self?.configure(enabled) }
  }

  private func configure(_ enabled: Bool) {
    timer?.invalidate()
    timer = nil
    hide()
    guard enabled else { return }
    previous = board.changeCount
    let poll = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    poll.tolerance = 0.008
    RunLoop.main.add(poll, forMode: .common)
    timer = poll
  }

  private func hide() {
    panel.orderOut(nil)
    target.state.showing = false
    target.state.selection = nil
  }

  private func tick() {
    guard NSEvent.pressedMouseButtons & 1 != 0 else {
      if active || panel.isVisible {
        active = false
        dismissed = false
        tracker = DragGestureTracker()
        // AppKit delivers the destination callback after the mouse button changes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self] in
          if self?.active == false { self?.hide() }
        }
      }
      return
    }
    guard !model.busy, !UserDefaults.standard.bool(forKey: "disableConverterWheel") else { return }
    if !active {
      guard previous != board.changeCount else { return }
      previous = board.changeCount
      guard board.types?.contains(.fileURL) == true else { return }
      active = true
    }
    guard !dismissed else { return }
    let point = NSEvent.mouseLocation
    if panel.isVisible {
      if !panel.frame.insetBy(dx: -20, dy: -20).contains(point) || board.changeCount != previous {
        dismissed = true
        hide()
      }
      return
    }
    guard
      NSEvent.modifierFlags.contains(.option)
        || tracker.moved(to: point.x, at: ProcessInfo.processInfo.systemUptime),
      WheelTarget.video(board) != nil,
      let screen = NSScreen.screens.first(where: { $0.frame.contains(point) })
    else { return }
    panel.setFrame(WheelGeometry.frame(near: point, in: screen.visibleFrame), display: false)
    panel.orderFrontRegardless()
    target.state.showing = true
  }
}

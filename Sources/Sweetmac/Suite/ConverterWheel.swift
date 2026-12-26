import Combine
import SwiftUI
import UniformTypeIdentifiers

struct DragGestureTracker {
  /// How far the pointer travels before turning counts, and how many turns make a shake.
  var distance: CGFloat = 26
  var needed = 2
  /// The longest a turn may take on average, in seconds.
  var pace = 0.29
  /// A gesture can start between its two extremes. Nil uses the full turn distance.
  var startDistance: CGFloat?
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
    let threshold = direction == 0 ? (startDistance ?? distance) : distance
    guard abs(delta) >= threshold else { return false }
    if direction != 0 { turns.append(time) }
    direction = delta > 0 ? 1 : -1
    extreme = x
    turns.removeAll { time - $0 > pace * Double(needed) }
    return turns.count >= needed
  }
}

enum WheelGeometry {
  static let side: CGFloat = 316
  static let inner: CGFloat = 55
  static let outer: CGFloat = 145
  // Angles start at the top and increase clockwise in SwiftUI coordinates.
  static let imageFormats: [ImageFormat] = [.jpg, .png, .webp]

  static func preset(at point: CGPoint) -> VideoSize? {
    index(at: point).map { VideoSize.allCases[$0] }
  }

  static func index(at point: CGPoint) -> Int? {
    let x = point.x - side / 2
    let y = point.y - side / 2
    guard (inner...outer).contains(hypot(x, y)) else { return nil }
    let angle = (atan2(x, -y) * 180 / .pi + 420).truncatingRemainder(dividingBy: 360)
    return Int(angle / 120) % 3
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
  @Published var selection: Int?
  @Published var isImage = false
  @Published var showing = false
}

private struct WheelFace: View {
  @ObservedObject var state: WheelState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    ZStack {
      Circle().fill(.ultraThinMaterial).frame(width: 292, height: 292)
      ForEach(Array(VideoSize.allCases.enumerated()), id: \.offset) { index, preset in
        let selected = state.selection == index
        let angle = Double(index) * 2 * .pi / 3
        Slice(index: index).fill(
          selected ? Color.blue.gradient : Color.black.opacity(0.69).gradient
        )
        .overlay(Slice(index: index).stroke(.white.opacity(0.24), lineWidth: 1))
        .scaleEffect(selected && !reduceMotion ? 1.035 : 1)
        VStack(spacing: 3) {
          Text(state.isImage ? WheelGeometry.imageFormats[index].rawValue : preset.rawValue).font(
            .system(size: 18, weight: .semibold, design: .rounded))
          Text(
            state.isImage
              ? ["Photo", "Lossless", "Lossless"][index] : ["Full HD", "HD", "Compact"][index]
          ).font(.caption).opacity(0.8)
        }.foregroundStyle(.white).offset(x: sin(angle) * 99, y: -cos(angle) * 99)
      }
      VStack(spacing: 4) {
        Image(
          systemName: state.selection == nil
            ? (state.isImage ? "photo" : "film") : "arrow.down.circle.fill"
        ).font(.title2)
        Text(state.isImage ? "Image" : "MP4").font(.headline)
        Text(state.selection == nil ? (state.isImage ? "Choose format" : "Choose size") : "Release")
          .font(.caption2)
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
  var convert: ((URL, Int) -> Void)?
  override var isFlipped: Bool { true }

  init() {
    super.init(frame: CGRect(x: 0, y: 0, width: WheelGeometry.side, height: WheelGeometry.side))
    let face = NSHostingView(rootView: WheelFace(state: state))
    face.frame = bounds
    addSubview(face)
    registerForDraggedTypes([.fileURL])
  }
  required init?(coder: NSCoder) { fatalError() }

  static func media(_ board: NSPasteboard) -> URL? {
    guard let items = board.pasteboardItems, items.count == 1,
      let path = items[0].string(forType: .fileURL),
      let url = URL(string: path), url.isFileURL,
      let type = UTType(filenameExtension: url.pathExtension),
      type.conforms(to: .movie) || type.conforms(to: .video) || type.conforms(to: .image)
    else { return nil }
    return url
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    draggingUpdated(sender)
  }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    let index = WheelGeometry.index(at: convert(sender.draggingLocation, from: nil))
    if state.selection != index { state.selection = index }
    return index == nil ? [] : .copy
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { state.selection = nil }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard let file = Self.media(sender.draggingPasteboard),
      let index = WheelGeometry.index(at: convert(sender.draggingLocation, from: nil))
    else { return false }
    convert?(file, index)
    return true
  }
}

@MainActor final class ConverterWheel {
  private var timer: Timer?
  private var pressMonitors: [Any] = []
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

  private let feedback = ConversionFeedback()

  init(model: ConverterModel) {
    self.model = model
    panel.contentView = target
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    target.convert = { [weak self] input, index in
      guard let self, !model.busy, UtilityStore.shared.isEnabled(.converter) else { return }
      dismissed = true
      if ImageConverter.recognizes(input) {
        model.imageFormat = WheelGeometry.imageFormats[index]
      } else {
        model.size = VideoSize.allCases[index]
        model.audioOnly = false
      }
      feedback.dismiss()
      model.start(input) { [weak self] output, error in
        guard let self, UtilityStore.shared.isEnabled(.converter) else { return }
        self.feedback.show(output: output, error: error)
      }
      DispatchQueue.main.async { self.hide() }
    }
    observation = UtilityStore.shared.$installations.map {
      $0["converter"] == InstallationState.enabled.rawValue
    }
    .removeDuplicates().sink { [weak self] enabled in self?.configure(enabled) }
  }

  private func configure(_ enabled: Bool) {
    stopPolling()
    pressMonitors.forEach(NSEvent.removeMonitor)
    pressMonitors = []
    hide()
    guard enabled else { feedback.dismiss(); return }
    previous = board.changeCount
    // Nothing is polled until a button goes down.
    let pressed = { [weak self] (_: NSEvent) in MainActor.assumeIsolated { self?.startPolling() } }
    pressMonitors = [
      NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { pressed($0) },
      NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { pressed($0); return $0 },
    ].compactMap { $0 }
  }

  private func startPolling() {
    guard timer == nil else { return }
    let poll = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    poll.tolerance = 0.008
    RunLoop.main.add(poll, forMode: .common)
    timer = poll
  }

  private func stopPolling() {
    timer?.invalidate()
    timer = nil
  }

  private func hide() {
    panel.orderOut(nil)
    target.state.showing = false
    target.state.selection = nil
  }

  private func tick() {
    guard NSEvent.pressedMouseButtons & 1 != 0 else {
      stopPolling()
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
      let file = WheelTarget.media(board),
      let screen = NSScreen.screens.first(where: { $0.frame.contains(point) })
    else { return }
    target.state.isImage = ImageConverter.recognizes(file)
    panel.setFrame(WheelGeometry.frame(near: point, in: screen.visibleFrame), display: false)
    panel.orderFrontRegardless()
    target.state.showing = true
  }
}

/// A transient, non-key panel keeps the source application active after a quick drop.
@MainActor private final class ConversionFeedback {
  private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
  private var timeout: Task<Void, Never>?

  init() {
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.title = "Quick Conversion"
  }

  func dismiss() {
    timeout?.cancel()
    panel.orderOut(nil)
    panel.contentView = nil
  }

  func show(output: URL?, error: String?) {
    dismiss()
    guard output != nil || error != nil,
      let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
    else { return }
    let notice = ConversionNotice(output: output, error: error) { [weak self] in self?.dismiss() }
    let host = NSHostingView(rootView: notice)
    panel.contentView = host
    let size = host.fittingSize
    let area = screen.visibleFrame
    panel.setFrame(NSRect(x: area.maxX - size.width - 16, y: area.maxY - size.height - 16,
                          width: size.width, height: size.height), display: true)
    panel.orderFrontRegardless()
    NSAccessibility.post(element: host, notification: .announcementRequested, userInfo: [
      .announcement: output.map { "Converted " + $0.lastPathComponent } ?? error ?? "Conversion failed",
      .priority: NSAccessibilityPriorityLevel.medium.rawValue
    ])
    timeout = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(output == nil ? 9 : 5)) } catch { return }
      self?.dismiss()
    }
  }
}

private struct ConversionNotice: View {
  let output: URL?
  let error: String?
  let dismiss: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: output == nil ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        .font(.title2).foregroundStyle(output == nil ? Color.orange : Color.green)
      VStack(alignment: .leading, spacing: 2) {
        Text(output == nil ? "Conversion failed" : "Converted").font(.headline)
        Text(output?.lastPathComponent ?? error ?? "").foregroundStyle(.secondary)
          .lineLimit(output == nil ? 3 : 1).truncationMode(.middle).help(error ?? output?.path ?? "")
      }.frame(maxWidth: .infinity, alignment: .leading)
      if let output {
        Button("Show in Finder") {
          dismiss()
          NSWorkspace.shared.activateFileViewerSelecting([output])
        }.controlSize(.small).buttonBorderShape(.capsule)
      }
      Button("Dismiss", systemImage: "xmark", action: dismiss)
        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
    }.padding(14).frame(width: 360)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 19))
  }
}

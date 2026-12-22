import Carbon.HIToolbox
import ScreenCaptureKit
import SwiftUI

/// Captures a selected region while the person scrolls it, then joins the frames into one image.
///
/// Needs Screen Recording permission only. The caller checks it and hides its own windows first.
@MainActor final class ShotScroll {
  static let shared = ShotScroll()

  private var completion: ((NSImage?) -> Void)?
  private var panels: [NSPanel] = []
  private var status: ShotScrollStatus?
  private var work: Task<Void, Never>?
  private var escape: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private var screens: NSObjectProtocol?

  var isActive: Bool { completion != nil }

  /// Calls `completion` exactly once on the main actor, with nil after cancellation or failure.
  /// Starting again cancels a capture already in progress.
  func start(completion: @escaping (NSImage?) -> Void) {
    cancel()
    self.completion = completion
    installEscape()
    screens = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        // A recording keeps what it has; an unfinished selection no longer matches the screen.
        if let status = self.status { status.finishing = true } else { self.cancel() }
      }
    }
    for screen in NSScreen.screens {
      let panel = makePanel(screen.frame, key: true)
      panel.contentView = ShotScrollSelection(
        frame: NSRect(origin: .zero, size: screen.frame.size),
        select: { [weak self] in self?.record($0, on: screen) },
        cancel: { [weak self] in self?.cancel() })
      panel.orderFrontRegardless()
      panels.append(panel)
    }
    guard !panels.isEmpty else { return cancel() }
    let mouse = NSEvent.mouseLocation
    (panels.first { $0.frame.contains(mouse) } ?? panels[0]).makeKey()
    NSCursor.crosshair.set()
  }

  func cancel() { finish(nil) }

  private func finish(_ image: NSImage?) {
    guard let done = completion else { return }
    completion = nil
    work?.cancel()
    work = nil
    status = nil
    closePanels()
    if let escape { UnregisterEventHotKey(escape) }
    if let handler { RemoveEventHandler(handler) }
    if let screens { NotificationCenter.default.removeObserver(screens) }
    escape = nil
    handler = nil
    screens = nil
    NSCursor.arrow.set()
    done(image)
  }

  // MARK: Recording

  private func record(_ local: NSRect, on screen: NSScreen) {
    guard isActive, status == nil else { return }
    closePanels()
    NSCursor.arrow.set()
    let region = local.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
    let status = ShotScrollStatus()
    self.status = status

    let frame = makePanel(screen.frame, key: false)
    frame.ignoresMouseEvents = true
    frame.contentView = ShotScrollFrame(region: local, size: screen.frame.size)
    frame.orderFrontRegardless()

    let view = ShotScrollHost(
      rootView: ShotScrollControls(
        status: status, cancel: { [weak self] in self?.cancel() },
        done: { status.finishing = true }))
    let size = view.fittingSize
    let controls = makePanel(
      Self.controlFrame(size, beside: region, in: screen.visibleFrame), key: true)
    controls.hasShadow = true
    controls.becomesKeyOnlyIfNeeded = true
    controls.contentView = view
    controls.orderFrontRegardless()
    panels = [frame, controls]

    let own = Set(panels.map { CGWindowID($0.windowNumber) })
    work = Task { [weak self] in
      let image = await Self.capture(local, on: screen, excluding: own, status: status)
      guard !Task.isCancelled else { return }
      self?.finish(image)
    }
  }

  private static func capture(
    _ local: NSRect, on screen: NSScreen, excluding own: Set<CGWindowID>, status: ShotScrollStatus
  ) async -> NSImage? {
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    guard let id = (screen.deviceDescription[key] as? NSNumber)?.uint32Value else { return nil }
    let scale = screen.backingScaleFactor
    var filter: SCContentFilter?
    // The overlay can take a moment to appear in the window list.
    for attempt in 0..<10 {
      guard !Task.isCancelled,
        let content = try? await SCShareableContent.excludingDesktopWindows(
          false, onScreenWindowsOnly: true),
        let display = content.displays.first(where: { $0.displayID == id })
      else { return nil }
      let windows = content.windows.filter { own.contains($0.windowID) }
      if windows.count == own.count || attempt == 9 {
        filter = SCContentFilter(display: display, excludingWindows: windows)
        break
      }
      try? await Task.sleep(for: .milliseconds(50))
    }
    guard let filter else { return nil }
    let config = SCStreamConfiguration()
    config.sourceRect = CGRect(
      x: local.minX, y: screen.frame.height - local.maxY, width: local.width, height: local.height)
    config.width = Int(local.width * scale)
    config.height = Int(local.height * scale)
    config.showsCursor = false
    config.captureResolution = .best
    config.colorSpaceName =
      screen.canRepresent(.p3) ? CGColorSpace.displayP3 : CGColorSpace.sRGB

    let engine = ShotScrollEngine()
    var failures = 0
    while !Task.isCancelled {
      // Read before capturing so Done always includes one last, current frame.
      let last = status.finishing
      do {
        let image = try await SCScreenshotManager.captureImage(
          contentFilter: filter, configuration: config)
        failures = 0
        let (update, rows) = await engine.add(image)
        guard !Task.isCancelled else { return nil }
        status.show(update, points: Int(CGFloat(rows) / scale))
        if update == .full { status.finishing = true }
        if last || update == .full { break }
      } catch {
        failures += 1
        if last || failures == 5 { break }
      }
      try? await Task.sleep(for: .milliseconds(failures == 0 ? 15 : 150))
    }
    guard !Task.isCancelled, let result = await engine.image() else { return nil }
    return NSImage(
      cgImage: result,
      size: NSSize(width: CGFloat(result.width) / scale, height: CGFloat(result.height) / scale))
  }

  // MARK: Windows and keys

  static func controlFrame(_ size: NSSize, beside region: NSRect, in area: NSRect) -> NSRect {
    let gap: CGFloat = 12
    let x = min(max(region.midX - size.width / 2, area.minX + gap), area.maxX - size.width - gap)
    let y = min(max(region.midY - size.height / 2, area.minY + gap), area.maxY - size.height - gap)
    let spots = [
      NSPoint(x: x, y: region.minY - gap - size.height), NSPoint(x: x, y: region.maxY + gap),
      NSPoint(x: region.maxX + gap, y: y), NSPoint(x: region.minX - gap - size.width, y: y),
    ].map { NSRect(origin: $0, size: size) }
    // With no room outside, sit on the region: this panel is left out of the capture.
    return spots.first(where: area.contains)
      ?? NSRect(origin: NSPoint(x: x, y: max(region.minY, area.minY) + gap), size: size)
  }

  private func makePanel(_ frame: NSRect, key: Bool) -> NSPanel {
    let panel = ShotScrollPanel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.allowsKey = key
    panel.setFrame(frame, display: false)
    panel.level = .screenSaver
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.animationBehavior = .none
    return panel
  }

  private func closePanels() {
    for panel in panels { panel.close() }
    panels = []
  }

  /// A temporary hot key lets Escape work while another app is active, without Accessibility access.
  private func installEscape() {
    let signature: OSType = 0x5357_5343
    var type = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ in
        var key = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr, key.signature == 0x5357_5343
        else { return OSStatus(eventNotHandledErr) }
        // Leave the handler before cancelling removes it.
        DispatchQueue.main.async { MainActor.assumeIsolated { ShotScroll.shared.cancel() } }
        return noErr
      }, 1, &type, nil, &handler)
    RegisterEventHotKey(
      UInt32(kVK_Escape), 0, EventHotKeyID(signature: signature, id: 1),
      GetApplicationEventTarget(), 0, &escape)
  }
}

/// Keeps image comparison off the main thread.
private actor ShotScrollEngine {
  private let stitcher = ShotScrollStitcher()
  func add(_ image: CGImage) -> (ShotScrollStitcher.Update, Int) {
    let update = stitcher.add(image)
    return (update, stitcher.rows)
  }
  func image() -> CGImage? { stitcher.image() }
}

@MainActor final class ShotScrollStatus: ObservableObject {
  @Published var finishing = false
  @Published private(set) var points = 0
  @Published private(set) var lost = false
  private var misses = 0

  func show(_ update: ShotScrollStitcher.Update, points: Int) {
    if self.points != points { self.points = points }
    misses = update == .lost ? misses + 1 : 0
    // One odd frame is normal while a page redraws.
    if lost != (misses > 3) { lost = misses > 3 }
  }
}

private final class ShotScrollPanel: NSPanel {
  var allowsKey = false
  override var canBecomeKey: Bool { allowsKey }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }
}

private final class ShotScrollHost<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Views

struct ShotScrollControls: View {
  @ObservedObject var status: ShotScrollStatus
  let cancel: () -> Void
  let done: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: status.lost ? "exclamationmark.triangle.fill" : "arrow.down")
        .symbolRenderingMode(.hierarchical)
        .foregroundStyle(status.lost ? Color.orange : Color.accentColor)
        .frame(width: 20)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.headline)
        Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
      }
      .frame(width: 210, alignment: .leading)
      Button("Cancel", action: cancel).help("Cancel (Esc)")
      Button("Done", action: done).buttonStyle(.borderedProminent).disabled(status.finishing)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .fixedSize()
  }

  private var title: String {
    if status.finishing { return "Finishing…" }
    return status.lost ? "Lost the page" : "Scroll down slowly"
  }
  private var detail: String {
    if status.lost && !status.finishing { return "Scroll back up a little to continue." }
    return status.points == 0 ? "Getting ready…" : "\(status.points) pt captured"
  }
}

/// Dims everything around the region and outlines it. Nothing is drawn inside.
private final class ShotScrollFrame: NSView {
  let region: NSRect
  init(region: NSRect, size: NSSize) {
    self.region = region
    super.init(frame: NSRect(origin: .zero, size: size))
  }
  required init?(coder: NSCoder) { fatalError() }

  override func draw(_ dirtyRect: NSRect) {
    let shade = NSBezierPath(rect: bounds)
    shade.appendRect(region)
    shade.windingRule = .evenOdd
    NSColor.black.withAlphaComponent(0.3).setFill()
    shade.fill()
    NSColor.controlAccentColor.setStroke()
    let line = NSBezierPath(rect: region.insetBy(dx: -1, dy: -1))
    line.lineWidth = 2
    line.stroke()
  }
}

final class ShotScrollSelection: NSView {
  static let minimum: CGFloat = 80
  private let select: (NSRect) -> Void
  private let cancel: () -> Void
  private var origin: NSPoint?
  private var region: NSRect?

  init(frame: NSRect, select: @escaping (NSRect) -> Void, cancel: @escaping () -> Void) {
    self.select = select
    self.cancel = cancel
    super.init(frame: frame)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .cursorUpdate],
        owner: self))
    setAccessibilityLabel("Drag over the area to scroll. Press Escape to cancel.")
  }
  required init?(coder: NSCoder) { fatalError() }

  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
  override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set() }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == UInt16(kVK_Escape) { cancel() }
  }
  override func rightMouseDown(with event: NSEvent) { cancel() }

  override func mouseDown(with event: NSEvent) {
    origin = convert(event.locationInWindow, from: nil)
    region = nil
    needsDisplay = true
  }
  override func mouseDragged(with event: NSEvent) {
    guard let origin else { return }
    region = Self.region(origin, convert(event.locationInWindow, from: nil), in: bounds)
    needsDisplay = true
  }
  override func mouseUp(with event: NSEvent) {
    mouseDragged(with: event)
    origin = nil
    guard let region, region.width >= Self.minimum, region.height >= Self.minimum else {
      region = nil
      needsDisplay = true
      return
    }
    // Let AppKit finish this event before the window closes.
    DispatchQueue.main.async { [select] in select(region) }
  }

  /// Whole points keep the captured pixels unscaled.
  static func region(_ a: NSPoint, _ b: NSPoint, in bounds: NSRect) -> NSRect {
    NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
      .intersection(bounds).integral.intersection(bounds)
  }

  override func draw(_ dirtyRect: NSRect) {
    let shade = NSBezierPath(rect: bounds)
    if let region { shade.appendRect(region) }
    shade.windingRule = .evenOdd
    NSColor.black.withAlphaComponent(0.35).setFill()
    shade.fill()
    if let region {
      // Nearly clear, so the window server still sends clicks here.
      NSColor.white.withAlphaComponent(0.01).setFill()
      region.fill()
      NSColor.white.setStroke()
      let line = NSBezierPath(rect: region.insetBy(dx: 0.5, dy: 0.5))
      line.lineWidth = 1
      line.stroke()
    }
    let small = region.map { $0.width < Self.minimum || $0.height < Self.minimum } ?? true
    guard small else { return }
    let text = NSAttributedString(
      string: "Drag over the area to scroll  ·  Esc to cancel",
      attributes: [
        .font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor.white,
      ])
    let size = text.size()
    let pill = NSRect(
      x: bounds.midX - size.width / 2 - 16, y: bounds.maxY - 120, width: size.width + 32,
      height: size.height + 16)
    NSColor.black.withAlphaComponent(0.7).setFill()
    NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
    text.draw(at: NSPoint(x: pill.minX + 16, y: pill.minY + 8))
  }
}

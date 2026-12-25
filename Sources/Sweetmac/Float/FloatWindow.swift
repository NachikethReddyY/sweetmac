import AppKit
import ScreenCaptureKit

/// Receives frames away from the main thread. macOS sends one only when the window has changed.
private final class FloatOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  /// The frame, and the share of it that differs from the one before.
  var frame: (@Sendable (IOSurface, Double) -> Void)?
  var stopped: (@Sendable () -> Void)?

  func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, buffer.isValid,
      let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]])?.first,
      let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
      let pixels = CMSampleBufferGetImageBuffer(buffer),
      let surface = CVPixelBufferGetIOSurface(pixels)?.takeUnretainedValue()
    else { return }
    let size = CGFloat(CVPixelBufferGetWidth(pixels) * CVPixelBufferGetHeight(pixels))
    let dirty = (info[.dirtyRects] as? [NSDictionary] ?? [])
      .compactMap { CGRect(dictionaryRepresentation: $0) }
      .reduce(CGFloat(0)) { $0 + $1.width * $1.height }
    frame?(surface as IOSurface, size > 0 ? Double(dirty / size) : 1)
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) { stopped?() }
}

/// What a picture can be of.
enum FloatTarget: Equatable {
  case window(CGWindowID)
  case screen(CGDirectDisplayID)
}

struct FloatSource {
  let target: FloatTarget
  let filter: SCContentFilter
  let size: CGSize
  let title: String
  /// Empty for a screen.
  let appID: String
  let window: SCWindow?
  /// The picture is of the video in a window, and can play and pause it.
  let video: Bool

  init(window: SCWindow, video: Bool) {
    target = .window(window.windowID)
    filter = SCContentFilter(desktopIndependentWindow: window)
    size = window.frame.size
    title = [window.owningApplication?.applicationName, window.title].compactMap { $0 }.filter { !$0.isEmpty }
      .joined(separator: " — ")
    appID = window.owningApplication?.bundleIdentifier ?? ""
    self.window = window
    self.video = video
  }

  init(display: SCDisplay, excluding apps: [SCRunningApplication], name: String) {
    target = .screen(display.displayID)
    filter = SCContentFilter(display: display, excludingApplications: apps, exceptingWindows: [])
    size = display.frame.size
    title = name
    appID = ""
    window = nil
    video = false
  }
}

/// One floating picture of a window, its video or a screen.
@MainActor final class FloatWindow: NSObject, NSWindowDelegate {
  static let rates = [1, 5, 15, 30, 60]
  /// How long a window stays still before Sweetmac says so.
  static let quiet: TimeInterval = 10

  private let source: FloatSource
  var target: FloatTarget { source.target }
  var isVideo: Bool { source.video }
  var isScreen: Bool { if case .screen = target { true } else { false } }
  private unowned let controller: FloatController
  private let output = FloatOutput()
  private var stream: SCStream?
  private var size: CGSize
  private(set) var crop: CGRect
  private(set) var rate: Int
  private(set) var paused = false
  private(set) var watching = false
  private var changed = Date()
  private var idle = false
  private var closed = false
  let panel: Panel
  private let view = FloatView()

  init(_ source: FloatSource, crop: CGRect, rate: Int, frame: CGRect, controller: FloatController) {
    self.source = source
    self.controller = controller
    self.crop = crop
    self.rate = rate
    size = source.size
    panel = Panel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered,
      defer: false)
    super.init()
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.minSize = CGSize(width: 120, height: 60)
    panel.contentAspectRatio = frame.size
    panel.delegate = self
    view.owner = self
    view.playsVideo = source.video
    panel.contentView = view
    view.show(crop: crop)
  }

  var title: String { source.title }
  var appID: String { source.appID }

  private var configuration: SCStreamConfiguration {
    let configuration = SCStreamConfiguration()
    let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
    configuration.width = Int(size.width * scale)
    configuration.height = Int(size.height * scale)
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(rate))
    // A mirrored screen is hard to follow without the pointer.
    configuration.showsCursor = isScreen
    configuration.ignoreShadowsSingleWindow = true
    configuration.queueDepth = 5
    return configuration
  }

  func start() async throws {
    output.frame = { [weak self] surface, share in
      nonisolated(unsafe) let surface = surface
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.draw(surface, changed: share) } }
    }
    output.stopped = { [weak self] in
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.close() } }
    }
    let stream = SCStream(
      filter: source.filter, configuration: configuration, delegate: output)
    try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: .global(qos: .userInitiated))
    try await stream.startCapture()
    // It may have been closed while starting.
    guard !closed else { return try await stream.stopCapture() }
    self.stream = stream
    panel.orderFrontRegardless()
  }

  private func draw(_ surface: IOSurface, changed share: Double) {
    guard !paused else { return }
    view.show(surface: surface)
    // A blinking cursor shouldn't count as news.
    guard share > 0.002 else { return }
    changed = Date()
    if idle {
      idle = false
      view.badge = watching ? "Changed" : nil
      if watching { NSSound(named: "Tink")?.play() }
    }
  }

  /// Called about once a second.
  func tick(sizeNow: CGSize?) {
    guard let sizeNow else { return close() }
    if sizeNow != size {
      size = sizeNow
      stream?.updateConfiguration(configuration) { _ in }
      resize(width: panel.frame.width)
    }
    if watching && !idle && !paused && Date().timeIntervalSince(changed) >= Self.quiet {
      idle = true
      view.badge = "Still for \(Int(Self.quiet))s"
      NSSound(named: "Glass")?.play()
    }
  }

  // MARK: Changes

  /// Keeps the width and gives the panel the shape of what it shows.
  private func resize(width: CGFloat) {
    let shown = CGSize(width: size.width * crop.width, height: size.height * crop.height)
    guard shown.width > 0 else { return }
    let height = (width * shown.height / shown.width).rounded()
    panel.contentAspectRatio = CGSize(width: width, height: height)
    var frame = panel.frame
    frame.origin.y = frame.maxY - height
    frame.size = CGSize(width: width, height: height)
    panel.setFrame(frame, display: true)
  }

  func set(crop new: CGRect) {
    let reshaped = abs(new.width / new.height - crop.width / crop.height) > 0.001
    crop = new
    view.show(crop: new)
    if reshaped { resize(width: panel.frame.width) }
  }

  func set(rate new: Int) {
    rate = new
    stream?.updateConfiguration(configuration) { _ in }
    controller.remember(rate: new, for: appID)
  }

  func togglePause() {
    paused.toggle()
    view.badge = paused ? "Paused" : nil
    changed = Date()
  }

  func toggleWatch() {
    watching.toggle()
    changed = Date()
    idle = false
    view.badge = watching ? "Watching" : nil
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
      if self?.view.badge == "Watching" { self?.view.badge = nil }
    }
  }

  /// Plays or pauses with the keyboard's own key, which reaches whatever macOS has as playing.
  func playPause() {
    guard AXIsProcessTrusted() else { return reveal() }
    DockSound.press(.play)
  }

  /// Brings the real window forward.
  func reveal() {
    guard let real = source.window, let process = real.owningApplication?.processID else { return }
    if AXIsProcessTrusted() {
      var value: CFTypeRef?
      let app = AXUIElementCreateApplication(process)
      AXUIElementSetMessagingTimeout(app, 0.25)
      if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
        let windows = value as? [AXUIElement]
      {
        let match = windows.first { window in
          var title: CFTypeRef?
          AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
          return title as? String == real.title
        }
        if let match { AXUIElementPerformAction(match, kAXRaiseAction as CFString) }
      }
    }
    // A panel never makes Sweetmac active, and macOS ignores `activate()` from an app that isn't.
    if let url = NSRunningApplication(processIdentifier: process)?.bundleURL {
      NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
  }

  func close() {
    guard !closed else { return }
    closed = true
    stream?.stopCapture { _ in }
    stream = nil
    panel.orderOut(nil)
    controller.closed(self)
  }
}

/// Draws the frames and takes the pointer and keys.
final class FloatView: NSView {
  weak var owner: FloatWindow?
  private let picture = CALayer()
  private let label = NSTextField(labelWithString: "")
  private let closeButton = NSButton()
  private let playButton = NSButton()
  var playsVideo = false
  private var area: NSTrackingArea?

  var badge: String? {
    didSet {
      label.stringValue = badge.map { "  \($0)  " } ?? ""
      label.isHidden = badge == nil
      label.sizeToFit()
      needsLayout = true
    }
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 10
    layer?.masksToBounds = true
    layer?.backgroundColor = NSColor.black.cgColor
    layer?.borderWidth = 0.5
    layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
    picture.contentsGravity = .resize
    layer?.addSublayer(picture)
    label.isHidden = true
    label.textColor = .white
    label.font = .systemFont(ofSize: 11, weight: .semibold)
    label.wantsLayer = true
    label.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
    label.layer?.cornerRadius = 7
    addSubview(label)
    closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")?
      .withSymbolConfiguration(.init(pointSize: 17, weight: .medium).applying(.init(paletteColors: [.white, .black.withAlphaComponent(0.65)])))
    closeButton.isBordered = false
    closeButton.target = self
    closeButton.action = #selector(dismiss)
    closeButton.isHidden = true
    addSubview(closeButton)
    playButton.image = NSImage(systemSymbolName: "playpause.circle.fill", accessibilityDescription: "Play or pause")?
      .withSymbolConfiguration(.init(pointSize: 34, weight: .medium).applying(.init(paletteColors: [.white, .black.withAlphaComponent(0.65)])))
    playButton.isBordered = false
    playButton.target = self
    playButton.action = #selector(playPause)
    playButton.toolTip = "Play or pause"
    playButton.isHidden = true
    addSubview(playButton)
  }

  required init?(coder: NSCoder) { nil }

  func show(surface: IOSurface) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    picture.contents = surface
    CATransaction.commit()
  }

  /// Layers count up from the bottom; the crop counts down from the top.
  func show(crop: CGRect) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    picture.contentsRect = CGRect(x: crop.minX, y: 1 - crop.maxY, width: crop.width, height: crop.height)
    CATransaction.commit()
  }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    picture.frame = bounds
    CATransaction.commit()
    closeButton.frame = CGRect(x: 5, y: bounds.maxY - 27, width: 22, height: 22)
    playButton.frame = CGRect(x: bounds.midX - 22, y: bounds.midY - 22, width: 44, height: 44)
    label.setFrameOrigin(CGPoint(x: bounds.maxX - label.frame.width - 6, y: bounds.maxY - label.frame.height - 6))
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let area { removeTrackingArea(area) }
    let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
    addTrackingArea(area)
    self.area = area
  }
  override func mouseEntered(with event: NSEvent) {
    closeButton.isHidden = false
    playButton.isHidden = !playsVideo
  }
  override func mouseExited(with event: NSEvent) {
    closeButton.isHidden = true
    playButton.isHidden = true
  }

  @objc private func playPause() { owner?.playPause() }

  @objc private func dismiss() { owner?.close() }

  /// Where the pointer is, as fractions of the picture from its top left.
  private func spot(_ event: NSEvent) -> CGPoint {
    let point = convert(event.locationInWindow, from: nil)
    return CGPoint(x: point.x / max(1, bounds.width), y: 1 - point.y / max(1, bounds.height))
  }

  private func zoom(_ factor: CGFloat, at point: CGPoint) {
    guard let owner else { return }
    owner.set(crop: FloatCrop.zoom(owner.crop, by: factor, at: point))
  }

  private func pan(_ x: CGFloat, _ y: CGFloat) {
    guard let owner else { return }
    owner.set(crop: FloatCrop.pan(owner.crop, by: CGSize(width: -x / max(1, bounds.width), height: -y / max(1, bounds.height))))
  }

  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    window?.makeKey()
    window?.makeFirstResponder(self)
    if event.clickCount == 2 {
      if event.modifierFlags.contains(.command) { owner?.set(crop: FloatCrop.whole) } else { owner?.reveal() }
    } else if !event.modifierFlags.contains(.command) {
      window?.performDrag(with: event)
    }
  }

  // ⌘-drag moves around a zoomed picture.
  override func mouseDragged(with event: NSEvent) {
    if event.modifierFlags.contains(.command) { pan(event.deltaX, event.deltaY) }
  }

  override func scrollWheel(with event: NSEvent) {
    if event.modifierFlags.contains(.command) {
      zoom(1 + event.scrollingDeltaY / 200, at: spot(event))
    } else {
      pan(event.scrollingDeltaX, event.scrollingDeltaY)
    }
  }

  override func magnify(with event: NSEvent) { zoom(1 + event.magnification, at: spot(event)) }

  override func keyDown(with event: NSEvent) {
    let middle = CGPoint(x: 0.5, y: 0.5)
    switch event.charactersIgnoringModifiers {
    case " ": if playsVideo { owner?.playPause() } else { owner?.togglePause() }
    case "=", "+": zoom(1.25, at: middle)
    case "-": zoom(0.8, at: middle)
    case "0": owner?.set(crop: FloatCrop.whole)
    case "d": owner?.toggleWatch()
    case "\u{7F}", "\u{1B}": owner?.close()
    default: super.keyDown(with: event)
    }
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    guard let owner else { return nil }
    let menu = NSMenu()
    func item(_ title: String, _ action: Selector, on: Bool = false, tag: Int = 0, into target: NSMenu) {
      let item = target.addItem(withTitle: title, action: action, keyEquivalent: "")
      item.target = self
      item.state = on ? .on : .off
      item.tag = tag
    }
    if playsVideo { item("Play or Pause Video", #selector(playPause), into: menu) }
    if !owner.isScreen { item("Show Window", #selector(showSource), into: menu) }
    item(owner.paused ? "Resume" : "Pause", #selector(pause), into: menu)
    item("Tell Me When It Stops Changing", #selector(watch), on: owner.watching, into: menu)
    let rates = NSMenu()
    for rate in FloatWindow.rates {
      item("\(rate) fps", #selector(pickRate(_:)), on: owner.rate == rate, tag: rate, into: rates)
    }
    menu.addItem(withTitle: "Frame Rate", action: nil, keyEquivalent: "").submenu = rates
    item(owner.isScreen ? "Show Whole Screen" : "Show Whole Window", #selector(reset), into: menu)
    menu.addItem(.separator())
    item("Close", #selector(dismiss), into: menu)
    return menu
  }

  @objc private func showSource() { owner?.reveal() }
  @objc private func pause() { owner?.togglePause() }
  @objc private func watch() { owner?.toggleWatch() }
  @objc private func reset() { owner?.set(crop: FloatCrop.whole) }
  @objc private func pickRate(_ sender: NSMenuItem) { owner?.set(rate: sender.tag) }
}

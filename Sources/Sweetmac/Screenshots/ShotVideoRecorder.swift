import AVFoundation
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ScreenCaptureKit
import SwiftUI
import VideoToolbox

enum ShotVideoTarget: Hashable {
  case display(CGDirectDisplayID)
  case window(CGWindowID)
  case area
}

struct ShotVideoOptions {
  var target = ShotVideoTarget.display(CGMainDisplayID())
  var frameRate = 30
  var systemAudio = false
  var showsClicks = true
  var smartZooms = true
  /// Leaves the pointer out of the picture and records its path, to be drawn smoothly later.
  var smoothCursor = false
  var countdown = 3
  // Off at every launch: these need a deliberate choice.
  var microphone = false
  var camera = false
  var shortcuts = false
}

/// Owns the one active recording. It outlives the page that started it.
@MainActor final class ShotRecorder: NSObject, ObservableObject {
  static let shared = ShotRecorder()

  enum Phase: Equatable {
    case idle, preparing, countdown(Int), recording, paused, finishing
  }

  @Published private(set) var phase = Phase.idle {
    didSet {
      KeepAwake.shared.hold(.recording, isActive)
      if phase == .finishing {
        for case let shade as ShotVideoShadePanel in panels { shade.orderOut(nil) }
      }
    }
  }
  @Published var options = ShotVideoOptions()

  private var onRecorded: ((URL) -> Void)?
  private var work: Task<Void, Never>?
  private var stream: SCStream?
  private var writer: ShotVideoWriter?
  private var capture: ShotVideoCapture?
  private var panels: [NSPanel] = []
  private var bubble: NSPanel?
  private var monitors: [Any] = []
  private var cursorTimer: Timer?
  private var timeline = ShotVideoTimeline()
  private var captureRect: () -> CGRect? = { nil }
  private var windowSize = CGSize.zero
  private weak var hidden: NSWindow?

  var isActive: Bool { phase != .idle }
  var elapsed: Double { writer?.elapsed ?? 0 }

  // MARK: Controls

  func start(hiding window: NSWindow? = nil, onRecorded: @escaping (URL) -> Void) {
    guard phase == .idle else { return }
    self.onRecorded = onRecorded
    hidden = window
    begin(options)
  }

  /// Finishes and delivers a running recording, or cancels one that hasn't started.
  func stop() {
    switch phase {
    case .preparing, .countdown: work?.cancel()
    case .recording, .paused: finish()
    case .idle, .finishing: break
    }
  }

  func togglePause() {
    if phase == .recording {
      writer?.pause()
      phase = .paused
    } else if phase == .paused {
      writer?.resume()
      phase = .recording
    }
  }

  func discard() {
    guard phase == .recording || phase == .paused else { return stop() }
    phase = .finishing
    Task {
      await tearDown()
      reset(showing: true)
    }
  }

  func restart() {
    guard phase == .recording || phase == .paused, let options = active else { return }
    phase = .finishing
    Task {
      await tearDown()
      phase = .idle
      begin(options, area: area)
    }
  }

  private var active: ShotVideoOptions?
  private var area: (NSScreen, CGRect)?

  // MARK: Starting

  private func begin(_ options: ShotVideoOptions, area chosen: (NSScreen, CGRect)? = nil) {
    phase = .preparing
    active = options
    work = Task {
      do {
        try await prepare(options, area: chosen)
        phase = .recording
      } catch {
        await tearDown()
        reset(showing: true)
        if !(error is CancellationError) { show("Couldn’t start recording", error) }
      }
      work = nil
    }
  }

  private func prepare(_ options: ShotVideoOptions, area chosen: (NSScreen, CGRect)?) async throws {
    guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
      throw ShotVideoError.message(
        "Allow Sweetmac in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen Sweetmac if asked."
      )
    }
    if options.camera { try await Self.allow(.video) }
    if options.microphone { try await Self.allow(.audio) }
    if options.shortcuts {
      let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
      guard AXIsProcessTrustedWithOptions(prompt as CFDictionary) else {
        throw ShotVideoError.message(
          "To show shortcuts, allow Sweetmac in System Settings → Privacy & Security → Accessibility, or turn off Keyboard shortcuts."
        )
      }
    }
    try Task.checkCancellation()

    hidden?.orderOut(nil)
    area = chosen
    if options.target == .area, area == nil {
      area = await ShotVideoAreaPicker.pick()
      guard area != nil else { throw CancellationError() }
    }
    try Task.checkCancellation()

    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    var window: SCWindow?
    let screen: NSScreen
    switch options.target {
    case .display(let id):
      guard let match = NSScreen.screens.first(where: { $0.displayID == id }) else {
        throw ShotVideoError.message("That display is no longer connected.")
      }
      screen = match
    case .window(let id):
      guard let match = content.windows.first(where: { $0.windowID == id }) else {
        throw ShotVideoError.message("That window is no longer open. Choose another one.")
      }
      window = match
      let middle = CGPoint(x: match.frame.midX, y: match.frame.midY)
      screen =
        NSScreen.screens.first { CGDisplayBounds($0.displayID).contains(middle) }
        ?? NSScreen.screens[0]
    case .area: screen = area!.0
    }

    if options.camera || options.microphone {
      capture = try ShotVideoCapture(camera: options.camera, microphone: options.microphone)
      await capture?.run()
      try Task.checkCancellation()
    }
    if let area { shadeOutside(area.1, on: screen) }
    showPanels(on: screen, camera: options.camera)
    if options.countdown > 0 {
      let big = panel(NSHostingView(rootView: ShotVideoCountdown()))
      big.ignoresMouseEvents = true
      big.hasShadow = false
      big.setFrameOrigin(
        NSPoint(
          x: screen.frame.midX - big.frame.width / 2, y: screen.frame.midY - big.frame.height / 2))
      big.orderFrontRegardless()
      for count in stride(from: options.countdown, to: 0, by: -1) {
        phase = .countdown(count)
        try await Task.sleep(for: .seconds(1))
      }
      big.close()
      panels.removeAll { $0 === big }
    }
    phase = .preparing

    // Fetch again now that Sweetmac's own panels are on screen and can be left out.
    let filter: SCContentFilter
    let configuration = SCStreamConfiguration()
    let points: CGSize
    var scale = screen.backingScaleFactor
    if let window {
      filter = SCContentFilter(desktopIndependentWindow: window)
      points = window.frame.size
      scale = CGFloat(filter.pointPixelScale)
      configuration.ignoreShadowsSingleWindow = true
      let id = window.windowID
      let original = window.frame.size
      windowSize = original
      captureRect = {
        // Skip clicks on other windows lying on top of this one.
        guard NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
          == Int(id)
        else { return nil }
        return Self.frame(of: id, original: original)
      }
    } else {
      let current = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
      guard let display = current.displays.first(where: { $0.displayID == screen.displayID })
      else { throw ShotVideoError.message("That display is no longer connected.") }
      let own = Set(panels.map { CGWindowID($0.windowNumber) })
      filter = SCContentFilter(
        display: display, excludingWindows: current.windows.filter { own.contains($0.windowID) })
      var rect = CGRect(origin: .zero, size: screen.frame.size)
      if let area {
        rect = area.1
        configuration.sourceRect = rect
      }
      points = rect.size
      let bounds = CGDisplayBounds(screen.displayID)
      let global = rect.offsetBy(dx: bounds.minX, dy: bounds.minY)
      captureRect = { global }
    }
    let native = CGSize(width: points.width * scale, height: points.height * scale)
    let writer = try Self.makeWriter(native: native, options: options)
    self.writer = writer
    let size = writer.size
    configuration.width = Int(size.width)
    configuration.height = Int(size.height)
    configuration.minimumFrameInterval = CMTime(
      value: 1, timescale: CMTimeScale(options.frameRate))
    configuration.queueDepth = 4
    configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
    configuration.colorSpaceName = CGColorSpace.itur_709
    configuration.showsCursor = !options.smoothCursor
    configuration.capturesAudio = options.systemAudio
    configuration.excludesCurrentProcessAudio = true
    configuration.sampleRate = 48_000
    configuration.channelCount = 2

    writer.onFailure = { [weak self, weak writer] error in
      Task { @MainActor in
        guard let self, let writer, self.writer === writer,
          self.phase == .recording || self.phase == .paused
        else { return }
        self.fail(error)
      }
    }
    capture?.deliver(to: writer)
    let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
    try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writer.queue)
    if options.systemAudio {
      try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writer.queue)
    }
    timeline = ShotVideoTimeline(
      showsClicks: options.showsClicks, smartZooms: options.smartZooms,
      frameRate: options.frameRate)
    if options.smoothCursor {
      timeline.cursor = []
      timeline.pointWidth = points.width
    }
    try await stream.startCapture()
    self.stream = stream
    try Task.checkCancellation()
    watch(options)
  }

  private static func makeWriter(native: CGSize, options: ShotVideoOptions) throws -> ShotVideoWriter {
    let size = ShotVideoSource.fit(native, longest: .infinity)
    func writer(_ size: CGSize, codec: AVVideoCodecType = .h264) throws -> ShotVideoWriter {
      let url = newURL()
      do {
        return try ShotVideoWriter(
          url: url, size: size, frameRate: options.frameRate, systemAudio: options.systemAudio,
          microphone: options.microphone, camera: options.camera, codec: codec)
      } catch {
        try? FileManager.default.removeItem(at: url)
        throw error
      }
    }
    if max(size.width, size.height) > 3840, supportsNativeHEVC(size),
      let nativeWriter = try? writer(size, codec: .hevc)
    {
      return nativeWriter
    }
    return try writer(ShotVideoSource.fit(native, longest: 3840))
  }

  private static func supportsNativeHEVC(_ size: CGSize) -> Bool {
    var session: VTCompressionSession?
    let status = VTCompressionSessionCreate(
      allocator: nil, width: Int32(size.width), height: Int32(size.height), codecType: kCMVideoCodecType_HEVC,
      encoderSpecification: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary,
      imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
      compressionSessionOut: &session)
    guard status == noErr, let session else { return false }
    defer { VTCompressionSessionInvalidate(session) }
    return VTCompressionSessionPrepareToEncodeFrames(session) == noErr
  }

  static func newURL() -> URL {
    let stamp = Date().formatted(.iso8601.timeZoneSeparator(.omitted))
      .replacingOccurrences(of: ":", with: "-")
    return FileManager.default.temporaryDirectory
      .appendingPathComponent("Recording \(stamp) \(UUID().uuidString.prefix(4)).mov")
  }

  private static func allow(_ type: AVMediaType) async throws {
    let name = type == .video ? "camera" : "microphone"
    // macOS ends any app that asks without an explanation in its Info.plist.
    let key = type == .video ? "NSCameraUsageDescription" : "NSMicrophoneUsageDescription"
    guard Bundle.main.object(forInfoDictionaryKey: key) != nil else {
      throw ShotVideoError.message("This build of Sweetmac can’t use the \(name).")
    }
    guard await AVCaptureDevice.requestAccess(for: type) else {
      throw ShotVideoError.message(
        "Allow Sweetmac to use the \(name) in System Settings → Privacy & Security, or turn it off for this recording."
      )
    }
  }

  // MARK: Clicks and shortcuts

  private func watch(_ options: ShotVideoOptions) {
    if options.smoothCursor { followCursor(window: options.target) }
    var events: NSEvent.EventTypeMask = []
    if options.showsClicks || options.smartZooms {
      events.formUnion([.leftMouseDown, .rightMouseDown])
    }
    if options.shortcuts { events.formUnion([.keyDown, .systemDefined]) }
    guard !events.isEmpty else { return }
    if let monitor = NSEvent.addGlobalMonitorForEvents(
      matching: events, handler: { [weak self] event in
        MainActor.assumeIsolated { self?.note(event) }
      })
    {
      monitors.append(monitor)
    }
    if let monitor = NSEvent.addLocalMonitorForEvents(
      matching: events, handler: { [weak self] event in
        MainActor.assumeIsolated { self?.note(event) }
        return event
      })
    {
      monitors.append(monitor)
    }
  }

  /// Runs only while recording. A window can move, so its frame is checked a few times a second.
  private func followCursor(window target: ShotVideoTarget) {
    var bounds: CGRect?
    var ticks = 0
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.phase == .recording,
          let time = self.writer?.movieTime(at: CMClockGetTime(CMClockGetHostTimeClock()).seconds),
          let primary = NSScreen.screens.first
        else { return }
        if case .window(let id) = target {
          if ticks % 10 == 0 { bounds = Self.frame(of: id, original: self.windowSize) }
          ticks += 1
        } else {
          bounds = self.captureRect()
        }
        guard let rect = bounds, rect.width > 0, rect.height > 0 else { return }
        let pointer = NSEvent.mouseLocation
        self.timeline.addCursor(
          time: time, x: (pointer.x - rect.minX) / rect.width,
          y: (primary.frame.maxY - pointer.y - rect.minY) / rect.height)
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    cursorTimer = timer
  }

  /// The part of the screen the recording shows, for a window that started at `original` size.
  private static func frame(of id: CGWindowID, original: CGSize) -> CGRect? {
    guard let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
      let bounds = info.first?[kCGWindowBounds as String] as? [String: Any],
      let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
    else { return nil }
    // A window enlarged while recording is scaled down to fit the original size.
    let shrink = min(1, original.width / frame.width, original.height / frame.height)
    return CGRect(
      origin: frame.origin,
      size: CGSize(width: original.width / shrink, height: original.height / shrink))
  }

  private func note(_ event: NSEvent) {
    guard phase == .recording, !panels.contains(where: { $0 === event.window }),
      let time = writer?.movieTime(at: event.timestamp)
    else { return }
    if event.type == .systemDefined, event.subtype.rawValue == 8 {
      guard !IsSecureEventInputEnabled(), let media = LevelKeyEvent.media(event.data1),
        media.down, !media.repeats else { return }
      appendMediaKey(media.key, at: time)
    } else if event.type == .keyDown {
      guard !event.isARepeat, !IsSecureEventInputEnabled(),
        let label = ShotVideoKeys.label(
          event.modifierFlags, keyCode: event.keyCode,
          characters: event.charactersIgnoringModifiers)
      else { return }
      timeline.shortcuts.append(ShotVideoShortcut(time: time, label: label))
    } else if [.leftMouseDown, .rightMouseDown].contains(event.type),
      let point = event.cgEvent?.location, let rect = captureRect(), rect.contains(point) {
      timeline.clicks.append(
        ShotVideoClick(
          time: time, x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
      )
    }
  }

  func noteHandledMediaKey(_ key: LevelKey) {
    guard phase == .recording, active?.shortcuts == true, !IsSecureEventInputEnabled(),
      let time = writer?.movieTime(at: ProcessInfo.processInfo.systemUptime)
    else { return }
    appendMediaKey(key, at: time)
  }

  private func appendMediaKey(_ key: LevelKey, at time: Double) {
    let label: String
    switch key {
    case .volumeUp: label = "Volume Up"
    case .volumeDown: label = "Volume Down"
    case .mute: label = "Mute"
    case .brightnessUp: label = "Brightness Up"
    case .brightnessDown: label = "Brightness Down"
    }
    if let previous = timeline.shortcuts.last, previous.label == label, time - previous.time < 0.18 {
      return
    }
    timeline.shortcuts.append(ShotVideoShortcut(time: time, label: label))
  }

  // MARK: Ending

  private func finish() {
    guard let writer else { return }
    phase = .finishing
    if let bubble, let screen = bubble.screen {
      let left = bubble.frame.midX < screen.frame.midX
      let top = bubble.frame.midY > screen.frame.midY
      timeline.corner = top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
    }
    let timeline = timeline
    Task {
      do {
        // Close the movie at the moment Stop was pressed, then release the devices.
        try await writer.finish()
        self.writer = nil
        await tearDown()
        // The movie still plays if its clicks and camera can't be described.
        try? await Task.detached { try timeline.embed(in: writer.url) }.value
        let deliver = onRecorded
        reset(showing: false)
        deliver?(writer.url)
      } catch {
        self.writer = writer
        fail(error)
      }
    }
  }

  private func fail(_ error: Error) {
    phase = .finishing
    Task {
      await tearDown()
      reset(showing: true)
      show("Recording stopped", error)
    }
  }

  /// Stops every device and deletes an unfinished movie.
  private func tearDown() async {
    for monitor in monitors { NSEvent.removeMonitor(monitor) }
    monitors = []
    cursorTimer?.invalidate()
    cursorTimer = nil
    for panel in panels { panel.close() }
    panels = []
    bubble = nil
    let stream = stream
    self.stream = nil
    try? await stream?.stopCapture()
    await capture?.stop()
    capture = nil
    writer?.cancel()
    writer = nil
    captureRect = { nil }
  }

  private func reset(showing: Bool) {
    if showing { hidden?.makeKeyAndOrderFront(nil) } else { hidden?.orderBack(nil) }
    hidden = nil
    onRecorded = nil
    active = nil
    area = nil
    phase = .idle
  }

  private func show(_ title: String, _ error: Error) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = error.localizedDescription
    NSApp.activate(ignoringOtherApps: true)
    alert.runModal()
  }

  // MARK: Panels

  private func shadeOutside(_ selection: CGRect, on selectedScreen: NSScreen) {
    for screen in NSScreen.screens {
      let opening = screen.displayID == selectedScreen.displayID ? selection : .zero
      let view = ShotVideoShade(frame: CGRect(origin: .zero, size: screen.frame.size), opening: opening)
      let shade = panel(view, shade: true)
      shade.setFrame(screen.frame, display: true)
      shade.orderFrontRegardless()
    }
  }

  private func showPanels(on screen: NSScreen, camera: Bool) {
    let bounds = screen.visibleFrame
    let controls = panel(NSHostingView(rootView: ShotVideoControls()))
    controls.setFrameOrigin(
      NSPoint(x: bounds.midX - controls.frame.width / 2, y: bounds.minY + 24))
    if camera, let session = capture?.session {
      let view = ShotVideoCameraView(session: session)
      view.setFrameSize(NSSize(width: 190, height: 190))
      let bubble = panel(view)
      bubble.setFrameOrigin(NSPoint(x: bounds.maxX - 214, y: bounds.minY + 24))
      self.bubble = bubble
    }
    for panel in panels { panel.orderFrontRegardless() }
  }

  private func panel(_ view: NSView, shade: Bool = false) -> NSPanel {
    let style: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
    let panel = shade
      ? ShotVideoShadePanel(contentRect: .zero, styleMask: style, backing: .buffered, defer: false)
      : NSPanel(contentRect: .zero, styleMask: style, backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = !shade
    panel.hidesOnDeactivate = false
    panel.isMovableByWindowBackground = !shade
    panel.ignoresMouseEvents = shade
    panel.level = shade ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1) : .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    let size = shade || view is ShotVideoCameraView ? view.frame.size : view.fittingSize
    panel.contentView = view
    panel.setContentSize(size)
    panels.append(panel)
    return panel
  }
}

private final class ShotVideoShadePanel: NSPanel {
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class ShotVideoShade: NSView {
  private let opening: CGRect

  init(frame: CGRect, opening: CGRect) {
    self.opening = opening
    super.init(frame: frame)
  }

  required init?(coder: NSCoder) { nil }

  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    let mask = NSBezierPath(rect: bounds)
    if !opening.isEmpty { mask.appendRect(opening) }
    mask.windingRule = .evenOdd
    NSColor.black.withAlphaComponent(0.38).setFill()
    mask.fill()
  }
}

extension ShotRecorder: SCStreamDelegate {
  /// The system's own Stop button, a disconnected display or a closed window ends up here.
  nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
    let id = ObjectIdentifier(stream)
    Task { @MainActor in
      guard let current = self.stream, ObjectIdentifier(current) == id else { return }
      self.stop()
    }
  }
}

extension NSScreen {
  var displayID: CGDirectDisplayID {
    (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
  }
}

// MARK: - Camera and microphone

private final class ShotVideoCapture: @unchecked Sendable {
  let session = AVCaptureSession()
  private let video = AVCaptureVideoDataOutput()
  private let audio = AVCaptureAudioDataOutput()
  private let queue = DispatchQueue(label: "com.nachikethreddyy.sweetmac.capture")

  init(camera: Bool, microphone: Bool) throws {
    session.beginConfiguration()
    defer { session.commitConfiguration() }
    func add(_ type: AVMediaType, _ output: AVCaptureOutput, _ name: String) throws {
      guard let device = AVCaptureDevice.default(for: type) else {
        throw ShotVideoError.message("No \(name) is connected.")
      }
      let input = try AVCaptureDeviceInput(device: device)
      guard session.canAddInput(input) else {
        throw ShotVideoError.message("The \(name) is unavailable.")
      }
      session.addInput(input)
      guard session.canAddOutput(output) else {
        throw ShotVideoError.message("The \(name) is unavailable.")
      }
      session.addOutput(output)
    }
    if camera {
      try add(.video, video, "camera")
      if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
      video.videoSettings = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
      ]
    }
    if microphone {
      try add(.audio, audio, "microphone")
      // A fixed format keeps the file valid if the input device changes.
      audio.audioSettings = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
      ]
    }
  }

  func run() async {
    await withCheckedContinuation { continuation in
      queue.async {
        self.session.startRunning()
        continuation.resume()
      }
    }
  }

  func deliver(to writer: ShotVideoWriter) {
    writer.captureClock = session.synchronizationClock
    video.setSampleBufferDelegate(writer, queue: writer.queue)
    audio.setSampleBufferDelegate(writer, queue: writer.queue)
  }

  func stop() async {
    await withCheckedContinuation { continuation in
      queue.async {
        self.session.stopRunning()
        continuation.resume()
      }
    }
  }
}

private final class ShotVideoCameraView: NSView {
  private let preview: AVCaptureVideoPreviewLayer

  init(session: AVCaptureSession) {
    preview = AVCaptureVideoPreviewLayer(session: session)
    super.init(frame: .zero)
    wantsLayer = true
    preview.videoGravity = .resizeAspectFill
    preview.masksToBounds = true
    preview.borderColor = NSColor.white.cgColor
    preview.borderWidth = 3
    layer?.addSublayer(preview)
    if let connection = preview.connection, connection.isVideoMirroringSupported {
      connection.automaticallyAdjustsVideoMirroring = false
      connection.isVideoMirrored = true
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel("Camera preview")
  }
  required init?(coder: NSCoder) { nil }

  override var mouseDownCanMoveWindow: Bool { true }

  override func layout() {
    super.layout()
    preview.frame = bounds
    preview.cornerRadius = bounds.width / 2
  }
}

// MARK: - Recording controls

/// The countdown in the middle of the screen about to be recorded.
struct ShotVideoCountdown: View {
  @ObservedObject private var recorder = ShotRecorder.shared
  var preview: Int?

  private var count: Int? {
    if let preview { return preview }
    if case .countdown(let count) = recorder.phase { return count }
    return nil
  }

  var body: some View {
    Text(count.map(String.init) ?? "")
      .font(.system(size: 96, weight: .bold, design: .rounded)).monospacedDigit()
      .foregroundStyle(.white).frame(width: 180, height: 180)
      .background(.black.opacity(0.7), in: Circle())
      .accessibilityLabel("Recording starts in \(count ?? 0)")
  }
}

struct ShotVideoControls: View {
  @ObservedObject private var recorder = ShotRecorder.shared
  /// Stands in for the recorder's state when the bar is drawn for review.
  var preview: ShotRecorder.Phase?

  private var phase: ShotRecorder.Phase { preview ?? recorder.phase }
  private var live: Bool { phase == .recording || phase == .paused }

  var body: some View {
    HStack(spacing: 10) {
      Button {
        recorder.stop()
      } label: {
        Label(live ? "Stop" : "Cancel", systemImage: live ? "stop.fill" : "xmark")
          .font(.system(size: 14, weight: .semibold)).frame(width: 82, height: 32)
          .background(live ? Color.red : .white.opacity(0.18), in: Capsule())
          .contentShape(Capsule())
      }.help(live ? "Stop and Edit" : "Cancel")
        .accessibilityLabel(live ? "Stop recording" : "Cancel recording")
        .disabled(phase == .finishing)
      HStack(spacing: 7) {
        Circle().fill(phase == .recording ? Color.red : .gray).frame(width: 8, height: 8)
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
          Text(status).monospacedDigit().font(.system(size: 14, weight: .medium))
        }
      }.frame(width: 96, alignment: .leading)
      item(
        phase == .paused ? "Resume" : "Pause", phase == .paused ? "play.fill" : "pause.fill"
      ) { recorder.togglePause() }
      item("Start Over", "arrow.counterclockwise") { recorder.restart() }
      item("Delete Recording", "trash") { recorder.discard() }
    }
    .buttonStyle(.plain).foregroundStyle(.white).padding(6)
    .background(Color(white: 0.1), in: Capsule())
    .overlay(Capsule().strokeBorder(.white.opacity(0.16)))
    .fixedSize()
  }

  private var status: String {
    switch phase {
    case .countdown(let count): return "Starts in \(count)"
    case .recording, .paused: return Self.clock(recorder.elapsed)
    case .finishing: return "Saving…"
    case .idle, .preparing: return "Starting…"
    }
  }

  static func clock(_ seconds: Double) -> String {
    let whole = Int(seconds)
    return whole >= 3600
      ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
      : String(format: "%d:%02d", whole / 60, whole % 60)
  }

  private func item(_ name: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
    Button(action: run) {
      Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
        .frame(width: 32, height: 32).background(.white.opacity(0.12), in: Circle())
        .contentShape(Circle())
    }.help(name).accessibilityLabel(name).disabled(!live).opacity(live ? 1 : 0.4)
  }
}

// MARK: - Area selection

/// Dims every display until the person drags out an area or presses Escape.
@MainActor private final class ShotVideoAreaPicker {
  private static var current: ShotVideoAreaPicker?
  private var windows: [NSWindow] = []
  private var done: ((NSScreen, CGRect)?) -> Void

  /// The rectangle is in points from the display's top left corner.
  static func pick() async -> (NSScreen, CGRect)? {
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        current = ShotVideoAreaPicker { continuation.resume(returning: $0) }
        if Task.isCancelled { current?.end(nil) }
      }
    } onCancel: {
      Task { @MainActor in current?.end(nil) }
    }
  }

  private init(done: @escaping ((NSScreen, CGRect)?) -> Void) {
    self.done = done
    for screen in NSScreen.screens {
      let window = KeyWindow(
        contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.isOpaque = false
      window.backgroundColor = .clear
      window.level = .screenSaver
      window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      let view = AreaView()
      view.finish = { [weak self] rect in self?.end(rect.map { (screen, $0) }) }
      window.contentView = view
      window.setFrame(screen.frame, display: true)
      windows.append(window)
      window.orderFrontRegardless()
    }
    NSApp.activate(ignoringOtherApps: true)
    let pointer = NSEvent.mouseLocation
    let window = windows.first { $0.frame.contains(pointer) } ?? windows.first
    window?.makeKeyAndOrderFront(nil)
    window?.makeFirstResponder(window?.contentView)
  }

  private func end(_ result: (NSScreen, CGRect)?) {
    guard Self.current === self else { return }
    Self.current = nil
    for window in windows { window.close() }
    done(result)
  }

  private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
  }

  private final class AreaView: NSView {
    var finish: ((CGRect?) -> Void)?
    private var origin: CGPoint?
    private var area = CGRect.zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cancelOperation(_ sender: Any?) { finish?(nil) }
    override func keyDown(with event: NSEvent) {
      if event.keyCode == 53 { finish?(nil) } else { super.keyDown(with: event) }
    }
    override func mouseDown(with event: NSEvent) {
      origin = convert(event.locationInWindow, from: nil)
      area = .zero
    }
    override func mouseDragged(with event: NSEvent) {
      guard let origin else { return }
      let point = convert(event.locationInWindow, from: nil)
      area = CGRect(
        x: min(origin.x, point.x), y: min(origin.y, point.y), width: abs(point.x - origin.x),
        height: abs(point.y - origin.y)
      ).intersection(bounds)
      needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
      // Ignore a stray click and let the person drag again.
      if area.width >= 40, area.height >= 40 {
        finish?(area.integral.intersection(bounds))
      } else {
        area = .zero
        needsDisplay = true
      }
    }
    override func draw(_ dirtyRect: NSRect) {
      NSColor.black.withAlphaComponent(0.38).setFill()
      bounds.fill()
      if area.isEmpty {
        let text = NSAttributedString(
          string: "Drag to choose the area to record. Press Esc to cancel.",
          attributes: [
            .font: NSFont.systemFont(ofSize: 20, weight: .medium), .foregroundColor: NSColor.white,
          ])
        let size = text.size()
        text.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
      } else {
        // Nearly clear, so the window still receives the mouse.
        NSColor.black.withAlphaComponent(0.01).setFill()
        area.fill(using: .copy)
        NSColor.white.setStroke()
        NSBezierPath(rect: area.insetBy(dx: -0.5, dy: -0.5)).stroke()
      }
    }
  }
}

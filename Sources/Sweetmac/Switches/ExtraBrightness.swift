import AppKit
import Combine
import Metal

/// How far a display can go past its usual maximum, and when to leave it alone.
enum BrightnessRules {
  /// About what an XDR panel can hold over a whole white screen; its HDR peak is for small highlights only.
  static let most = 1.6
  /// Enough above white to ask macOS for headroom, too little to wash out the picture if none comes.
  static let asking = 1.05

  /// Every recent Mac display reports 2, which only borrows from the brightness slider.
  /// XDR displays report 16 and external HDR10 ones about 5.
  static func supports(potential: Double) -> Bool { potential > 2.5 }

  static func open(headroom: Double) -> Bool { headroom > asking }

  /// What everything on screen is multiplied by, never more than the display can show right now.
  static func multiplier(headroom: Double) -> Double { min(most, max(asking, headroom)) }

  static func tooLow(pluggedIn: Bool, battery: Int) -> Bool { !pluggedIn && battery <= 20 }
}

/// Raises whole displays past their usual maximum. Each gets a clear window that multiplies what is
/// beneath it, so nothing about the display itself changes and quitting or crashing leaves no trace.
@MainActor final class ExtraBrightness: ObservableObject {
  static let shared = ExtraBrightness()

  @Published private(set) var on = false
  @Published private(set) var supported = false
  /// The battery is too low to turn it on, or was when it stopped.
  @Published private(set) var lowBattery = false
  /// At least one display is giving the extra brightness.
  @Published private(set) var working = false
  @Published private(set) var capturing = false

  private var enabled = false
  private var asleep = false
  private var covers: [CGDirectDisplayID: BrightnessCover] = [:]
  private var timer: Timer?
  private var captures: AnyCancellable?

  private init() {
    supported = !Self.screens().isEmpty
    NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
    let workspace = NSWorkspace.shared.notificationCenter
    for (name, sleeping) in [
      (NSWorkspace.willSleepNotification, true), (NSWorkspace.screensDidSleepNotification, true),
      (NSWorkspace.didWakeNotification, false), (NSWorkspace.screensDidWakeNotification, false),
    ] {
      workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.asleep = sleeping
          self?.update()
        }
      }
    }
  }

  private static func screens() -> [NSScreen] {
    NSScreen.screens.filter {
      BrightnessRules.supports(potential: $0.maximumPotentialExtendedDynamicRangeColorComponentValue)
    }
  }

  func setEnabled(_ on: Bool) {
    enabled = on
    if !on { stop() }
  }

  func start() {
    guard enabled, supported, !on else { return }
    lowBattery = Self.batteryLow()
    guard !lowBattery else { return }
    on = true
    // Captures would come out blown out, and macOS 15 and later can ignore a window's wish not to be captured.
    captures = ScreenshotController.shared.$busy.combineLatest(ShotRecorder.shared.$phase)
      .map { $0 || $1 != .idle }.removeDuplicates()
      .sink { [weak self] capturing in
        self?.capturing = capturing
        self?.update()
      }
    let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
    timer.tolerance = 0.5
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    update()
  }

  func stop() {
    guard on else { return }
    on = false
    captures = nil
    capturing = false
    timer?.invalidate()
    timer = nil
    update()
  }

  var status: String {
    if !on {
      return lowBattery
        ? "Stopped because the battery was at 20% or less" : "Goes past the usual maximum and uses more battery"
    }
    if capturing { return "Paused while the screen is captured" }
    return working ? "Uses more battery, and stops at 20%" : "The display has no extra brightness to give right now"
  }

  private static func batteryLow() -> Bool {
    let power = KeepAwake.power()
    return BrightnessRules.tooLow(pluggedIn: power.pluggedIn, battery: power.battery)
  }

  /// Matches the covers to the displays there are now and what each can show.
  private func update() {
    let screens = Self.screens()
    if supported == screens.isEmpty { supported = !screens.isEmpty }
    if on && Self.batteryLow() {
      lowBattery = true
      stop()
      MacSwitches.shared.refresh()
      return
    }
    let wanted = on && !asleep && !capturing ? screens : []
    let ids = Set(wanted.map(\.displayID))
    for (id, cover) in covers where !ids.contains(id) {
      cover.close()
      covers[id] = nil
    }
    var working = false
    for screen in wanted {
      let cover = covers[screen.displayID] ?? BrightnessCover()
      guard let cover else { continue }
      covers[screen.displayID] = cover
      let headroom = screen.maximumExtendedDynamicRangeColorComponentValue
      cover.show(BrightnessRules.multiplier(headroom: headroom), on: screen)
      if BrightnessRules.open(headroom: headroom) { working = true }
    }
    if working != self.working { self.working = working }
  }
}

/// One pixel brighter than white, stretched over a display and multiplied with what is beneath.
@MainActor final class BrightnessCover {
  let window: NSWindow
  private let layer = CAMetalLayer()
  private let queue: MTLCommandQueue
  private var shown: Double?

  init?() {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
    self.queue = queue
    layer.device = device
    layer.pixelFormat = .rgba16Float
    layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
    layer.wantsExtendedDynamicRangeContent = true
    layer.isOpaque = false
    // The pixel arrives together with the window, so nothing flashes.
    layer.presentsWithTransaction = true
    layer.drawableSize = CGSize(width: 1, height: 1)
    // A name, not a CIFilter: only this reaches the windows beneath.
    layer.compositingFilter = "multiplyBlendMode"

    window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.canHide = false
    window.hidesOnDeactivate = false
    window.animationBehavior = .none
    window.isExcludedFromWindowsMenu = true
    window.sharingType = .none
    window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
    window.collectionBehavior = [
      .canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle,
    ]
    let view = NSView()
    view.layer = layer
    view.wantsLayer = true
    window.contentView = view
  }

  func show(_ value: Double, on screen: NSScreen) {
    if window.frame != screen.frame { window.setFrame(screen.frame, display: false) }
    // A still picture costs nothing, so draw only for a change you could see.
    if shown.map({ abs($0 - value) > 0.01 }) ?? true, draw(value) { shown = value }
    // Until the first pixel is there a multiplying layer has nothing sensible to show.
    if shown != nil, !window.isVisible { window.orderFrontRegardless() }
  }

  func close() { window.close() }

  func draw(_ value: Double) -> Bool {
    guard let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else { return false }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColor(red: value, green: value, blue: value, alpha: 1)
    guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
    encoder.endEncoding()
    buffer.commit()
    buffer.waitUntilScheduled()
    drawable.present()
    return true
  }
}

import AppKit

/// The window server's own blur, the one terminal apps use behind a see-through window. It is not in
/// Apple's public headers, so it is looked up by name; without it the system material is used.
@MainActor enum ServerBlur {
  private typealias Connection = @convention(c) () -> Int32
  private typealias SetRadius = @convention(c) (Int32, Int, Int32) -> Int32
  private static let calls: (Connection, SetRadius)? = {
    let library = UnsafeMutableRawPointer(bitPattern: -2)
    guard let connection = dlsym(library, "CGSMainConnectionID"),
      let radius = dlsym(library, "CGSSetWindowBackgroundBlurRadius")
    else { return nil }
    return (unsafeBitCast(connection, to: Connection.self), unsafeBitCast(radius, to: SetRadius.self))
  }()

  static var works: Bool { calls != nil }

  static func set(_ radius: Double, for window: NSWindow) {
    guard let calls, window.windowNumber > 0 else { return }
    _ = calls.1(calls.0(), window.windowNumber, Int32(radius.rounded()))
  }
}

/// A small tile of still noise, made once.
enum BackdropGrain {
  static let tile: CGImage = {
    let side = 128
    var seed: UInt32 = 0x9E37_79B9
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    for pixel in 0..<side * side {
      seed ^= seed << 13
      seed ^= seed >> 17
      seed ^= seed << 5
      // Black or white, at a random strength, so the overall brightness stays the same.
      let alpha = UInt8(seed & 0xFF), light = seed & 0x100 != 0
      for channel in 0..<3 { pixels[pixel * 4 + channel] = light ? alpha : 0 }
      pixels[pixel * 4 + 3] = alpha
    }
    let data = CGDataProvider(data: Data(pixels) as CFData)!
    return CGImage(
      width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil,
      shouldInterpolate: false, intent: .defaultIntent)!
  }()
}

/// How a cover is painted.
struct BackdropPaint: Equatable {
  var look: BackdropLook
  var tint: BackdropTint
  var blur: BackdropBlur
  var muted: Bool

  /// Reduce Transparency asks for no blur, so the background only dims, and by enough to tell.
  func reduced() -> Self {
    var paint = self
    paint.look.blur = 0
    paint.look.grain = 0
    paint.look.tint = max(0.6, look.tint)
    return paint
  }
}

/// Lies over the background and lets every click, scroll and drag through. It can't take the
/// keyboard, isn't in the window menu or VoiceOver, and leaves with its Space and Mission Control.
final class BackdropPanel: NSPanel {
  private let paint = BackdropPaintView()

  init() {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    ignoresMouseEvents = true
    hidesOnDeactivate = false
    canHide = false
    isReleasedWhenClosed = false
    isExcludedFromWindowsMenu = true
    animationBehavior = .none
    level = .normal
    collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
    title = "Backdrop"
    setAccessibilityElement(false)
    contentView = paint
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

  func apply(_ value: BackdropPaint, corner: CGFloat = 0) {
    let soft = value.blur == .soft && ServerBlur.works
    paint.apply(value, frosted: !soft, corner: corner)
    ServerBlur.set(soft ? value.look.radius : 0, for: self)
  }
}

private final class BackdropPaintView: NSView {
  private var value: BackdropPaint?
  private var corner: CGFloat = 0
  private var frost: NSVisualEffectView?
  private let washes = NSView()
  private let muted = CALayer(), tint = CALayer(), grain = CALayer()

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    washes.wantsLayer = true
    washes.autoresizingMask = [.width, .height]
    addSubview(washes)
    for layer in [muted, tint, grain] {
      layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
      washes.layer?.addSublayer(layer)
    }
    muted.backgroundColor = NSColor(white: 0.5, alpha: 1).cgColor
  }

  required init?(coder: NSCoder) { nil }

  func apply(_ value: BackdropPaint, frosted: Bool, corner: CGFloat) {
    self.value = value
    self.corner = corner
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.cornerRadius = corner
    layer?.masksToBounds = corner > 0
    // The window server only blurs behind something, however faint.
    layer?.backgroundColor = NSColor(white: 0, alpha: 0.01).cgColor
    for layer in [muted, tint, grain] { layer.frame = washes.bounds }
    muted.opacity = value.muted ? BackdropPaint.mutedOpacity : 0
    effectiveAppearance.performAsCurrentDrawingAppearance {
      tint.backgroundColor = value.tint.color.cgColor
    }
    tint.opacity = Float(value.look.tintOpacity)
    grain.opacity = Float(value.look.grainOpacity)
    if value.look.grain > 0, grain.backgroundColor == nil {
      grain.backgroundColor = NSColor(patternImage: NSImage(cgImage: BackdropGrain.tile, size: CGSize(width: 64, height: 64))).cgColor
    }
    CATransaction.commit()
    guard frosted, value.look.blur > 0 else {
      frost?.removeFromSuperview()
      frost = nil
      return
    }
    let view = frost ?? NSVisualEffectView(frame: bounds)
    if frost == nil {
      view.material = .fullScreenUI
      view.blendingMode = .behindWindow
      view.state = .active
      view.autoresizingMask = [.width, .height]
      addSubview(view, positioned: .below, relativeTo: washes)
      frost = view
    }
    view.alphaValue = value.look.frostOpacity
    view.maskImage = corner > 0 ? Self.mask(corner) : nil
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    if let value { apply(value, frosted: frost != nil, corner: corner) }
  }

  private static func mask(_ radius: CGFloat) -> NSImage {
    let side = radius * 2 + 1
    let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      return true
    }
    image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    image.resizingMode = .stretch
    return image
  }
}

extension BackdropPaint {
  static let mutedOpacity: Float = 0.45
}

/// The cover of one screen. When another window takes over, a second cover fades in below it before
/// the first one goes, so nothing in the background flashes clear.
@MainActor final class BackdropCover {
  private var current: BackdropPanel?
  private var old: BackdropPanel?
  private var spare: BackdropPanel?
  private var pending: Task<Void, Never>?
  private var painted: BackdropPaint?

  var numbers: [Int] { [current, old].compactMap { $0?.windowNumber } }

  /// `order` is every ordinary window from front to back, covers included.
  func place(
    _ frame: CGRect, below window: Int, paint: BackdropPaint, order: [Int], covers: Set<Int>, fade: TimeInterval
  ) {
    if let current, current.isVisible, current.frame == frame,
      BackdropRules.isPlaced(current.windowNumber, below: window, in: order, covers: covers)
    {
      return repaint(paint)
    }
    settle()
    let next = spare ?? BackdropPanel()
    spare = nil
    next.setFrame(frame, display: false)
    next.alphaValue = fade > 0 ? 0 : 1
    next.order(.below, relativeTo: window)
    next.apply(paint)
    painted = paint
    old = current
    current = next
    // One that is over the window that should be clear can't wait for the fade.
    if let old, let at = order.firstIndex(of: old.windowNumber), at < order.firstIndex(of: window) ?? 0 { drop() }
    guard fade > 0 else { return drop() }
    Self.fade(next, to: 1, over: fade)
    pending = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(fade + 0.05)) } catch { return }
      self?.drop()
    }
  }

  func repaint(_ paint: BackdropPaint) {
    guard let current, paint != painted else { return }
    current.apply(paint)
    painted = paint
  }

  func hide(fade: TimeInterval) {
    settle()
    guard let current else { return }
    guard fade > 0, current.isVisible else {
      current.orderOut(nil)
      spare = current
      return self.current = nil
    }
    old = current
    self.current = nil
    Self.fade(current, to: 0, over: fade)
    // Gone by the clock, whatever becomes of the animation.
    pending = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(fade + 0.05)) } catch { return }
      self?.drop()
    }
  }

  /// Finishes a change that is still going on.
  private func settle() {
    pending?.cancel()
    pending = nil
    drop()
    if let current { Self.fade(current, to: 1, over: 0) }
  }

  private func drop() {
    guard let old else { return }
    old.orderOut(nil)
    spare = old
    self.old = nil
  }

  static func fade(_ panel: NSPanel, to alpha: CGFloat, over time: TimeInterval) {
    NSAnimationContext.runAnimationGroup { context in
      context.duration = time
      context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      panel.animator().alphaValue = alpha
    }
  }
}

import SwiftUI

/// The volume or a screen's brightness, as shares of one.
enum SoundOrLight: Equatable {
  case volume(Float, muted: Bool)
  case brightness(Float)

  var name: String { if case .volume = self { "Volume" } else { "Brightness" } }
  /// What the bar shows, which is nothing while muted.
  var shown: Double {
    switch self {
    case .volume(let level, let muted): muted ? 0 : Double(level)
    case .brightness(let level): Double(level)
    }
  }
  var percent: String { "\(Int((shown * 100).rounded()))%" }
  var symbol: String {
    switch self {
    case .volume: shown == 0 ? "speaker.slash.fill" : "speaker.wave.3.fill"
    case .brightness: "sun.max.fill"
    }
  }
}

/// Where a level shows, and which display the brightness keys change.
enum LevelRules {
  enum Place { case island, openIsland, pill }

  /// A screen with a notch only ever has its one island, open or not.
  static func place(notch: Bool, open: Bool) -> Place { !notch ? .pill : open ? .openIsland : .island }

  /// The display under the pointer if it can be changed, or else the built-in one.
  static func display(
    pointer: CGDirectDisplayID?, builtIn: CGDirectDisplayID?, canChange: (CGDirectDisplayID) -> Bool
  ) -> CGDirectDisplayID? {
    [pointer, builtIn].compactMap { $0 }.first(where: canChange)
  }

  /// The pill's window: centred, just under whatever covers the top of the screen.
  static func frame(on screen: CGRect, below top: CGFloat) -> CGRect {
    let size = LevelPill.window
    return CGRect(
      x: (screen.midX - size.width / 2).rounded(), y: screen.maxY - top - 8 + LevelPill.margin - size.height,
      width: size.width, height: size.height)
  }
}

struct LevelSymbol: View {
  let level: SoundOrLight
  var body: some View { Image(systemName: level.symbol, variableValue: level.variable) }
}

extension SoundOrLight {
  /// Only the speaker's waves follow the level; a dim sun should still be a sun.
  fileprivate var variable: Double { if case .volume = self { shown } else { 1 } }
}

struct LevelBar: View {
  let level: SoundOrLight
  let width: CGFloat
  let height: CGFloat
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let filled = level.shown <= 0 ? 0 : min(width, max(height, width * level.shown))
    Capsule().fill(.white.opacity(0.22)).frame(width: width, height: height)
      .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: filled) }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: filled)
      .accessibilityElement().accessibilityLabel(level.name).accessibilityValue(level.percent)
  }
}

struct LevelReadout: View {
  let level: SoundOrLight
  let barWidth: CGFloat

  var body: some View {
    HStack(spacing: 10) {
      LevelSymbol(level: level).font(.system(size: 15, weight: .semibold))
        .frame(width: 22).accessibilityHidden(true)
      LevelBar(level: level, width: barWidth, height: 5)
      Text(level.percent).font(.system(size: 12, weight: .semibold)).monospacedDigit()
        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
        .frame(minWidth: 42, alignment: .trailing).accessibilityHidden(true)
    }
  }
}

/// The level on an island that is already open: beside the camera above a page, or over an
/// activity's card. The island keeps its size, so nothing moves under the pointer.
struct OpenIslandLevel: View {
  let level: SoundOrLight
  let layout: IslandLayout

  var body: some View {
    Group {
      if layout.face == .tucked {
        HStack(spacing: 14) {
          LevelSymbol(level: level).font(.system(size: 18, weight: .semibold)).frame(width: 28)
          LevelBar(level: level, width: 180, height: 6)
          Text(level.percent).font(.system(size: 13, weight: .semibold)).monospacedDigit()
            .frame(width: 42, alignment: .trailing).accessibilityHidden(true)
        }
        .frame(width: layout.content.width, height: layout.content.height)
        // Over the card, below the camera, with its bottom corners.
        .background(
          .black,
          in: UnevenRoundedRectangle(
            bottomLeadingRadius: IslandLayout.cardRadius, bottomTrailingRadius: IslandLayout.cardRadius,
            style: .continuous))
        .offset(x: layout.content.midX, y: layout.content.minY)
      } else {
        HStack(spacing: 0) {
          LevelSymbol(level: level).frame(width: 86)
          Color.clear.frame(width: layout.metrics.width)
          LevelBar(level: level, width: 56, height: 5).frame(width: 86)
        }
        .font(.system(size: 12, weight: .semibold)).frame(height: layout.metrics.height)
      }
    }
    .allowsHitTesting(false)
  }
}

@MainActor final class LevelHUDModel: ObservableObject {
  @Published var level: SoundOrLight
  @Published var showing: Bool

  init(level: SoundOrLight = .brightness(0), showing: Bool = false) {
    self.level = level
    self.showing = showing
  }
}

/// Liquid Glass with the symbol, bar and percentage.
struct LevelPill: View {
  static let size = CGSize(width: 264, height: 44)
  /// Clear space for the shadow.
  static let margin: CGFloat = 20
  static let window = CGSize(width: size.width + margin * 2, height: size.height + margin * 2)

  @ObservedObject var model: LevelHUDModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    LevelReadout(level: model.level, barWidth: 144)
    .foregroundStyle(.white)
    .frame(width: Self.size.width, height: Self.size.height)
    .modifier(LevelGlass())
    .scaleEffect(model.showing || reduceMotion ? 1 : 0.9, anchor: .top)
    .offset(y: model.showing || reduceMotion ? 0 : -8)
    .opacity(model.showing ? 1 : 0)
    .animation(reduceMotion ? nil : .easeOut(duration: model.showing ? 0.12 : 0.18), value: model.showing)
    .padding(Self.margin)
    .environment(\.colorScheme, .dark)
    .environment(\.controlActiveState, .key)
  }
}

private struct LevelGlass: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var opaque
  private let shape = Capsule(style: .circular)

  func body(content: Content) -> some View {
    // The dark backing keeps white readable over a white window, however clear the glass is,
    // and the thin edge finds it over a black one.
    let backed = content.background(opaque ? Color(white: 0.13) : .black.opacity(0.55), in: shape)
      .overlay { shape.strokeBorder(.white.opacity(opaque ? 0.25 : 0.14)) }
    if opaque {
      backed
    } else if #available(macOS 26, *) {
      backed.glassEffect(.regular, in: shape)
    } else {
      backed.background(.ultraThinMaterial, in: shape).shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }
  }
}

/// One window, built ahead of time and reused, that only ever shows a level.
@MainActor final class LevelHUD {
  private final class Window: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
  }

  private let model = LevelHUDModel()
  let panel: NSPanel
  private var hiding: DispatchWorkItem?

  init() {
    panel = Window(
      contentRect: CGRect(origin: .zero, size: LevelPill.window), styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.appearance = NSAppearance(named: .darkAqua)
    // One above the notch, which can be open underneath.
    panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 4)
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: LevelPill(model: model))
    host.sizingOptions = []
    host.safeAreaRegions = []
    panel.contentView = host
    host.layoutSubtreeIfNeeded()
  }

  func show(_ level: SoundOrLight, on screen: CGRect, below top: CGFloat) {
    hiding?.cancel()
    let frame = LevelRules.frame(on: screen, below: top)
    if panel.frame != frame { panel.setFrame(frame, display: true) }
    panel.orderFrontRegardless()
    if model.level != level { model.level = level }
    if !model.showing { model.showing = true }
    after(1.4) { $0.hide() }
  }

  func hide(immediately: Bool = false) {
    guard immediately || model.showing else { return }
    hiding?.cancel()
    if immediately {
      model.showing = false
      panel.orderOut(nil)
      return
    }
    model.showing = false
    after(0.25) { $0.panel.orderOut(nil) }
  }

  private func after(_ seconds: Double, _ act: @escaping (LevelHUD) -> Void) {
    let work = DispatchWorkItem { [weak self] in if let self { act(self) } }
    hiding = work
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
  }
}

/// Changes the volume or brightness when its key is pressed, and says what to show where.
@MainActor final class LevelControl {
  let volume = NotchVolume()
  /// The level, and the screen it belongs on.
  var show: (SoundOrLight, NSScreen) -> Void = { _, _ in }
  /// Whether the keys are ours has changed.
  var changed: () -> Void = {}
  var handledKey: (LevelKey) -> Void = { _ in }
  private let keys = LevelKeys()
  private var watch: Timer?
  private enum Target: Equatable {
    case display(CGDirectDisplayID)
    case audio(UInt32)
  }
  /// Where the last press left a level. Reading it straight back can give an older or rounded
  /// value, which would make held keys stutter.
  private var aim: (target: Target, level: Float, time: TimeInterval)?

  var running: Bool { keys.running }

  init() {
    volume.changed = { [weak self] level, muted in
      guard let self, let screen = NSScreen.underPointer else { return }
      // Our own presses have been shown already.
      if recent(.audio(volume.output)) != nil { return }
      show(.volume(level, muted: muted), screen)
    }
    keys.handle = { [weak self] key, flags in
      guard let self, press(key, flags) else { return false }
      DispatchQueue.main.async { [weak self] in self?.handledKey(key) }
      return true
    }
  }

  /// Accessibility can be granted or taken away while we run, so this keeps an eye on it.
  func takeKeys(_ on: Bool) {
    watch?.invalidate()
    watch = nil
    aim = nil
    guard on else { return keys.stop() }
    // Loaded now, so the first press does not wait for it.
    if let screen = NSScreen.underPointer { _ = ScreenBrightness.shared?.level(screen.displayID) }
    keys.start()
    let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
    timer.tolerance = 0.5
    RunLoop.main.add(timer, forMode: .common)
    watch = timer
  }

  private func check() {
    let before = keys.running
    if AXIsProcessTrusted() { keys.start() } else { keys.stop() }
    if keys.running != before { changed() }
  }

  /// Apply the change before claiming the event. Panel updates can wait until the tap returns.
  private func press(_ key: LevelKey, _ flags: CGEventFlags) -> Bool {
    guard let step = key.step(flags) else { return false }
    if key.isBrightness {
      guard let screens = ScreenBrightness.shared,
        let display = LevelRules.display(
          pointer: NSScreen.underPointer?.displayID,
          builtIn: NSScreen.screens.map(\.displayID).first { CGDisplayIsBuiltin($0) != 0 },
          canChange: { screens.level($0) != nil })
      else { return false }
      return brighten(display, by: step, using: screens)
    }
    return key == .mute ? mute() : louder(by: step)
  }

  private func brighten(_ display: CGDirectDisplayID, by step: Float, using screens: ScreenBrightness) -> Bool {
    let target = Target.display(display)
    guard let level = recent(target) ?? screens.level(display),
      let screen = NSScreen.screens.first(where: { $0.displayID == display })
    else { return false }
    let next = min(1, max(0, level + step))
    guard screens.set(next, on: display) else { return false }
    aim = (target, next, ProcessInfo.processInfo.systemUptime)
    return announce(.brightness(next), on: screen)
  }

  private func louder(by step: Float) -> Bool {
    guard let screen = NSScreen.underPointer, let current = volume.level else { return false }
    let target = Target.audio(volume.output)
    let level = recent(target) ?? current
    let next = min(1, max(0, level + step))
    guard volume.set(level: next) else { return false }
    aim = (target, next, ProcessInfo.processInfo.systemUptime)
    let stillMuted = volume.muted && !volume.set(muted: false)
    return announce(.volume(next, muted: stillMuted), on: screen)
  }

  private func mute() -> Bool {
    guard let screen = NSScreen.underPointer else { return false }
    let target = Target.audio(volume.output)
    let level = recent(target) ?? volume.level ?? 1
    let muted = !volume.muted
    guard volume.set(muted: muted) else { return false }
    aim = (target, level, ProcessInfo.processInfo.systemUptime)
    return announce(.volume(level, muted: muted), on: screen)
  }

  private func announce(_ level: SoundOrLight, on screen: NSScreen) -> Bool {
    DispatchQueue.main.async { [weak self] in self?.show(level, screen) }
    return true
  }

  private func recent(_ target: Target) -> Float? {
    guard let aim, aim.target == target, ProcessInfo.processInfo.systemUptime - aim.time < 0.5 else { return nil }
    return aim.level
  }
}

extension NSScreen {
  static var underPointer: NSScreen? {
    let pointer = NSEvent.mouseLocation
    return screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? main ?? screens.first
  }
}

import Combine
import SwiftUI

/// Where the Dock is and how it looks, as the Dock Shelf last measured it.
struct DockPlace: Equatable {
  var screen: CGRect
  /// The Dock's left and right edges. Nil when it is at a side of the screen.
  var span: ClosedRange<CGFloat>?
  var height: CGFloat
  /// How much of it has slid onto the screen, 0 to 1.
  var shown: CGFloat = 1
  /// False while it is hidden or under a full screen window.
  var up = true
  var shade = 0.3
  var lightGlass = false
}

enum DockPlayerGeometry {
  static let strip = CGSize(width: 230, height: 34)
  static let card = CGSize(width: 324, height: 160)
  /// Room for the spring to overshoot.
  static let spare: CGFloat = 8

  /// The middle of the Dock's top edge, which the player stands on. With the Dock at a side,
  /// the middle of the bottom of the screen.
  static func foot(_ dock: DockPlace) -> CGPoint {
    guard let span = dock.span else { return CGPoint(x: dock.screen.midX.rounded(), y: dock.screen.minY) }
    let top = dock.height + DockGeometry.inset
    // It goes down with a Dock that hides, but no lower than the edge.
    let shown = dock.up ? min(1, max(0, dock.shown)) : 0
    return CGPoint(
      x: ((span.lowerBound + span.upperBound) / 2).rounded(), y: (dock.screen.minY + top * shown).rounded())
  }

  /// Narrower than the straight part of a small Dock's edge.
  static func stripWidth(_ dock: DockPlace) -> CGFloat {
    guard let span = dock.span else { return strip.width }
    let straight = span.upperBound - span.lowerBound - 2 * DockGeometry.cornerRadius(height: dock.height)
    return min(strip.width, max(150, straight)).rounded(.down)
  }

  /// A window of this size standing on the Dock, kept on the screen.
  static func frame(_ size: CGSize, on dock: DockPlace) -> CGRect {
    let foot = foot(dock)
    let x = min(max(foot.x - size.width / 2, dock.screen.minX), max(dock.screen.minX, dock.screen.maxX - size.width))
    return CGRect(x: x.rounded(), y: foot.y, width: size.width, height: min(size.height, dock.screen.maxY - foot.y))
  }
}

/// Owns the player that stands on the Dock.
@MainActor final class DockPlayerController: ObservableObject {
  static let shared = DockPlayerController(model: .shared)

  let model: PlayerModel
  @Published private(set) var open = false
  @Published private(set) var section: PlayerSection?
  /// Up on the Dock, rather than waiting behind it.
  @Published private(set) var present = false
  @Published private(set) var stripWidth = DockPlayerGeometry.strip.width
  @Published private(set) var shade = 0.3
  @Published private(set) var lightGlass = false

  private var dock: DockPlace?
  private var panel: DockPanel?
  private var host: NSView?
  private var watching: Set<AnyCancellable> = []
  private var opening: DispatchWorkItem?
  private var shrinking: DispatchWorkItem?
  /// Runs only while the card is open, to notice the pointer leaving.
  private var leaving: Timer?
  private var away = 0
  /// Opened from the keyboard or VoiceOver, so the pointer has no say.
  private var held = false

  init(model: PlayerModel) { self.model = model }

  /// For drawing one state, with no window.
  convenience init(model: PlayerModel, open: Bool, section: PlayerSection? = nil) {
    self.init(model: model)
    self.open = open
    self.section = section
    present = true
  }

  // MARK: Following the Dock

  /// Called whenever the Dock Shelf has looked at the Dock. Nil when the shelf is off.
  func follow(_ place: DockPlace?) {
    guard let place else {
      dock = nil
      let wasPresent = present
      present = false
      if wasPresent { NotchController.shared.playerPlacementChanged() }
      setOpen(false)
      close()
      return
    }
    if watching.isEmpty {
      DockMedia.shared.$audible.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
        .sink { [weak self] _ in MainActor.assumeIsolated { self?.settle() } }.store(in: &watching)
      ScreenLock.shared.$locked.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
        .sink { [weak self] _ in MainActor.assumeIsolated { self?.settle() } }.store(in: &watching)
      model.$queue.map(\.items.count).merge(with: model.$outputs.map(\.count), model.$others.map(\.count))
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in MainActor.assumeIsolated { self?.contentsChanged() } }.store(in: &watching)
    }
    let moved = place != dock
    dock = place
    let wanted = isWanted
    guard moved || wanted != present else { return }
    settle()
  }

  private var isWanted: Bool {
    guard let dock, !ScreenLock.shared.locked, DockShelfStore.shared.config.showsDockPlayer,
      DockMedia.shared.audible else { return false }
    // An open card stays while the Dock slides away beneath it.
    return dock.up || open
  }

  private func settle() {
    guard let dock, isWanted else { return leave() }
    let width = DockPlayerGeometry.stripWidth(dock)
    if width != stripWidth { stripWidth = width }
    if dock.shade != shade { shade = dock.shade }
    if dock.lightGlass != lightGlass { lightGlass = dock.lightGlass }
    if panel == nil { makePanel() }
    if !present {
      shrinking?.cancel()
      place()
      panel?.orderFrontRegardless()
      present = true
      NotchController.shared.playerPlacementChanged()
    } else {
      place()
    }
  }

  /// Sinks behind the Dock's edge, then takes the window away so nothing is left running.
  private func leave() {
    guard present else { return }
    present = false
    NotchController.shared.playerPlacementChanged()
    if open { setOpen(false) }
    shrinking?.cancel()
    if ScreenLock.shared.locked {
      panel?.orderOut(nil)
      return
    }
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated { if self?.present == false { self?.panel?.orderOut(nil) } }
    }
    shrinking = work
    // At once if the Dock itself has gone, since there is nothing left to sink behind.
    DispatchQueue.main.asyncAfter(deadline: .now() + (dock?.up == true ? 0.35 : 0), execute: work)
  }

  private func close() {
    opening?.cancel()
    shrinking?.cancel()
    leaving?.invalidate()
    leaving = nil
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
    host = nil
    watching = []
  }

  // MARK: The window

  private func makePanel() {
    let panel = DockPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    // Just under the Dock, whose magnified icons rise in front of the strip.
    panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.becomesKeyOnlyIfNeeded = true
    panel.animationBehavior = .none
    let view = FirstClickHostingView(rootView: DockPlayerView(controller: self, model: model))
    view.sizingOptions = []
    // The view keeps one size and the window shows as much of it as it needs, so growing the
    // window never disturbs the spring inside.
    view.frame = CGRect(origin: .zero, size: Self.canvas)
    let holder = NSView()
    holder.clipsToBounds = true
    holder.addSubview(view)
    panel.contentView = holder
    self.panel = panel
    host = view
  }

  static let canvas = CGSize(width: DockPlayerGeometry.card.width + 2 * DockPlayerGeometry.spare, height: 480)

  var sectionHeight: CGFloat {
    switch section {
    case .queue: PlayerQueueList.height(model.queue.items.count)
    case .outputs: PlayerOutputList.height(outputs: model.outputs.count, others: model.others.count)
    case nil: 0
    }
  }

  private var size: CGSize {
    guard open else { return CGSize(width: stripWidth, height: DockPlayerGeometry.strip.height) }
    let card = DockPlayerGeometry.card, spare = DockPlayerGeometry.spare
    return CGSize(width: card.width + 2 * spare, height: card.height + sectionHeight + spare)
  }

  /// Grows at once and shrinks once the spring has settled.
  private func place() {
    guard let panel, let dock else { return }
    let target = size
    shrinking?.cancel()
    var now = target
    if panel.isVisible {
      now = CGSize(width: max(target.width, panel.frame.width), height: max(target.height, panel.frame.height))
    }
    set(now, dock)
    guard now != target else { return }
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        guard let self, let dock = self.dock else { return }
        self.set(self.size, dock)
      }
    }
    shrinking = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
  }

  private func set(_ size: CGSize, _ dock: DockPlace) {
    guard let panel, let host else { return }
    let frame = DockPlayerGeometry.frame(size, on: dock)
    if panel.frame != frame { panel.setFrame(frame, display: true) }
    host.setFrameOrigin(CGPoint(x: (frame.width - Self.canvas.width) / 2, y: 0))
  }

  // MARK: Opening and closing

  /// A short rest on the strip opens it. Passing over on the way to the Dock doesn't.
  func pointed(_ over: Bool) {
    opening?.cancel()
    guard over, !open else { return }
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated { if self?.isPointedAt == true { self?.setOpen(true) } }
    }
    opening = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
  }

  /// Not when a magnified Dock icon is in front of it.
  private var isPointedAt: Bool {
    guard let panel else { return false }
    let mouse = NSEvent.mouseLocation
    return panel.frame.contains(mouse)
      && NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0) == panel.windowNumber
  }

  func setOpen(_ on: Bool, held: Bool = false) {
    opening?.cancel()
    guard on != open else { return }
    self.held = on && held
    open = on
    if !on { section = nil }
    on ? model.opened() : model.closed()
    if panel != nil { settle() }
    leaving?.invalidate()
    leaving = nil
    guard on, !held, panel != nil else { return }
    away = 0
    let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.checkPointer() }
    }
    timer.tolerance = 0.03
    // Not in the common modes: an open menu or a drag keeps the card where it is.
    RunLoop.main.add(timer, forMode: .default)
    leaving = timer
  }

  private func checkPointer() {
    guard !held, let panel, NSEvent.pressedMouseButtons == 0 else { return }
    away = panel.frame.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation) ? 0 : away + 1
    if away >= 2 { setOpen(false) }
  }

  func toggle(_ next: PlayerSection) {
    section = section == next ? nil : next
    if panel != nil { place() }
  }

  private func contentsChanged() {
    if section == .queue && model.queue.items.isEmpty { section = nil }
    if open { place() }
  }

  func hideForGood() {
    DockShelfStore.shared.config.dockPlayer = false
    settle()
  }
}

/// The strip, which grows into the card.
struct DockPlayerView: View {
  @ObservedObject var controller: DockPlayerController
  @ObservedObject var model: PlayerModel
  /// Offscreen previews use the same solid surface as Reduce Transparency.
  var usesGlass = true
  @Environment(\.accessibilityReduceMotion) private var still

  private var open: Bool { controller.open }
  private var section: PlayerSection? { controller.section }

  private var spring: Animation? {
    still ? .easeOut(duration: 0.12) : .spring(duration: open ? 0.42 : 0.34, bounce: open ? 0.16 : 0)
  }

  var body: some View {
    let card = DockPlayerGeometry.card
    let width = open ? card.width : controller.stripWidth
    let height = open ? card.height : DockPlayerGeometry.strip.height
    let radius: CGFloat = open ? 26 : 13
    let shape = UnevenRoundedRectangle(
      topLeadingRadius: radius, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: radius,
      style: .continuous)
    VStack(spacing: 0) {
      if let section {
        list(section)
          .frame(width: width, height: controller.sectionHeight)
          .transition(still ? .opacity : .slideUp)
        LinearGradient(colors: [.clear, (controller.lightGlass ? Color.white : .black).opacity(0.35)], startPoint: .top, endPoint: .bottom)
          .frame(height: 14).padding(.top, -14).allowsHitTesting(false)
        Rectangle().fill(.primary.opacity(0.14)).frame(height: 1).padding(.top, -1)
      }
      face(width).frame(width: width, height: height)
    }
    .frame(width: width)
    .clipShape(shape)
    .modifier(DockGlass(shape: shape, shade: controller.shade + (open ? 0.12 : 0.05),
      light: controller.lightGlass, usesGlass: usesGlass))
    .contentShape(shape)
    .onHover { controller.pointed($0) }
    .contextMenu {
      PlayerMenu(model: model)
      Divider()
      Button("Hide the Player", action: DockMedia.shared.dismiss)
      Button("Don’t Show a Player on the Dock", action: controller.hideForGood)
      Button("Customize…") { DockShelfController.shared.openSettings() }
    }
    .offset(y: controller.present ? 0 : height + 4)
    .opacity(controller.present || still ? 1 : 0.4)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    .foregroundStyle(controller.lightGlass ? Color.black : .white)
    .environment(\.colorScheme, controller.lightGlass ? .light : .dark)
    .environment(\.controlActiveState, .key)
    .animation(spring, value: open)
    .animation(spring, value: section)
    .animation(spring, value: controller.sectionHeight)
    .animation(spring, value: controller.present)
    .onExitCommand { controller.setOpen(false) }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Player")
  }

  @ViewBuilder private func list(_ section: PlayerSection) -> some View {
    switch section {
    case .queue: PlayerQueueList(model: model)
    case .outputs: PlayerOutputList(model: model)
    }
  }

  /// One layout whose parts move and grow, so the strip becomes the card instead of being
  /// swapped for it.
  private func face(_ width: CGFloat) -> some View {
    let art: CGFloat = open ? 58 : 22
    let inset: CGFloat = open ? 18 : 10
    let bars: CGSize = open ? CGSize(width: 22, height: 17) : CGSize(width: 18, height: 13)
    let textX = inset + art + (open ? 12 : 8)
    return ZStack(alignment: .topLeading) {
      if open {
        PlayerGlow(playing: model.playing, tint: model.tint)
          .frame(width: width, height: 62).frame(maxHeight: .infinity, alignment: .bottom)
          .allowsHitTesting(false).transition(.opacity)
      }
      picture(art).offset(x: inset, y: open ? 18 : 6)
      names.frame(width: max(0, width - textX - bars.width - inset - 10), alignment: .leading)
        .offset(x: textX, y: open ? 28 : 5)
      PlayerBars(playing: model.playing, color: model.tint.lighter(0.45))
        .frame(width: bars.width, height: bars.height)
        .offset(x: width - inset - bars.width, y: open ? 38 : 11)
      if open {
        controls.frame(width: width, height: DockPlayerGeometry.card.height, alignment: .bottom)
          .transition(still ? .opacity : .emerge)
      } else {
        Color.clear.contentShape(Rectangle())
          .onTapGesture { controller.setOpen(true) }
          .accessibilityElement()
          .accessibilityLabel("\(model.source?.title ?? ""), \(model.source?.detail ?? "")")
          .accessibilityValue(model.playing ? "Playing" : "Paused")
          .accessibilityHint("Shows the player’s controls")
          .accessibilityAddTraits(.isButton)
          .accessibilityAction { controller.setOpen(true, held: true) }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private func picture(_ side: CGFloat) -> some View {
    PlayerPictureButton(model: model, side: side, enabled: open)
      .shadow(color: .black.opacity(open ? 0.3 : 0), radius: 5, y: 2)
  }

  private var names: some View {
    VStack(alignment: .leading, spacing: open ? 2 : 0) {
      Text(model.source?.title ?? "").growing(open ? 14 : 11, .semibold)
      Text(model.source?.detail ?? "").growing(open ? 12 : 9, .regular).foregroundStyle(.secondary)
    }
    .lineLimit(1)
    .contentShape(Rectangle())
    .onTapGesture { open ? model.show() : controller.setOpen(true) }
    .help(open ? "Show \(model.source?.title ?? "")" : "")
    .accessibilityElement(children: .combine)
    .accessibilityHidden(!open)
  }

  private var controls: some View {
    VStack(spacing: 6) {
      PlayerScrubber(model: model)
      HStack {
        if !model.queue.items.isEmpty {
          PlayerButton(title: "Next in the playlist", symbol: "list.bullet", on: section == .queue) { controller.toggle(.queue) }
        } else {
          PlayerButton(title: "Full screen with lyrics", symbol: "arrow.up.left.and.arrow.down.right", size: 13) {
            NowPlayingScreen.shared.show()
          }
        }
        Spacer()
        PlayerTransport(model: model)
        Spacer()
        PlayerButton(
          title: "Outputs and players", symbol: model.outputs.first(where: \.chosen)?.symbol ?? "hifispeaker",
          on: section == .outputs
        ) { controller.toggle(.outputs) }
      }
    }
    .padding(.horizontal, 16).padding(.bottom, 12)
  }
}

/// The artwork. Pointing at it offers the full screen view.
struct PlayerPictureButton: View {
  @ObservedObject var model: PlayerModel
  let side: CGFloat
  var enabled = true
  @State private var over = false

  var body: some View {
    PlayerPicture(image: model.art?.image, app: model.source?.app, side: side)
      .overlay {
        if over && enabled {
          ZStack {
            Color.black.opacity(0.45)
            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: side * 0.24, weight: .semibold))
          }
          .clipShape(RoundedRectangle(cornerRadius: side * 0.2, style: .continuous))
        }
      }
      .contentShape(Rectangle())
      .onHover { over = $0 }
      .onTapGesture { NowPlayingScreen.shared.show() }
      .allowsHitTesting(enabled)
      .help("Full screen with lyrics")
      .accessibilityElement().accessibilityLabel("Full screen with lyrics").accessibilityAddTraits(.isButton)
      .accessibilityAction { NowPlayingScreen.shared.show() }
      .accessibilityHidden(!enabled)
  }
}

/// The Dock's own glass, with a flat foot. Plain and dark when transparency is turned down.
private struct DockGlass<S: InsettableShape>: ViewModifier {
  let shape: S
  let shade: Double
  let light: Bool
  let usesGlass: Bool
  @Environment(\.accessibilityReduceTransparency) private var opaque

  func body(content: Content) -> some View {
    let tint = light ? Color.white : .black
    if opaque || !usesGlass {
      content.background(Color(white: light ? 0.94 : 0.13), in: shape).overlay(edge)
    } else if #available(macOS 26, *) {
      content.glassEffect(.clear.tint(tint.opacity(shade)), in: shape)
    } else {
      content.background(tint.opacity(shade), in: shape).background(.ultraThinMaterial, in: shape).overlay(edge)
    }
  }

  /// Light along the top, gone before it reaches the Dock.
  private var edge: some View {
    shape.strokeBorder(
      LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0)], startPoint: .top, endPoint: .bottom), lineWidth: 1
    ).allowsHitTesting(false)
  }
}

/// Text whose size changes smoothly and is drawn sharp at both ends.
private struct Growing: ViewModifier, Animatable {
  var size: CGFloat
  let weight: Font.Weight
  var animatableData: CGFloat {
    get { size }
    set { size = newValue }
  }
  func body(content: Content) -> some View { content.font(.system(size: size, weight: weight)) }
}

private struct Haze: ViewModifier {
  let amount: CGFloat
  let rise: CGFloat
  func body(content: Content) -> some View {
    content.blur(radius: 8 * amount).opacity(1 - amount).offset(y: rise * amount)
  }
}

extension View {
  fileprivate func growing(_ size: CGFloat, _ weight: Font.Weight) -> some View {
    modifier(Growing(size: size, weight: weight))
  }
}

extension AnyTransition {
  /// Out of a blur, as the card opens. Gone quickly when it closes.
  static var emerge: AnyTransition {
    let haze = AnyTransition.modifier(active: Haze(amount: 1, rise: 14), identity: Haze(amount: 0, rise: 14))
    return .asymmetric(
      insertion: haze.animation(.easeOut(duration: 0.26).delay(0.08)), removal: haze.animation(.easeIn(duration: 0.1)))
  }
  /// A list rising from behind the card.
  static var slideUp: AnyTransition {
    .modifier(active: Haze(amount: 1, rise: 90), identity: Haze(amount: 0, rise: 90))
  }
}

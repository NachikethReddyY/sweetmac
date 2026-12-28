import SwiftUI

/// The notch itself growing around an open activity: from the compact island on that side down
/// into a card, flush with the top of the screen all the way.
private struct Unfold: ViewModifier, Animatable {
  var progress: CGFloat
  var home: CGRect
  var out: CGRect
  /// How far down the content starts, clear of the camera.
  let top: CGFloat
  /// For Reduce Motion: it stays in place and only fades.
  let fades: Bool

  var animatableData:
    AnimatablePair<CGFloat, AnimatablePair<CGRect.AnimatableData, CGRect.AnimatableData>>
  {
    get { .init(progress, .init(home.animatableData, out.animatableData)) }
    set {
      progress = newValue.first
      home.animatableData = newValue.second.first
      out.animatableData = newValue.second.second
    }
  }

  func body(content: Content) -> some View {
    // At rest it is behind the island, so there is nothing to draw.
    if progress > 0.01 {
      let shape = CardShape(home: home, out: out, progress: fades ? 1 : progress)
      let rect = shape.rect
      let shown = fades ? 1 : min(max((progress - 0.4) / 0.5, 0), 1)
      ZStack(alignment: .top) {
        shape.fill(.black)
        content
          .frame(width: out.width, height: out.height - top, alignment: .top).padding(.top, top)
          .offset(y: fades ? 0 : -8 * (1 - shown)).opacity(shown)
          .offset(x: rect.midX, y: rect.minY)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .clipShape(shape)
      .contentShape(shape)
      .opacity(fades ? min(max(progress, 0), 1) : 1)
    }
  }
}

/// `NotchShape` somewhere between two places, measured from the middle of the frame.
private struct CardShape: Shape {
  let home: CGRect
  let out: CGRect
  let progress: CGFloat

  var rect: CGRect {
    let mix = { (a: CGFloat, b: CGFloat) in a + (b - a) * progress }
    let left = mix(home.minX, out.minX)
    return CGRect(
      x: left, y: 0, width: max(4, mix(home.maxX, out.maxX) - left), height: max(4, mix(home.height, out.height)))
  }

  func path(in frame: CGRect) -> Path {
    let flare = IslandLayout.cardFlare
    let radius = 12 + (IslandLayout.cardRadius - 12) * min(max(progress, 0), 1)
    return NotchShape(radius: radius, flare: flare)
      .path(in: rect.insetBy(dx: -flare, dy: 0).offsetBy(dx: frame.midX, dy: frame.minY))
  }
}

/// Draws a droplet around its content, from hidden in the island to clear of it. What is inside
/// follows a little behind the shape.
private struct Droplet: ViewModifier, Animatable {
  var progress: CGFloat
  var edge: CGFloat
  var home: CGRect
  var out: CGRect
  let radius: CGFloat
  /// For Reduce Motion: it stays in place and only fades.
  let fades: Bool
  var downward = false

  var animatableData:
    AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGRect.AnimatableData, CGRect.AnimatableData>>
  {
    get { .init(.init(progress, edge), .init(home.animatableData, out.animatableData)) }
    set {
      progress = newValue.first.first
      edge = newValue.first.second
      home.animatableData = newValue.second.first
      out.animatableData = newValue.second.second
    }
  }

  func body(content: Content) -> some View {
    // At rest it is behind the island, so there is nothing to draw.
    if progress > 0.01 {
      let blob = Blob.between(home, out, radius: radius, at: fades ? 1 : progress)
      let shape = Outline(blob: blob, edge: edge, downward: downward)
      // The wide pill needs room for both edge icons before its content appears.
      let revealAt: CGFloat = downward ? 0.86 : 0.35
      let shown = fades ? 1 : min(max((progress - revealAt) / (1 - revealAt), 0), 1)
      ZStack(alignment: .top) {
        shape.fill(.black)
        content
          .frame(width: out.width, height: out.height)
          .opacity(shown)
          .offset(x: blob.rect.midX, y: blob.rect.midY - out.height / 2)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .clipShape(shape)
      .contentShape(shape)
      .opacity(fades ? min(max(progress, 0), 1) : 1)
    }
  }

  private struct Outline: Shape {
    let blob: Blob
    let edge: CGFloat
    let downward: Bool

    func path(in frame: CGRect) -> Path {
      guard downward else { return DropletShape(blob: blob, edge: edge).path(in: frame) }
      // Use the same neck, turned a quarter turn so it leaves from the bottom edge.
      let rect = blob.rect
      let turned = Blob(
        rect: CGRect(x: rect.minY, y: -rect.maxX, width: rect.height, height: rect.width),
        radius: blob.radius)
      return DropletShape(blob: turned, edge: edge, reachScale: 0.5).path(in: .zero)
        .applying(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: frame.midX, ty: frame.minY))
    }
  }
}

/// An open activity and a droplet, both behind the island so that they come out from under its edge.
struct IslandDroplets: View {
  let layout: IslandLayout
  let item: LiveItem?
  /// The news that is out, and nil once it is on its way home.
  let news: NotchFlash?
  let items: [LiveItem]
  let artwork: NSImage?
  let perform: (LiveAction) -> Void
  let open: () -> Void
  @State private var last: NotchFlash?
  @State private var lastPendant: NotchFlash?
  @Environment(\.accessibilityReduceMotion) private var still

  var pendant: NotchFlash? = nil

  var body: some View {
    let carded = layout.face == .tucked
    ZStack(alignment: .top) {
      ZStack {
        if let item {
          LiveCard(item: item, awake: carded, perform: perform).id(item.kind).transition(.opacity)
        }
      }
      .modifier(Unfold(
        progress: carded ? 1 : 0, home: layout.origin(wing: item?.wing ?? 0), out: layout.card, top: layout.drop,
        fades: still))
      .onTapGesture(perform: open)
      .allowsHitTesting(carded)
      .accessibilityElement(children: .contain).accessibilityHidden(!carded)

      let flash = news ?? last
      ZStack {
        if let flash { BeadFace(flash: flash, items: items, artwork: artwork, wide: layout.bead == .wide) }
      }
      .modifier(Droplet(
        progress: news == nil ? 0 : 1, edge: layout.edge, home: layout.beadHome, out: layout.beadOut,
        radius: layout.ball / 2, fades: still))
      .onTapGesture(perform: open)
      .allowsHitTesting(news != nil)
      .accessibilityElement(children: .combine).accessibilityHidden(news == nil)
      // Slower to leave, so the neck is seen to stretch and give way.
      .animation(
        still ? .easeInOut(duration: 0.2)
          : news == nil ? .spring(duration: IslandStack.homeward + 0.03, bounce: 0) : .spring(duration: 0.68, bounce: 0.28),
        value: news == nil)

      let lower = pendant ?? lastPendant
      let out = layout.pendantOut(lower?.agent == nil ? .level : .completion)
      ZStack {
        if case .level(let level) = lower {
          LevelReadout(level: level, barWidth: 104).transition(.opacity)
        } else if case .agent(let session) = lower {
          Button(action: open) {
            HStack(spacing: 9) {
              AgentLogo(mark: AgentStyle.mark(session.kind), side: 18)
                .foregroundStyle(AgentStyle.tint(session.kind)).accessibilityHidden(true)
              VStack(alignment: .leading, spacing: 2) {
                Text("\(session.kind.rawValue) finished").font(.system(size: 12, weight: .semibold))
                Text(session.name).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
              }
              Spacer(minLength: 0)
              Image(systemName: "checkmark.circle.fill").foregroundStyle(NotchStyle.green)
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .frame(width: out.width, height: out.height)
            .contentShape(Capsule())
          }
          .buttonStyle(.islandPill).id(session.id).transition(.opacity)
        }
      }
      .modifier(Droplet(
        progress: pendant == nil ? 0 : 1, edge: layout.body.height, home: layout.pendantHome, out: out,
        radius: out.height / 2, fades: still, downward: true))
      .allowsHitTesting(layout.pendant == .completion)
      .accessibilityElement(children: .contain).accessibilityHidden(pendant == nil)
      .animation(
        still ? .easeOut(duration: 0.16) : .spring(duration: pendant == nil ? 0.3 : 0.5, bounce: 0.12),
        value: pendant == nil)
    }
    .onChange(of: news, initial: true) { _, new in if let new { last = new } }
    .onChange(of: pendant, initial: true) { _, new in if let new { lastPendant = new } }
  }
}

/// The parts of an activity that are there whether it is open or not, and travel in between.
struct IslandItem: View {
  let layout: IslandLayout
  let item: LiveItem
  let artwork: NSImage?
  /// How many are in the stack and which is up.
  let count: Int
  let index: Int
  @Environment(\.accessibilityReduceMotion) private var still

  private var open: Bool { layout.face == .tucked }
  /// The middle of the room beside the camera.
  private var wing: CGFloat { layout.camera / 2 + (item.wing - IslandLayout.flare) / 2 }

  var body: some View {
    let icon = iconSize
    let card = layout.content
    let bar = layout.metrics.height
    ZStack(alignment: .top) {
      LiveIcon(item: item, artwork: artwork, large: open).frame(width: icon.width, height: icon.height)
        .offset(
          x: open ? card.minX + 16 + icon.width / 2 : -wing, y: open ? card.minY + 16 : (bar - icon.height) / 2)
      LiveValue(item: item, large: open)
        .frame(width: 90, height: 24, alignment: open ? .trailing : .center)
        .offset(x: open ? card.maxX - 18 - 45 : wing, y: open ? card.minY + 20 : (bar - 24) / 2)
      if count > 1 && !open {
        // Like the dots beside a stack of widgets: more are waiting.
        VStack(spacing: 2.5) {
          ForEach(0..<min(count, 4), id: \.self) { dot in
            Circle().fill(.white.opacity(dot == min(index, 3) ? 0.9 : 0.32)).frame(width: 3, height: 3)
          }
        }
        .frame(height: bar).offset(x: layout.edge - 7)
        .accessibilityElement().accessibilityLabel("\(index + 1) of \(count) activities")
      }
    }
    .id(still ? "\(item.kind)\(open)" : "\(item.kind)")
    .transition(.opacity)
    .allowsHitTesting(false)
  }

  private var iconSize: CGSize {
    switch item {
    case .agent: AgentCharacter.stage
    case .music: open ? CGSize(width: 50, height: 50) : CGSize(width: 22, height: 22)
    case .focus, .reminder, .awake: CGSize(width: 24, height: 24)
    }
  }
}

struct LiveIcon: View {
  let item: LiveItem
  let artwork: NSImage?
  var large = false

  var body: some View {
    switch item {
    case .agent(let kind, let sessions):
      AgentCharacter(
        mark: AgentStyle.mark(kind), act: sessions.first?.state == .working && !item.needsYou ? .pacing : .still)
        .accessibilityElement()
        .accessibilityLabel("\(AgentStyle.name(kind)) \(item.needsYou ? "needs you" : item.active ? "is working" : "has finished")")
    case .focus, .reminder, .awake:
      Image(systemName: item.symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(NotchStyle.orange)
        .scaleEffect(large ? 1 : 0.68).accessibilityHidden(true)
    case .music(let track):
      GeometryReader { space in
        Group {
          if let artwork, track.source == nil {
            Image(nsImage: artwork).resizable().aspectRatio(contentMode: .fill)
          } else if let url = track.source?.artwork {
            AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { blank(space.size) }
          } else {
            blank(space.size)
          }
        }
        .frame(width: space.size.width, height: space.size.height)
        .clipShape(RoundedRectangle(cornerRadius: space.size.width * 0.22, style: .continuous))
      }.accessibilityHidden(true)
    }
  }

  private func blank(_ size: CGSize) -> some View {
    ZStack {
      Color.white.opacity(0.14)
      Image(systemName: item.symbol).font(.system(size: size.width * 0.5, weight: .semibold))
    }
  }
}

extension LiveItem {
  var symbol: String {
    switch self {
    case .agent: "sparkles"
    case .focus: "timer"
    case .reminder: "clock"
    case .awake: "cup.and.saucer.fill"
    case .music(let track): track.source == nil ? "music.note" : "play.rectangle.fill"
    }
  }

  /// What a droplet says when pointed at.
  var title: String {
    switch self {
    case .agent(let kind, let sessions): sessions.first?.name ?? AgentStyle.name(kind)
    case .focus(let timer), .reminder(let timer), .awake(let timer): "\(timer.title) · \(timer.time)"
    case .music(let track): track.title
    }
  }
}

/// The figure on the far side of the camera.
private struct LiveValue: View {
  let item: LiveItem
  let large: Bool

  var body: some View {
    switch item {
    case .focus(let timer), .reminder(let timer), .awake(let timer):
      // Drawn large and scaled down, so it can grow without jumping between sizes of type.
      Text(timer.time).font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1)
        .fixedSize().foregroundStyle(NotchStyle.orange.opacity(timer.running ? 1 : 0.55))
        .scaleEffect(large ? 1 : 0.48, anchor: large ? .trailing : .center)
        .accessibilityLabel("\(timer.time) left")
    case .music(let track):
      if track.playing { SoundBars().scaleEffect(large ? 1 : 0.85) }
    case .agent(let kind, let sessions):
      if !large {
        if item.needsYou {
          Image(systemName: "exclamationmark.bubble.fill").font(.system(size: 13)).foregroundStyle(NotchStyle.orange)
            .accessibilityLabel("Needs you")
        } else {
          // One quiet dot for each session at work; the character already says that they are.
          HStack(spacing: 4) {
            ForEach(sessions.filter { $0.state == .working }.prefix(3)) { _ in
              Circle().fill(AgentStyle.tint(kind)).frame(width: 5, height: 5)
            }
          }
        }
      }
    }
  }
}

// MARK: Open

/// The detail of one activity. The icon and the figure are drawn over it by `IslandItem`, so they
/// can come along from beside the camera; this leaves room for them.
struct LiveCard: View {
  let item: LiveItem
  /// Only an open card counts seconds.
  let awake: Bool
  let perform: (LiveAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      switch item {
      case .agent(let kind, let sessions): if let first = sessions.first { AgentCard(kind: kind, session: first, others: Array(sessions.dropFirst()), awake: awake) }
      case .music(let track):
        heading(track.title, track.artist, room: 50, trailing: 34).frame(height: 50)
        Spacer(minLength: 0)
        HStack(spacing: 22) {
          button("Previous", "backward.fill", .previous)
          button(track.playing ? "Pause" : "Play", track.playing ? "pause.fill" : "play.fill", .playPause, size: 24)
          button("Next", "forward.fill", .next)
        }.frame(maxWidth: .infinity)
      case .focus(let timer):
        clock(timer) {
          NotchPill(
            title: timer.running ? "Pause" : "Resume", symbol: timer.running ? "pause.fill" : "play.fill",
            tint: NotchStyle.orange, fill: NotchStyle.orange.opacity(0.2), height: 26) { perform(.focusToggle) }
          NotchPill(title: "Skip", symbol: "forward.end.fill", height: 26) { perform(.focusSkip) }
          Spacer()
          NotchPill(title: "Stop", symbol: "xmark", height: 26) { perform(.focusStop) }
        }
      case .reminder(let timer):
        clock(timer) {
          Spacer()
          NotchPill(title: "Cancel Timer", symbol: "xmark", height: 26) { perform(.reminderCancel) }
        }
      case .awake(let timer):
        clock(timer) {
          Spacer()
          NotchPill(title: "Stop", symbol: "xmark", height: 26) { perform(.awakeStop) }
        }
      }
    }
    .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .foregroundStyle(.white)
  }

  /// The layout for anything with a name and a figure.
  @ViewBuilder private func clock(_ timer: LiveTimer, @ViewBuilder buttons: () -> some View) -> some View {
    heading(timer.title, timer.detail, room: 24, trailing: 84).frame(height: 32)
    Spacer(minLength: 0)
    GeometryReader { space in
      Capsule().fill(.white.opacity(0.14))
      Capsule().fill(NotchStyle.orange).frame(width: max(4, space.size.width * min(max(timer.left, 0), 1)))
    }.frame(height: 4).accessibilityHidden(true)
    Spacer(minLength: 0)
    HStack(spacing: 8, content: buttons)
  }

  private func heading(_ title: String, _ detail: String, room: CGFloat, trailing: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
      if !detail.isEmpty { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.leading, room + 12).padding(.trailing, trailing)
    .accessibilityElement(children: .combine)
  }

  private func button(_ title: String, _ symbol: String, _ action: LiveAction, size: CGFloat = 16) -> some View {
    Button { perform(action) } label: {
      Image(systemName: symbol).font(.system(size: size)).frame(width: 40, height: 32).contentShape(Rectangle())
    }.buttonStyle(.islandTile).help(title).accessibilityLabel(title)
  }
}

/// Which project, what it is doing, for how long, and whether it needs you.
private struct AgentCard: View {
  let kind: AgentSession.Kind
  let session: AgentSession
  let others: [AgentSession]
  let awake: Bool

  private var running: AgentStep? { session.state == .working ? session.steps.last { !$0.done } : nil }

  private var status: (String, Color) {
    if session.question != nil { return ("Needs you", NotchStyle.orange) }
    return switch session.state {
    case .working: ("Working", AgentStyle.tint(kind))
    case .done: ("Your turn", NotchStyle.green)
    case .idle: ("Quiet", .white.opacity(0.6))
    }
  }

  private var doing: String {
    if let question = session.question { return session.askedText ?? question }
    if let running { return running.text }
    if session.state == .working { return "Thinking…" }
    return session.message.isEmpty ? "Finished" : session.message
  }

  var body: some View {
    let (word, tint) = status
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 1) {
          Text(session.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
          Text(session.folder.isEmpty || session.folder == session.name ? AgentStyle.name(kind) : "\(AgentStyle.name(kind)) in \(session.folder)")
            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
        Text(word).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint).fixedSize()
          .padding(.horizontal, 8).frame(height: 20).background(tint.opacity(0.18), in: Capsule())
      }
      .padding(.leading, AgentCharacter.stage.width + 10).frame(height: 30)
      Spacer(minLength: 6)
      VStack(alignment: .leading, spacing: 3) {
        Text(doing).font(.system(size: 12, weight: .medium)).lineLimit(running == nil ? 2 : 1).truncationMode(.tail)
        if session.question == nil, let detail = running?.detail, !detail.isEmpty, !doing.hasSuffix(detail) {
          Text(detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            .truncationMode(.middle)
        }
      }
      Spacer(minLength: 6)
      if session.state == .working {
        TimelineView(.periodic(from: .now, by: awake ? 1 : 3600)) { context in
          Text(LiveText.running(session, now: context.date)).monospacedDigit()
        }.font(.system(size: 11)).foregroundStyle(.secondary)
      }
      if !others.isEmpty {
        HStack(spacing: 5) {
          Circle().fill(AgentStyle.tint(kind)).frame(width: 5, height: 5)
          Text("Also: \(others.map(\.name).joined(separator: ", "))").lineLimit(1)
        }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 6)
      }
    }.accessibilityElement(children: .combine)
  }
}

enum LiveText {
  static func span(_ seconds: TimeInterval) -> String {
    let seconds = Int(max(0, seconds))
    if seconds < 60 { return "\(seconds) s" }
    let minutes = seconds / 60
    return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
  }

  /// How long the turn has gone on, and the step in it.
  static func running(_ session: AgentSession, now: Date) -> String {
    var parts: [String] = []
    if let began = session.began {
      parts.append("\(session.question == nil ? "Working" : "Going") for \(session.beganBefore ? "over " : "")\(span(now.timeIntervalSince(began)))")
    }
    if let step = session.steps.last(where: { !$0.done })?.started {
      parts.append("\(session.question == nil ? "this step" : "waiting") \(span(now.timeIntervalSince(step)))")
    }
    return parts.joined(separator: " · ")
  }
}

// MARK: News

/// Inside a droplet: an icon, and a few words once it is pointed at.
private struct BeadFace: View {
  let flash: NotchFlash
  let items: [LiveItem]
  let artwork: NSImage?
  let wide: Bool

  private var item: LiveItem? {
    if case .joined(let kind) = flash { items.first { $0.kind == kind } } else { nil }
  }

  private var words: String {
    if case .power(let state) = flash { return "\(state.pluggedIn ? "Charging" : "On battery") · \(state.percent)%" }
    return item?.title ?? ""
  }

  var body: some View {
    GeometryReader { space in
      HStack(spacing: 0) {
        icon.frame(width: space.size.height, height: space.size.height)
        if wide {
          Text(words).font(.system(size: 12, weight: .medium)).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 12).transition(.opacity)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
    .foregroundStyle(.white).accessibilityLabel(words)
  }

  @ViewBuilder private var icon: some View {
    switch flash {
    case .power(let state):
      Image(systemName: state.pluggedIn ? "bolt.fill" : "battery.75percent")
        .font(.system(size: state.pluggedIn ? 13 : 11, weight: .semibold))
        .foregroundStyle(state.pluggedIn ? NotchStyle.green : .white)
    default:
      if case .agent(let kind, _)? = item {
        AgentLogo(mark: AgentStyle.mark(kind), side: 14).foregroundStyle(AgentStyle.tint(kind))
      } else if let item {
        Image(systemName: item.symbol).font(.system(size: 13, weight: .semibold))
          .foregroundStyle(item.time == nil ? .white : NotchStyle.orange)
      }
    }
  }
}

/// News with words to read, which the island becomes for a moment.
struct IslandBanner: View {
  let flash: NotchFlash
  var openBattery: () -> Void = {}

  var body: some View {
    HStack(spacing: 12) {
      switch flash {
      case .agent(let session):
        character(session, .cheering)
        words("\(session.kind.rawValue) finished", session.name)
        symbol("checkmark.circle", .green)
      case .asks(let session):
        character(session, .still)
        let plan = session.question == "Has a plan for you to approve"
        words(
          "\(session.kind.rawValue) \(plan ? "has a plan to approve" : "asks")", session.askedText ?? session.name, lines: 2)
        symbol("exclamationmark.bubble.fill", NotchStyle.orange)
      case .power(let state):
        Image(systemName: "battery.25percent").font(.system(size: 20)).foregroundStyle(.red).frame(width: 34)
        words("Low battery", "\(state.percent)% left. Plug in soon.")
      case .batteryNotice(let notice):
        BatteryIslandAlert(notice: notice, openSettings: openBattery)
      case .device(let device): DeviceBanner(device: device).id(device)
      case .level, .joined: EmptyView()
      }
    }
    .padding(.horizontal, 28).frame(height: 56)
    .accessibilityElement(children: flash.source == "battery-notice" ? .contain : .combine)
  }

  private func character(_ session: AgentSession, _ act: AgentCharacter.Act) -> some View {
    AgentCharacter(mark: AgentStyle.mark(session.kind), act: act).frame(width: 34, height: 34).accessibilityHidden(true)
  }

  private func symbol(_ name: String, _ tint: Color) -> some View {
    Image(systemName: name).font(.system(size: 24, weight: .semibold)).foregroundStyle(tint).accessibilityHidden(true)
  }

  private func words(_ title: String, _ detail: String, lines: Int = 1) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(title).font(.system(size: 13, weight: .bold))
      Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(lines)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}


private struct BatteryIslandAlert: View {
  let notice: BatteryNotice
  let openSettings: () -> Void

  private var presentation: (icon: String, tint: Color, title: String, detail: String, temperature: String?) {
    switch notice {
    case .warm(let celsius):
      ("thermometer.medium", NotchStyle.orange, "Battery warm", "Give your Mac some air or ease the load.",
        BatteryStory.degrees(celsius))
    case .drained:
      ("battery.25percent", NotchStyle.orange, notice.title, notice.detail, nil)
    case .stillPluggedIn:
      ("powerplug", NotchStyle.yellow, notice.title, notice.detail, nil)
    case .charged, .calibration:
      ("battery.100percent", NotchStyle.green, notice.title, notice.detail, nil)
    }
  }

  var body: some View {
    let style = presentation
    Button(action: openSettings) {
      HStack(spacing: 11) {
        Image(systemName: style.icon)
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(style.tint)
          .frame(width: 32, height: 32)
          .background(style.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(style.title).font(.system(size: 13, weight: .semibold))
          Text(style.detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.73))
            .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if let temperature = style.temperature {
          Text(temperature)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .fixedSize()
            .foregroundStyle(style.tint)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(style.tint.opacity(0.12), in: Capsule())
        }
      }
      .frame(height: 50)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .help("Open Battery settings")
  }
}

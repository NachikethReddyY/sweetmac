import SwiftUI

/// The panel's icon: a lit, gradient rounded square with a white glyph. Off, it goes quiet.
struct GlyphBadge: View {
  let symbol: String
  let colors: [Color]
  var size: CGFloat = 30
  var on = true

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
    ZStack {
      if on {
        shape.fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
        shape.fill(LinearGradient(colors: [.white.opacity(0.25), .clear], startPoint: .top, endPoint: .center))
        shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
      } else {
        shape.fill(.primary.opacity(0.11))
      }
      Image(systemName: symbol).font(.system(size: size * 0.48, weight: .semibold))
        .foregroundStyle(on ? .white : .primary)
    }
    .frame(width: size, height: size)
    .shadow(color: on ? colors.last!.opacity(0.22) : .clear, radius: size * 0.08, y: size * 0.04)
    .accessibilityHidden(true)
  }
}

/// The rounded module every tile sits on.
struct TileSurface: ViewModifier {
  var lit = false
  @Environment(\.colorScheme) private var scheme

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
    let dark = scheme == .dark
    content
      .background(shape.fill(Color.white.opacity(dark ? (lit ? 0.17 : 0.09) : (lit ? 1 : 0.72))))
      .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07), lineWidth: 0.5))
      .shadow(color: .black.opacity(dark ? 0 : 0.07), radius: 3, y: 1)
  }
}

/// Gives way a little under the pointer, so a tile feels like a thing to push.
struct PressStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var still

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed && !still ? 0.94 : 1)
      .animation(still ? nil : .spring(duration: 0.25, bounce: 0.4), value: configuration.isPressed)
  }
}

/// A badge with a name under it or beside it, the whole tile being the button.
struct ButtonTile: View {
  let title: String
  var subtitle = ""
  let symbol: String
  let colors: [Color]
  let size: TileSize
  var on = true
  var help = ""
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      Group {
        if size == .small {
          VStack(spacing: 4) {
            GlyphBadge(symbol: symbol, colors: colors, on: on)
            Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
          }.padding(.horizontal, 3)
        } else {
          HStack(spacing: 8) {
            GlyphBadge(symbol: symbol, colors: colors, size: 34, on: on)
            VStack(alignment: .leading, spacing: 1) {
              Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(subtitle.isEmpty ? 2 : 1)
                .minimumScaleFactor(0.85)
              if !subtitle.isEmpty {
                Text(subtitle).font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
              }
            }
            Spacer(minLength: 0)
          }.padding(.horizontal, 11)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .modifier(TileSurface(lit: hovering))
      .contentShape(Rectangle())
    }
    .buttonStyle(PressStyle())
    .onHover { hovering = $0 }
    .help(help.isEmpty ? title : help)
  }
}

/// Related actions in one module.
struct GroupTile: View {
  let actions: [SuiteAction]
  let colors: [Color]
  let size: TileSize
  let run: (SuiteAction) -> Void

  var body: some View {
    HStack(spacing: 0) {
      ForEach(actions.prefix(size == .full ? 6 : 4)) { action in
        Button {
          run(action)
        } label: {
          VStack(spacing: 4) {
            GlyphBadge(symbol: action.symbol, colors: colors, size: size == .full ? 30 : 27)
            if size == .full {
              Text(Self.short(action.title)).font(.system(size: 10, weight: .medium)).lineLimit(1)
                .minimumScaleFactor(0.8)
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(action.shortcut.isEmpty ? action.title : "\(action.title)  \(action.shortcut)")
        .accessibilityLabel(action.title)
      }
    }
    .padding(.horizontal, 5)
    .modifier(TileSurface())
  }

  private static func short(_ title: String) -> String {
    switch title {
    case "Capture Area": "Area"
    case "Full Screen": "Screen"
    case "Copy Text": "Text"
    case "Float Window": "Window"
    case "Float Video": "Video"
    case "Float Screen": "Screen"
    default: title
    }
  }
}

/// A thick Control Center slider with its name above the track.
struct SliderTile: View {
  let title: String
  let symbol: String
  let level: Double?
  var dimmed = false
  let set: (Double) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(title).font(.system(size: 11, weight: .semibold))
        Spacer()
        Text(level.map { dimmed ? "Muted" : "\(Int(($0 * 100).rounded()))%" } ?? "Not adjustable")
          .font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
      }
      GeometryReader { space in
        let value = dimmed ? 0 : level ?? 0
        ZStack(alignment: .leading) {
          Capsule().fill(.primary.opacity(0.12))
          Capsule().fill(Color.white)
            .frame(width: 24 + (space.size.width - 24) * value)
            .shadow(color: .black.opacity(0.22), radius: 2)
          Image(systemName: symbol, variableValue: value).font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.black.opacity(0.65)).frame(width: 24)
        }
        .contentShape(Capsule())
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { drag in
            guard level != nil else { return }
            set(min(1, max(0, (drag.location.x - 12) / max(1, space.size.width - 24))))
          })
      }
      .frame(height: 24)
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
    .modifier(TileSurface())
    .opacity(level == nil ? 0.6 : 1)
    .accessibilityElement()
    .accessibilityLabel(title)
    .accessibilityValue(level.map { "\(Int(($0 * 100).rounded())) percent" } ?? "Not adjustable")
    .accessibilityAdjustableAction { direction in
      guard let level else { return }
      set(min(1, max(0, level + (direction == .increment ? 0.06 : -0.06))))
    }
  }
}

struct AwakeTile: View {
  @ObservedObject var awake: KeepAwake
  let size: TileSize
  let colors: [Color]
  let action: () -> Void

  var body: some View {
    ButtonTile(
      title: MacSwitch.awake.short, subtitle: awake.brief, symbol: MacSwitch.awake.symbol, colors: colors, size: size,
      on: awake.on, help: "\(MacSwitch.awake.rawValue) · \(awake.brief)", action: action
    )
    .accessibilityValue(awake.brief)
    .accessibilityAddTraits(awake.on ? .isSelected : [])
  }
}

struct PlayingTile: View {
  @ObservedObject var live: MenuLive
  let size: TileSize
  private let colors = [Color(red: 1, green: 0.4, blue: 0.55), Color(red: 0.85, green: 0.12, blue: 0.36)]

  var body: some View {
    Group {
      if size == .large {
        VStack(alignment: .leading, spacing: 6) {
          art(42)
          Spacer(minLength: 0)
          words
          HStack {
            Spacer()
            button("backward.fill", "Previous", live.previous)
            Spacer()
            button(live.track?.playing == true ? "pause.fill" : "play.fill", "Play or pause", live.playPause, size: 18)
            Spacer()
            button("forward.fill", "Next", live.next)
            Spacer()
          }
        }.padding(11)
      } else {
        HStack(spacing: 8) {
          art(34)
          words
          Spacer(minLength: 0)
          if size == .full { button("backward.fill", "Previous", live.previous) }
          button(live.track?.playing == true ? "pause.fill" : "play.fill", "Play or pause", live.playPause)
          if size == .full { button("forward.fill", "Next", live.next) }
        }.padding(.horizontal, 10)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .modifier(TileSurface())
    .onAppear { live.watchMedia() }
  }

  @ViewBuilder private func art(_ side: CGFloat) -> some View {
    if let artwork = live.artwork {
      Image(nsImage: artwork).resizable().aspectRatio(contentMode: .fill).frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)).accessibilityHidden(true)
    } else {
      GlyphBadge(symbol: "music.note", colors: colors, size: side, on: live.track != nil)
    }
  }

  private var words: some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(live.track?.title ?? "Not Playing").font(.system(size: 12, weight: .semibold))
      Text(live.track?.artist ?? "Music or Spotify").font(.system(size: 10)).foregroundStyle(.secondary)
    }.lineLimit(1)
  }

  private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void, size: CGFloat = 13) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: size)).frame(width: 26, height: 22).contentShape(Rectangle())
    }
    .buttonStyle(PressStyle()).disabled(live.track == nil).accessibilityLabel(label)
  }
}

struct FocusTile: View {
  @ObservedObject var controller: FocusController
  @ObservedObject private var store: FocusStore
  let size: TileSize

  init(controller: FocusController, size: TileSize) {
    self.controller = controller
    store = controller.store
    self.size = size
  }

  var body: some View {
    // A clock that is not running needs no redrawing.
    if store.clock.running {
      TimelineView(.periodic(from: .now, by: 1)) { face($0.date) }
    } else {
      face(Date())
    }
  }

  private func face(_ now: Date) -> some View {
    Group {
      switch size {
      case .small:
        Button { controller.toggle() } label: {
          ring(now, 40) {
            Image(systemName: store.clock.running ? "pause.fill" : "play.fill").font(.system(size: 13))
          }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(PressStyle()).accessibilityLabel(store.clock.running ? "Pause Focus" : "Start Focus")
      case .large:
        VStack(spacing: 6) {
          ring(now, 78) {
            Text(store.time(at: now)).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
          }
          HStack(spacing: 6) {
            round("arrow.counterclockwise", "Reset") { controller.reset() }.disabled(!store.clock.started)
            Button { controller.toggle() } label: {
              Label(store.clock.running ? "Pause" : store.clock.phase == .focus ? "Focus" : "Break",
                systemImage: store.clock.running ? "pause.fill" : "play.fill")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 24)
                .background(LinearGradient(colors: SuitePage.focus.gradient, startPoint: .top, endPoint: .bottom), in: Capsule())
            }.buttonStyle(PressStyle())
          }
        }.padding(10)
      default:
        HStack(spacing: 8) {
          ring(now, 34) { EmptyView() }
          VStack(alignment: .leading, spacing: 0) {
            Text(store.time(at: now)).font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(store.clock.phase.title).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer(minLength: 0)
          round(store.clock.running ? "pause.fill" : "play.fill", store.clock.running ? "Pause" : "Start") {
            controller.toggle()
          }
        }.padding(.horizontal, 10)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .modifier(TileSurface())
  }

  private func ring<Middle: View>(_ now: Date, _ side: CGFloat, @ViewBuilder middle: () -> Middle) -> some View {
    ZStack {
      Circle().stroke(.primary.opacity(0.12), lineWidth: side * 0.1)
      Circle().trim(from: 0, to: store.progress(at: now))
        .stroke(
          LinearGradient(colors: SuitePage.focus.gradient, startPoint: .top, endPoint: .bottom),
          style: StrokeStyle(lineWidth: side * 0.1, lineCap: .round)
        ).rotationEffect(.degrees(-90))
      middle()
    }.padding(side * 0.05).frame(width: side, height: side)
  }

  private func round(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24)
        .background(.primary.opacity(0.1), in: Circle())
    }.buttonStyle(PressStyle()).accessibilityLabel(label)
  }
}

struct TimersTile: View {
  @ObservedObject var store: ReminderStore
  let size: TileSize
  let expanded: Bool
  let toggle: () -> Void

  var body: some View {
    if let next = store.active.first {
      TimelineView(.periodic(from: .now, by: 1)) { context in
        tile(size == .small ? next.clock(at: context.date) : next.title, "\(next.clock(at: context.date)) left")
      }
    } else {
      tile("Timers", "None running")
    }
  }

  private func tile(_ title: String, _ subtitle: String) -> some View {
    ButtonTile(
      title: title, subtitle: subtitle, symbol: expanded ? "chevron.down" : "timer", colors: SuitePage.reminders.gradient,
      size: size, help: expanded ? "Hide timers" : "Show timers", action: toggle
    ).accessibilityValue(expanded ? "Expanded" : "Collapsed")
  }
}

struct BatteryTile: View {
  @ObservedObject var controller: BatteryController
  let size: TileSize
  let open: () -> Void

  var body: some View {
    let reading = controller.reading
    let percent = reading?.percent ?? 0
    let low = percent <= 20 && reading?.pluggedIn != true
    Button(action: open) {
      HStack(spacing: 8) {
        ZStack {
          Circle().stroke(.primary.opacity(0.12), lineWidth: 4)
          Circle().trim(from: 0, to: Double(percent) / 100)
            .stroke(low ? Color.red : Color.green, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            .rotationEffect(.degrees(-90))
          if size == .small && reading?.charging != true {
            Text("\(percent)").font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
          } else {
            Image(systemName: reading?.charging == true ? "bolt.fill" : "laptopcomputer")
              .font(.system(size: 12, weight: .semibold))
          }
        }.padding(2).frame(width: size == .small ? 40 : 34, height: size == .small ? 40 : 34)
        if size != .small {
          VStack(alignment: .leading, spacing: 0) {
            Text(reading.map { "\($0.percent)%" } ?? "Battery").font(.system(size: 14, weight: .semibold, design: .rounded))
              .monospacedDigit()
            Text(state).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer(minLength: 0)
        }
      }
      .padding(.horizontal, size == .small ? 0 : 11)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .modifier(TileSurface())
      .contentShape(Rectangle())
    }
    .buttonStyle(PressStyle())
    .help("Battery \(percent)%")
    .accessibilityLabel("Battery, \(percent) percent, \(state)")
    .onAppear { if controller.reading == nil { controller.refresh() } }
  }

  private var state: String {
    guard let reading = controller.reading else { return "" }
    return reading.charging ? "Charging" : reading.pluggedIn ? "Plugged in" : "On battery"
  }
}

struct EventTile: View {
  @ObservedObject var calendar: CalendarController
  let open: () -> Void
  let join: (CalendarEvent) -> Void

  var body: some View {
    let event = calendar.running ? calendar.soon ?? calendar.upcoming : nil
    Group {
      if let event {
        EventRow(event: event, day: event.start, now: calendar.now, clock: calendar.clock, size: 12, join: join)
          .padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
          .modifier(TileSurface())
          .contentShape(Rectangle())
          .onTapGesture(perform: open)
      } else {
        ButtonTile(
          title: "Calendar", subtitle: calendar.running ? "Nothing soon" : "Show events", symbol: "calendar",
          colors: SuitePage.calendar.gradient, size: .wide, action: open)
      }
    }
  }
}

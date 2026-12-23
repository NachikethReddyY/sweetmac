import SwiftUI

/// Square at the top, flaring out to meet the screen edge, and rounded underneath.
struct NotchShape: Shape {
  var radius: CGFloat
  var animatableData: CGFloat {
    get { radius }
    set { radius = newValue }
  }

  func path(in rect: CGRect) -> Path {
    let flare: CGFloat = 6
    var path = Path()
    path.move(to: CGPoint(x: rect.minX, y: rect.minY))
    path.addQuadCurve(
      to: CGPoint(x: rect.minX + flare, y: rect.minY + flare), control: CGPoint(x: rect.minX + flare, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.minX + flare, y: rect.maxY - radius))
    path.addQuadCurve(
      to: CGPoint(x: rect.minX + flare + radius, y: rect.maxY),
      control: CGPoint(x: rect.minX + flare, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.maxX - flare - radius, y: rect.maxY))
    path.addQuadCurve(
      to: CGPoint(x: rect.maxX - flare, y: rect.maxY - radius),
      control: CGPoint(x: rect.maxX - flare, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.maxX - flare, y: rect.minY + flare))
    path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - flare, y: rect.minY))
    path.closeSubpath()
    return path
  }
}

struct NotchView: View {
  @ObservedObject var controller: NotchController
  @ObservedObject var media: NotchMedia
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var spring: Animation? { reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.2) }

  var body: some View {
    let size = controller.size
    let shape = NotchShape(radius: controller.expanded ? 26 : 10)
    VStack(spacing: 0) {
      if controller.expanded {
        open.padding(.top, controller.metrics.height)
      } else {
        closed.frame(height: controller.metrics.height)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .top)
    .background(.black, in: shape)
    .clipShape(shape)
    .contentShape(shape)
    .onHover { controller.hovering($0) }
    .onTapGesture { controller.setExpanded(true) }
    .foregroundStyle(.white)
    .environment(\.colorScheme, .dark)
    .environment(\.controlActiveState, .key)
    .animation(spring, value: size)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .ignoresSafeArea()
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Notch")
  }

  /// The two sides of the camera housing.
  private var closed: some View {
    HStack(spacing: 0) {
      leading.frame(maxWidth: .infinity)
      Color.clear.frame(width: controller.metrics.width)
      trailing.frame(maxWidth: .infinity)
    }
    .font(.system(size: 12, weight: .semibold)).lineLimit(1)
  }

  @ViewBuilder private var leading: some View {
    switch controller.flash {
    case .volume(let level, let muted):
      Image(systemName: muted || level == 0 ? "speaker.slash.fill" : "speaker.wave.3.fill", variableValue: Double(level))
    case .power(let state):
      Text(state.pluggedIn ? "Charging" : state.percent <= 20 ? "Low Battery" : "On Battery")
        .foregroundStyle(!state.pluggedIn && state.percent <= 20 ? .red : .white)
    case nil:
      if media.track?.playing == true {
        artwork(20)
      } else if controller.timerText != nil {
        Image(systemName: "timer").foregroundStyle(FocusStyle.tint)
      }
    }
  }

  @ViewBuilder private var trailing: some View {
    switch controller.flash {
    case .volume(let level, let muted):
      Capsule().fill(.white.opacity(0.22)).frame(width: 56, height: 5)
        .overlay(alignment: .leading) {
          Capsule().frame(width: 56 * CGFloat(muted ? 0 : level))
        }
        .accessibilityElement().accessibilityLabel("Volume").accessibilityValue("\(Int(level * 100)) percent")
    case .power(let state):
      HStack(spacing: 4) {
        Text("\(state.percent)%").monospacedDigit()
        Image(systemName: state.pluggedIn ? "battery.100percent.bolt" : "battery.25percent")
          .foregroundStyle(state.pluggedIn ? .green : state.percent <= 20 ? .red : .white)
      }
    case nil:
      if let timer = controller.timerText {
        Text(timer).monospacedDigit().foregroundStyle(FocusStyle.tint)
      } else if media.track?.playing == true {
        SoundBars(moving: !reduceMotion)
      }
    }
  }

  private var open: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        if let track = media.track {
          artwork(56)
          VStack(alignment: .leading, spacing: 2) {
            Text(track.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Text(track.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer(minLength: 0)
          control("Previous", "backward.fill", media.previous)
          control(track.playing ? "Pause" : "Play", track.playing ? "pause.fill" : "play.fill", media.playPause)
          control("Next", "forward.fill", media.next)
        } else {
          TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 2) {
              Text(context.date, format: .dateTime.hour().minute()).font(.system(size: 26, weight: .semibold))
              Text(context.date, format: .dateTime.weekday(.wide).month().day())
                .font(.system(size: 12)).foregroundStyle(.secondary)
            }
          }
          Spacer(minLength: 0)
        }
        if let timer = controller.timerText {
          Label(timer, systemImage: "timer").monospacedDigit().font(.system(size: 13, weight: .semibold))
            .foregroundStyle(FocusStyle.tint).fixedSize()
        }
      }.frame(height: 58)
      ForEach(controller.events) { event in
        HStack(spacing: 8) {
          Image(systemName: "calendar").foregroundStyle(.red)
          Text(event.title).lineLimit(1)
          Spacer()
          Text(event.start, style: .time).foregroundStyle(.secondary)
        }.font(.system(size: 12)).frame(height: 10)
      }
    }
    .padding(.horizontal, 24).padding(.top, 14)
  }

  private func artwork(_ side: CGFloat) -> some View {
    Group {
      if let image = media.artwork {
        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
      } else {
        ZStack {
          Color.white.opacity(0.14)
          Image(systemName: "music.note").font(.system(size: side * 0.45))
        }
      }
    }
    .frame(width: side, height: side)
    .clipShape(RoundedRectangle(cornerRadius: side * 0.24, style: .continuous))
    .accessibilityHidden(true)
  }

  private func control(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 17)).frame(width: 30, height: 36).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(title)
  }
}

private struct SoundBars: View {
  let moving: Bool
  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 15, paused: !moving)) { context in
      let time = context.date.timeIntervalSinceReferenceDate
      HStack(spacing: 2) {
        ForEach(0..<4, id: \.self) { index in
          Capsule().frame(width: 2.5, height: 5 + 10 * abs(sin(time * (3 + Double(index)) + Double(index))))
        }
      }.frame(height: 16)
    }.accessibilityLabel("Playing")
  }
}

struct NotchSettings: View {
  @ObservedObject var controller: NotchController

  @MainActor init() { controller = .shared }

  var body: some View {
    Form {
      Section {
        Toggle("Show volume changes", isOn: $controller.showVolume)
        Toggle("Take over the volume keys", isOn: $controller.replaceVolume)
        if controller.replaceVolume && !controller.replacingVolume {
          Text("Allow Sweetmac under Accessibility, then turn this off and on.").foregroundStyle(.red)
        }
        Toggle("Show charging and low battery", isOn: $controller.showPower)
      } header: {
        Text("Alerts")
      } footer: {
        Text("Taking over the volume keys hides the macOS volume pop-up.")
      }
      Section {
        Toggle(
          "Show upcoming events",
          isOn: Binding(get: { controller.showCalendar }, set: { controller.setCalendar($0) }))
        if let problem = controller.calendarProblem { Text(problem).foregroundStyle(.red) }
      } header: {
        Text("Calendar")
      }
      Section {
        Text("Point at the notch to open it. Swipe sideways with two fingers to change tracks. Music and Spotify appear here, and macOS asks once to let Sweetmac control each.")
          .foregroundStyle(.secondary)
      }
    }.formStyle(.grouped)
  }
}

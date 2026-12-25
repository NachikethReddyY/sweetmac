import SwiftUI

/// The focus timer as a little instrument: keys that press in, a recessed screen, and sounds.
struct FlowPage: View {
  @ObservedObject var controller: NotchController
  @ObservedObject private var focus = FocusController.shared
  @ObservedObject private var store = FocusController.shared.store
  @ObservedObject private var ambient = Ambient.shared
  @State private var picking = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 12) {
      if !UtilityStore.shared.isEnabled(.focus) {
        Text("Turn on Focus to run sessions from here.").foregroundStyle(.secondary)
        NotchPill(title: "Turn On") {
          UtilityStore.shared.install(.focus)
          UtilityStore.shared.setEnabled(true, for: .focus)
        }
      } else if picking {
        FlowKey(title: "Back", symbol: "arrow.left") { picking = false }
        ForEach(Ambient.Kind.allCases, id: \.self) { kind in tile(kind) }
      } else {
        FlowKey(title: "Stop", symbol: "stop.fill") { focus.reset() }
        FlowKey(
          title: store.clock.running ? "Pause" : "Start", symbol: store.clock.running ? "pause.fill" : "play.fill",
          lit: true, action: focus.toggle)
        screen
        FlowKey(title: "Coffee break", symbol: "cup.and.saucer.fill") {
          if store.clock.phase == .focus { focus.skip() }
          focus.start()
        }
        Rectangle().fill(.white.opacity(0.1)).frame(width: 1, height: 44)
        FlowKey(title: "Sounds", symbol: ambient.playing == nil ? "music.note" : "waveform", lit: ambient.playing != nil) {
          picking = true
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .animation(reduceMotion ? nil : .snappy, value: picking)
  }

  private var screen: some View {
    TimelineView(.periodic(from: .now, by: reduceMotion ? 1 : 1 / 30)) { context in
      let resting = store.clock.phase != .focus && store.clock.running
      let done = 1 - store.progress(at: context.date)
      GeometryReader { space in
        let edge = max(2, space.size.width * done)
        ZStack(alignment: .leading) {
          LinearGradient(
            colors: [NotchStyle.orange.opacity(0.02), NotchStyle.orange.opacity(0.16)], startPoint: .leading,
            endPoint: .trailing
          ).frame(width: edge)
          Capsule().fill(Color(red: 0.95, green: 0.4, blue: 0.16)).frame(width: 2).offset(x: edge - 2)
            .shadow(color: NotchStyle.orange.opacity(0.8), radius: 5)
          if resting {
            marquee(width: space.size.width, at: context.date)
          } else {
            Text(store.time(at: context.date))
              .font(.system(size: 38, weight: .light, design: .monospaced)).frame(maxWidth: .infinity)
          }
        }.frame(maxHeight: .infinity)
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("\(store.clock.phase.title), \(store.time(at: context.date)) left")
    }
    .frame(height: 76)
    .background(Color.black, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(
        LinearGradient(colors: [.black, .white.opacity(0.18)], startPoint: .top, endPoint: .bottom), lineWidth: 1.5))
  }

  /// Dot-matrix lettering that drifts past during a break.
  private func marquee(width: CGFloat, at date: Date) -> some View {
    let span: CGFloat = 300
    let moved = reduceMotion ? 0 : CGFloat(date.timeIntervalSinceReferenceDate * 34).truncatingRemainder(dividingBy: span)
    return HStack(spacing: 0) {
      ForEach(0..<3, id: \.self) { _ in
        Text("☕︎ COFFEE BREAK").font(.system(size: 30, weight: .heavy, design: .monospaced))
          .fixedSize().frame(width: span)
      }
    }
    .offset(x: -moved)
    .frame(width: width, height: 76, alignment: .leading)
    .mask {
      Canvas { canvas, size in
        for x in stride(from: CGFloat(1), to: size.width, by: 3.4) {
          for y in stride(from: CGFloat(1), to: size.height, by: 3.4) {
            canvas.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 2.5, height: 2.5)), with: .color(.white))
          }
        }
      }
    }
  }

  private func tile(_ kind: Ambient.Kind) -> some View {
    let colours: [Color] =
      switch kind {
      case .calm: [Color(red: 0.62, green: 0.52, blue: 0.4), Color(red: 0.3, green: 0.24, blue: 0.18)]
      case .rain: [Color(red: 0.55, green: 0.66, blue: 0.75), Color(red: 0.2, green: 0.28, blue: 0.38)]
      case .waves: [Color(red: 0.2, green: 0.58, blue: 0.62), Color(red: 0.03, green: 0.2, blue: 0.34)]
      case .fan: [Color(white: 0.42), Color(white: 0.14)]
      }
    let chosen = ambient.playing == kind
    return Button { ambient.toggle(kind) } label: {
      ZStack {
        LinearGradient(colors: colours, startPoint: .topLeading, endPoint: .bottomTrailing)
        Text(kind.rawValue).font(.system(size: 17, weight: .medium, design: .serif))
        if chosen { Image(systemName: "waveform").font(.system(size: 11)).offset(y: 24) }
      }
      .frame(width: 84, height: 76)
      .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(.white.opacity(chosen ? 0.8 : 0.1), lineWidth: chosen ? 2 : 1))
    }
    .buttonStyle(.plain).accessibilityLabel("\(kind.rawValue) sound").accessibilityAddTraits(chosen ? .isSelected : [])
  }
}

/// A round key in a well, which sinks when pressed.
private struct FlowKey: View {
  let title: String
  let symbol: String
  var lit = false
  let action: () -> Void

  var body: some View {
    Button {
      NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
      action()
    } label: {
      Image(systemName: symbol).font(.system(size: 15, weight: .bold))
    }
    .buttonStyle(Press(lit: lit)).help(title).accessibilityLabel(title)
  }

  private struct Press: ButtonStyle {
    let lit: Bool

    func makeBody(configuration: Configuration) -> some View {
      let down = configuration.isPressed
      let face =
        lit ? [Color(red: 0.98, green: 0.5, blue: 0.24), Color(red: 0.87, green: 0.33, blue: 0.1)]
        : [Color(white: 0.2), Color(white: 0.09)]
      return configuration.label
        .frame(width: 40, height: 40)
        .background(LinearGradient(colors: face, startPoint: .top, endPoint: .bottom), in: Circle())
        .overlay(Circle().strokeBorder(.white.opacity(down ? 0.04 : 0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.7), radius: down ? 1 : 4, y: down ? 0 : 3)
        .scaleEffect(down ? 0.93 : 1)
        .padding(5)
        .background(Color.black.opacity(0.55), in: Circle())
        .contentShape(Circle())
        .animation(.easeOut(duration: 0.1), value: down)
    }
  }
}

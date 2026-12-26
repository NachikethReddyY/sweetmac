import SwiftUI

/// A song's picture, or its app's icon until there is one.
struct PlayerPicture: View {
  var image: NSImage?
  var app: String?
  var side: CGFloat
  var radius: CGFloat?

  var body: some View {
    Group {
      if let image {
        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
      } else {
        ZStack {
          Color.white.opacity(0.1)
          if let app, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().padding(side * 0.12)
          } else {
            Image(systemName: "music.note").font(.system(size: side * 0.4)).foregroundStyle(.secondary)
          }
        }
      }
    }
    .frame(width: side, height: side)
    .clipShape(RoundedRectangle(cornerRadius: radius ?? side * 0.2, style: .continuous))
  }
}

/// The picture of a song that isn't the current one, by its address.
struct PlayerThumb: View {
  var url: URL?
  var app: String?
  var side: CGFloat

  var body: some View {
    AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: {
      PlayerPicture(app: app, side: side)
    }
    .frame(width: side, height: side)
    .clipShape(RoundedRectangle(cornerRadius: side * 0.2, style: .continuous))
    .accessibilityHidden(true)
  }
}

/// A symbol that lights up in a circle when pointed at.
struct PlayerButton: View {
  let title: String
  let symbol: String
  var size: CGFloat = 15
  var side: CGFloat = 30
  /// Keeps the circle lit, for something that is on.
  var on = false
  let action: () -> Void
  @State private var over = false
  @Environment(\.accessibilityReduceMotion) private var still
  @Environment(\.isEnabled) private var enabled

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: size, weight: .medium))
        .contentTransition(still ? .identity : .symbolEffect(.replace))
        .frame(width: side, height: side)
        .background(.white.opacity(on ? 0.16 : over && enabled ? 0.1 : 0), in: Circle())
        .opacity(enabled ? 1 : 0.3)
        .contentShape(Circle())
    }
    .buttonStyle(PressIn())
    .onHover { over = $0 }
    .help(title).accessibilityLabel(title).accessibilityAddTraits(on ? .isSelected : [])
  }

  private struct PressIn: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
      configuration.label.scaleEffect(configuration.isPressed ? 0.88 : 1)
        .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
  }
}

/// Previous, play or pause, and next.
struct PlayerTransport: View {
  @ObservedObject var model: PlayerModel
  var scale: CGFloat = 1

  var body: some View {
    HStack(spacing: 16 * scale) {
      PlayerButton(title: "Previous", symbol: "backward.fill", size: 17 * scale, side: 36 * scale) { model.skip(.previous) }
      PlayerButton(
        title: model.playing ? "Pause" : "Play", symbol: model.playing ? "pause.fill" : "play.fill", size: 25 * scale,
        side: 40 * scale, action: model.toggle)
      PlayerButton(title: "Next", symbol: "forward.fill", size: 17 * scale, side: 36 * scale) { model.skip(.next) }
    }
    .disabled(model.source == nil)
  }
}

/// The time so far, a bar to move through the song with, and how long it is. The time is worked
/// out once a second, and only while this is on screen.
struct PlayerScrubber: View {
  @ObservedObject var model: PlayerModel
  /// The times go under the bar instead of beside it.
  var stacked = false
  @State private var dragged: Double?
  @State private var over = false

  var body: some View {
    // Ticks land as the seconds turn over.
    let start = model.clock.read.addingTimeInterval(-model.clock.position.truncatingRemainder(dividingBy: 1))
    TimelineView(Beat(start: start, running: model.clock.playing)) { context in
      let now = max(context.date, model.clock.read)
      let share = dragged ?? model.clock.share(at: now)
      let elapsed = dragged.map { $0 * model.clock.duration } ?? model.clock.elapsed(at: now)
      let known = model.clock.read != .distantPast
      Group {
        if stacked {
          VStack(spacing: 5) {
            bar(share)
            HStack {
              time(known ? PlayClock.text(elapsed) : "", .leading)
              Spacer()
              time(total, .trailing)
            }
          }
        } else {
          HStack(spacing: 8) {
            time(known ? PlayClock.text(elapsed) : "", .leading)
            bar(share)
            time(total, .trailing)
          }
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Position")
      .accessibilityValue(model.canSeek ? "\(PlayClock.text(elapsed)) of \(total)" : PlayClock.text(elapsed))
      .accessibilityAdjustableAction { direction in
        model.seek(to: elapsed + (direction == .increment ? 10 : -10))
      }
    }
  }

  private var total: String { model.canSeek ? PlayClock.text(model.clock.duration) : "" }

  private func time(_ text: String, _ edge: Alignment) -> some View {
    Text(text).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.7))
      .fixedSize().frame(minWidth: 28, alignment: edge)
  }

  private func bar(_ share: Double) -> some View {
    GeometryReader { space in
      let height: CGFloat = over || dragged != nil ? 7 : 5
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.18))
        Rectangle().fill(.white.opacity(0.78)).frame(width: space.size.width * min(1, max(0, share)))
      }
      .clipShape(Capsule())
      .frame(height: height).frame(maxHeight: .infinity)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { dragged = min(1, max(0, $0.location.x / max(1, space.size.width))) }
          .onEnded { _ in
            if let dragged { model.seek(to: dragged * model.clock.duration) }
            dragged = nil
          })
    }
    .frame(height: 14)
    .allowsHitTesting(model.canSeek)
    .onHover { over = $0 }
    .animation(.easeOut(duration: 0.15), value: over)
  }

  /// Once a second while playing, and never otherwise.
  private struct Beat: TimelineSchedule {
    let start: Date
    let running: Bool

    func entries(from date: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
      guard running else {
        var given = false
        return AnyIterator {
          defer { given = true }
          return given ? nil : date
        }
      }
      var next = start.addingTimeInterval(max(0, date.timeIntervalSince(start)).rounded(.down))
      return AnyIterator {
        defer { next.addTimeInterval(1) }
        return next
      }
    }
  }
}

/// The songs after this one. Click one to play it.
struct PlayerQueueList: View {
  @ObservedObject var model: PlayerModel
  static let row: CGFloat = 52

  static func height(_ count: Int) -> CGFloat { 34 + row * CGFloat(min(count, 5)) + 6 }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      PlayerHeading(text: model.queue.playlist.isEmpty ? "Next in this playlist" : "Next in \(model.queue.playlist)")
        .help("Songs you add to Music’s own Playing Next aren’t shared with other apps, so they aren’t listed.")
      ScrollView(showsIndicators: false) {
        VStack(spacing: 0) {
          ForEach(model.queue.items) { item in
            PlayerRow(label: "Play \(item.title), \(item.artist)", action: { model.play(item) }) { over in
              PlayerThumb(url: item.artwork, side: 40)
              PlayerNames(title: item.title, detail: item.artist)
              Spacer(minLength: 4)
              Image(systemName: "play.fill").font(.system(size: 12)).opacity(over ? 0.9 : 0)
            }
            .frame(height: Self.row)
          }
        }
      }
    }
    .onAppear { model.readPictures() }
    .onChange(of: model.queue.items.map(\.id)) { model.readPictures() }
  }
}

/// Where it can be heard, each with its volume, and what else can play.
struct PlayerOutputList: View {
  @ObservedObject var model: PlayerModel
  static let row: CGFloat = 42

  static func height(outputs: Int, others: Int) -> CGFloat {
    let players = others == 0 ? 0 : 34 + PlayerQueueList.row * CGFloat(others)
    return min(280, 34 + row * CGFloat(max(1, outputs)) + players + 8)
  }

  var body: some View {
    ScrollView(showsIndicators: false) {
      VStack(alignment: .leading, spacing: 0) {
        PlayerHeading(text: "Outputs")
        VStack(spacing: 6) {
          ForEach(model.outputs) { output in OutputRow(model: model, output: output) }
        }.padding(.horizontal, 12)
        if !model.others.isEmpty {
          PlayerHeading(text: "Players").padding(.top, 6)
          ForEach(model.others) { other in
            PlayerRow(label: "Switch to \(other.title), \(other.detail)", action: { model.pick(other) }) { _ in
              PlayerThumb(url: other.artwork, app: other.app, side: 40)
              PlayerNames(title: other.title, detail: other.detail)
              Spacer(minLength: 4)
              PlayerButton(
                title: other.playing == true ? "Pause \(other.title)" : "Play \(other.title)",
                symbol: other.playing == true ? "pause.fill" : "play.fill", size: 14
              ) { model.toggle(other) }
            }
            .frame(height: PlayerQueueList.row)
          }
        }
      }
    }
  }
}

/// A speaker as a slider: how much of it is filled is how loud it is.
private struct OutputRow: View {
  @ObservedObject var model: PlayerModel
  let output: PlayerOutput
  @State private var moved = false

  var body: some View {
    GeometryReader { space in
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(output.chosen ? 0.34 : 0.12))
        if let level = output.level, output.chosen {
          Rectangle().fill(.white.opacity(0.52)).frame(width: space.size.width * level)
        }
        HStack(spacing: 10) {
          Image(systemName: output.symbol).font(.system(size: 14)).frame(width: 22)
          Text(output.name).font(.system(size: 13)).lineLimit(1)
          Spacer(minLength: 4)
          if output.chosen { Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)) }
        }
        .foregroundStyle(output.chosen ? .black : .white).padding(.horizontal, 12)
      }
      .clipShape(Capsule()).contentShape(Capsule())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { drag in
            guard output.chosen, output.level != nil, moved || abs(drag.translation.width) > 3 else { return }
            moved = true
            model.setVolume(min(1, max(0, drag.location.x / max(1, space.size.width))), of: output)
          }
          .onEnded { _ in
            if !moved && !output.chosen { model.use(output) }
            moved = false
          })
    }
    .frame(height: 36)
    .help(output.chosen ? "Drag to change the volume" : "Play through \(output.name)")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(output.name)
    .accessibilityValue(output.level.map { "Volume \(Int(($0 * 100).rounded())) percent" } ?? "")
    .accessibilityAddTraits(output.chosen ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { if !output.chosen { model.use(output) } }
    .accessibilityAdjustableAction { direction in
      guard let level = output.level, output.chosen else { return }
      model.setVolume(min(1, max(0, level + (direction == .increment ? 0.06 : -0.06))), of: output)
    }
  }
}

private struct PlayerHeading: View {
  let text: String
  var body: some View {
    Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
      .padding(.horizontal, 16).frame(height: 34, alignment: .center).accessibilityAddTraits(.isHeader)
  }
}

private struct PlayerNames: View {
  let title: String
  let detail: String
  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(title).font(.system(size: 13, weight: .semibold))
      Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
    }.lineLimit(1)
  }
}

private struct PlayerRow<Content: View>: View {
  let label: String
  let action: () -> Void
  @ViewBuilder let content: (Bool) -> Content
  @State private var over = false

  var body: some View {
    HStack(spacing: 10) { content(over) }
      .padding(.horizontal, 8).frame(maxHeight: .infinity)
      .background(.white.opacity(over ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .padding(.horizontal, 8)
      .contentShape(Rectangle())
      .onTapGesture(perform: action)
      .onHover { over = $0 }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(label).accessibilityAddTraits(.isButton)
      .accessibilityAction(.default, action)
  }
}

/// The right-click menu, the same on every player.
struct PlayerMenu: View {
  @ObservedObject var model: PlayerModel

  var body: some View {
    if let source = model.source {
      Button("Show \(source.title)", action: model.show)
      if let favourite = model.favourite {
        Button(favourite ? "Remove from Favorites" : "Add to Favorites", action: model.star)
      }
      if model.player != nil { Button("Turn Shuffle On or Off", action: model.shuffle) }
      Button("Full Screen With Lyrics") { NowPlayingScreen.shared.show() }
    }
  }
}

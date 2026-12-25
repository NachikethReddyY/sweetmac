import SwiftUI
import Combine

/// The song filling the screen, with its lyrics. An ordinary window of Sweetmac's, which goes
/// when you press Escape or turn to another app. It is never shown on the lock screen.
@MainActor final class NowPlayingScreen {
  static let shared = NowPlayingScreen()
  private var window: Panel?
  private var watching: [NSObjectProtocol] = []
  private var watchingLock: AnyCancellable?
  private var before: NSRunningApplication?

  func show() {
    guard !ScreenLock.shared.locked else { return }
    guard window == nil else { return close() }
    let pointer = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
    DockPlayerController.shared.setOpen(false)
    if let front = NSWorkspace.shared.frontmostApplication, front != .current { before = front }
    let window = Panel(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.hidesOnDeactivate = false
    window.backgroundColor = .black
    // Over the menu bar, the Dock and what Sweetmac keeps beside them.
    window.level = .popUpMenu
    window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
    window.animationBehavior = .none
    window.contentView = FirstClickHostingView(
      rootView: NowPlayingView(model: .shared) { [weak self] in self?.close() })
    window.setFrame(screen.frame, display: true)
    window.alphaValue = 0
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    NSAnimationContext.runAnimationGroup {
      $0.duration = 0.25
      window.animator().alphaValue = 1
    }
    self.window = window
    PlayerModel.shared.opened()
    watchingLock = ScreenLock.shared.$locked.dropFirst().sink { [weak self] locked in
      if locked { self?.close(returning: false) }
    }
    for name in [NSApplication.didResignActiveNotification, NSApplication.didChangeScreenParametersNotification] {
      watching.append(
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.close(returning: false) }
        })
    }
  }

  func close(returning: Bool = true) {
    guard let window else { return }
    self.window = nil
    watching.forEach(NotificationCenter.default.removeObserver)
    watching = []
    watchingLock = nil
    PlayerModel.shared.closed()
    if returning { before?.activate() }
    before = nil
    NSAnimationContext.runAnimationGroup({
      $0.duration = 0.2
      window.animator().alphaValue = 0
    }, completionHandler: {
      MainActor.assumeIsolated {
        window.orderOut(nil)
        window.contentView = nil
      }
    })
  }
}

struct NowPlayingView: View {
  @ObservedObject var model: PlayerModel
  let close: () -> Void
  /// What the right-hand side shows.
  @State var side: Side? = .lyrics

  enum Side { case lyrics, queue }

  var body: some View {
    GeometryReader { space in
      // Drawn in proportion to the screen, within reason.
      let art = min(space.size.height * 0.46, space.size.width * 0.31, 560)
      ZStack {
        backdrop
        PlayerGlow(playing: model.playing, tint: model.tint)
          .frame(height: space.size.height * 0.15).frame(maxHeight: .infinity, alignment: .bottom)
          .allowsHitTesting(false)
        HStack(spacing: space.size.width * 0.075) {
          song(art).frame(width: art)
          if side != nil {
            right.frame(width: min(space.size.width * 0.44, 720), height: space.size.height * 0.76)
              .transition(.opacity)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        clock.frame(maxHeight: .infinity, alignment: .top).padding(.top, space.size.height * 0.05)
        corner.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(28)
        PlayerButton(title: "Close", symbol: "xmark", size: 14, side: 36, on: true, action: close)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(28)
      }
      .animation(.spring(duration: 0.45, bounce: 0.05), value: side)
    }
    .foregroundStyle(.white)
    .environment(\.colorScheme, .dark)
    .ignoresSafeArea()
    .onExitCommand(perform: close)
    .onAppear { model.openLyrics() }
    .onDisappear { model.closeLyrics() }
    .onChange(of: model.song) { model.readLyrics() }
    .onChange(of: model.queue.items.isEmpty) { if model.queue.items.isEmpty && side == .queue { side = .lyrics } }
    .accessibilityElement(children: .contain).accessibilityLabel("Now playing")
  }

  private var backdrop: some View {
    ZStack {
      Color(white: 0.09)
      if let art = model.art {
        Image(nsImage: art.backdrop).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
          .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity).clipped()
          .overlay(.black.opacity(0.5))
          .id(art.image).transition(.opacity)
      }
    }
    .animation(.easeInOut(duration: 0.8), value: model.art)
    .accessibilityHidden(true)
  }

  private var clock: some View {
    TimelineView(.everyMinute) { context in
      HStack(spacing: 8) {
        Text(context.date, format: .dateTime.hour().minute()).fontWeight(.bold)
        Text(context.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated)).opacity(0.55)
      }
      .font(.system(size: 14))
    }
  }

  private func song(_ art: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 18) {
      PlayerPicture(image: model.art?.image, app: model.source?.app, side: art, radius: 16)
        .shadow(color: .black.opacity(0.4), radius: 28, y: 14)
        .scaleEffect(model.playing ? 1 : 0.94)
        .animation(.spring(duration: 0.5, bounce: 0.2), value: model.playing)
        .accessibilityHidden(true)
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 3) {
          Text(model.source?.title ?? "Nothing playing").font(.system(size: 19, weight: .bold))
          Text(model.source?.detail ?? "Start some music or a video").font(.system(size: 15)).opacity(0.65)
        }.lineLimit(1)
        Spacer(minLength: 8)
        if let favourite = model.favourite {
          PlayerButton(
            title: favourite ? "Remove from Favorites" : "Add to Favorites", symbol: favourite ? "star.fill" : "star",
            on: favourite, action: model.star)
        }
      }
      PlayerScrubber(model: model, stacked: true)
      ZStack {
        PlayerTransport(model: model, scale: 1.2)
        if model.player != nil {
          PlayerButton(title: "Turn shuffle on or off", symbol: "shuffle", size: 14, action: model.shuffle)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      if let output = model.outputs.first(where: \.chosen), let level = output.level {
        HStack(spacing: 10) {
          Image(systemName: "speaker.fill")
          Slider(value: Binding(get: { level }, set: { model.setVolume($0, of: output) }), in: 0...1)
            .controlSize(.mini).tint(.white.opacity(0.8)).accessibilityLabel("Volume")
          Image(systemName: "speaker.wave.3.fill")
        }
        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
      }
    }
  }

  @ViewBuilder private var right: some View {
    switch side {
    case .queue: PlayerQueueList(model: model).frame(maxHeight: .infinity, alignment: .top)
    default: LyricsView(model: model)
    }
  }

  private var corner: some View {
    HStack(spacing: 4) {
      PlayerButton(title: "Lyrics", symbol: "quote.bubble", side: 36, on: side == .lyrics) {
        side = side == .lyrics ? nil : .lyrics
      }
      if !model.queue.items.isEmpty {
        PlayerButton(title: "Next in the playlist", symbol: "list.bullet", side: 36, on: side == .queue) {
          side = side == .queue ? nil : .queue
        }
      }
    }
    .padding(5).background(.white.opacity(0.1), in: Capsule())
    .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
  }
}

/// The words, following the song when their times are known. It sleeps between lines rather
/// than checking the time over and over.
struct LyricsView: View {
  @ObservedObject var model: PlayerModel
  @State private var place = Lyrics.Place()
  @Environment(\.accessibilityReduceMotion) private var still

  var body: some View {
    Group {
      if model.lyrics.isEmpty {
        empty
      } else {
        words
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    // Starts again whenever the song, the words or the position change.
    .task(id: Beat(clock: model.clock, lyrics: model.lyrics)) { await follow() }
  }

  private struct Beat: Equatable {
    let clock: PlayClock
    let lyrics: Lyrics
  }

  private func follow() async {
    while !Task.isCancelled {
      let time = model.clock.elapsed(at: Date())
      // A touch early, so the line is lit as it is sung.
      let now = model.lyrics.place(at: time + 0.15)
      if now != place { place = now }
      guard model.clock.playing, let next = model.lyrics.next(after: time + 0.15) else { return }
      try? await Task.sleep(for: .seconds(max(0.02, next - time - 0.15)))
    }
  }

  private var words: some View {
    ScrollViewReader { scroll in
      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 22) {
          Color.clear.frame(height: 120)
          ForEach(Array(model.lyrics.lines.enumerated()), id: \.offset) { index, line in
            row(line, index).id(index)
          }
          if model.lyrics.origin == .online {
            Text("Lyrics from LRCLIB").font(.system(size: 12)).opacity(0.4)
          }
          Color.clear.frame(height: 260)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .mask {
        LinearGradient(
          stops: [
            .init(color: .clear, location: 0), .init(color: .black, location: 0.16),
            .init(color: .black, location: 0.72), .init(color: .clear, location: 1),
          ], startPoint: .top, endPoint: .bottom)
      }
      .onChange(of: place.line, initial: true) { _, line in
        guard let line else { return }
        withAnimation(still ? nil : .spring(duration: 0.6, bounce: 0.08)) {
          scroll.scrollTo(line, anchor: UnitPoint(x: 0, y: 0.3))
        }
      }
    }
  }

  private func row(_ line: LyricLine, _ index: Int) -> some View {
    let timed = model.lyrics.timed
    let lit = place.line == index
    let far = timed ? abs(index - (place.line ?? 0)) : 0
    return text(line, lit: lit)
      .font(.system(size: timed ? 30 : 22, weight: .bold))
      .opacity(!timed ? 0.9 : lit ? 1 : max(0.16, 0.44 - Double(far) * 0.06))
      .blur(radius: !timed || lit || still ? 0 : min(2.4, CGFloat(far) * 0.5))
      .scaleEffect(lit && !still ? 1.03 : 1, anchor: .leading)
      .animation(.easeOut(duration: 0.35), value: place)
      .contentShape(Rectangle())
      .onTapGesture { if let start = line.start { model.seek(to: start) } }
      .accessibilityAddTraits(lit ? .isSelected : [])
  }

  /// Words with times of their own light up one by one. Otherwise the whole line does.
  private func text(_ line: LyricLine, lit: Bool) -> Text {
    guard lit, !line.words.isEmpty else { return Text(line.text.isEmpty ? " " : line.text) }
    return line.words.enumerated().reduce(Text("")) { text, item in
      let gap = item.offset == 0 ? "" : " "
      return text + Text(gap + item.element.text).foregroundColor(.white.opacity(item.offset < place.words ? 1 : 0.42))
    }
  }

  private var empty: some View {
    VStack(alignment: .leading, spacing: 14) {
      if model.findingLyrics {
        Text("Looking for lyrics…").font(.system(size: 22, weight: .bold)).opacity(0.5)
      } else {
        Text("No lyrics").font(.system(size: 26, weight: .bold))
        Text(reason).font(.system(size: 14)).opacity(0.7).frame(maxWidth: 420, alignment: .leading)
          .fixedSize(horizontal: false, vertical: true)
        if model.player != nil && !model.onlineLyrics {
          Button("Find Lyrics Online") { model.onlineLyrics = true }
            .buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 16).frame(height: 34).background(.white.opacity(0.18), in: Capsule())
          Text(PlayerSettings.onlineNote).font(.system(size: 12)).opacity(0.55).frame(maxWidth: 420, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  private var reason: String {
    if model.source == nil { return "Nothing is playing." }
    guard let player = model.player else { return "Lyrics are for songs in Music and Spotify." }
    if model.onlineLyrics { return "None were found for this song." }
    return player == .music
      ? "Music has none saved with this song. Music’s own streamed lyrics aren’t shared with other apps."
      : "Spotify doesn’t share its lyrics with other apps."
  }
}

/// The part of the Dock Shelf page about the player.
struct PlayerSettings: View {
  @ObservedObject var store: DockShelfStore
  @AppStorage(PlayerModel.onlineLyricsKey) private var online = false

  static let onlineNote =
    "This sends the title, artist and length of each song you view this way to lrclib.net, a free lyrics service. Nothing is sent while it is off."

  var body: some View {
    Section {
      Toggle(
        "Show a player on the Dock",
        isOn: Binding(get: { store.config.showsDockPlayer }, set: { store.config.dockPlayer = $0 }))
      Toggle("Find lyrics online", isOn: $online)
    } header: {
      Text("Player")
    } footer: {
      Text(
        "The player stands on the Dock while something plays, and for five minutes after. Point at it for its controls, and click the artwork for full screen with lyrics. Its moving bars are drawn, not measured from the sound. "
          + "Finding lyrics online: " + Self.onlineNote.prefix(1).lowercased() + Self.onlineNote.dropFirst())
    }
  }
}

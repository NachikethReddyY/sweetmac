import SwiftUI

struct MusicPage: View {
  @ObservedObject var model = PlayerModel.shared
  /// The list under the player.
  @State var section: PlayerSection?
  /// Told how much more room the list needs.
  var grow: (CGFloat) -> Void = { NotchController.shared.musicRoom = $0 }

  /// As much as fits in the notch's window.
  private var room: CGFloat {
    switch section {
    case .queue: min(210, PlayerQueueList.height(model.queue.items.count))
    case .outputs: min(210, PlayerOutputList.height(outputs: model.outputs.count, others: model.others.count))
    case nil: 0
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 14) {
        PlayerPictureButton(model: model, side: 62)
        VStack(alignment: .leading, spacing: 3) {
          Text(model.source?.title ?? "Nothing playing").font(.system(size: 14, weight: .semibold))
          Text(model.source?.detail ?? "Start some music or a video").font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .lineLimit(1).contentShape(Rectangle()).onTapGesture(perform: model.show)
        Spacer(minLength: 8)
        if model.source != nil {
          PlayerBars(playing: model.playing, color: model.tint.lighter(0.2)).frame(width: 24, height: 18)
        }
      }
      PlayerScrubber(model: model).padding(.top, 14)
        .disabled(model.source == nil).opacity(model.source == nil ? 0.35 : 1)
      HStack {
        left
        Spacer()
        PlayerTransport(model: model)
        Spacer()
        PlayerButton(
          title: "Outputs and players", symbol: model.outputs.first(where: \.chosen)?.symbol ?? "hifispeaker",
          on: section == .outputs
        ) { section = section == .outputs ? nil : .outputs }
      }.padding(.top, 6)
      if let section {
        Rectangle().fill(.white.opacity(0.1)).frame(height: 1).padding(.top, 9).padding(.horizontal, -16)
        Group {
          switch section {
          case .queue: PlayerQueueList(model: model)
          case .outputs: PlayerOutputList(model: model)
          }
        }
        .frame(height: room).padding(.horizontal, -12).transition(.slideUp)
      }
    }
    .background(alignment: .bottom) {
      // The artwork's colour comes through where the black thins out.
      LinearGradient(colors: [.clear, model.tint.color.opacity(0.3)], startPoint: .top, endPoint: .bottom)
        .frame(height: 96 + room).padding(.horizontal, -60).padding(.bottom, -24).allowsHitTesting(false)
    }
    .contextMenu {
      PlayerMenu(model: model)
      if !model.queue.items.isEmpty { Button("Next in the Playlist") { section = .queue } }
    }
    .onAppear {
      model.opened()
      grow(room)
    }
    .onDisappear {
      model.closed()
      grow(0)
    }
    .onChange(of: room) { grow(room) }
    .onChange(of: model.queue.items.isEmpty) {
      if model.queue.items.isEmpty && section == .queue { section = nil }
    }
  }

  /// The star where the player has favourites, otherwise the next best thing.
  @ViewBuilder private var left: some View {
    if let favourite = model.favourite {
      PlayerButton(
        title: favourite ? "Remove from Favorites" : "Add to Favorites", symbol: favourite ? "star.fill" : "star",
        on: favourite, action: model.star)
    } else {
      PlayerButton(title: "Full screen with lyrics", symbol: "arrow.up.left.and.arrow.down.right", size: 13) {
        NowPlayingScreen.shared.show()
      }.disabled(model.source == nil)
    }
  }
}

struct SoundBars: View {
  var body: some View {
    PlayerBars(playing: true).frame(width: 22, height: 16)
      .accessibilityElement().accessibilityLabel("Playing")
  }
}

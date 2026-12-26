import SwiftUI

/// The filmstrip with its cuts, the zoom blocks under it and the playhead over both.
struct ShotVideoTrack: View {
  @ObservedObject var model: ShotStudioModel
  let duration: Double
  /// The clip or zoom as it was when a drag began.
  @State private var grabbedClip: ShotVideoClip?
  @State private var grabbed: ShotVideoZoom?

  private let clipTop: CGFloat = 18
  private let clipHeight: CGFloat = 62
  private let zoomTop: CGFloat = 88
  private let zoomHeight: CGFloat = 30

  var body: some View {
    GeometryReader { frame in
      let width = frame.size.width
      let point = width / max(duration, 0.01)
      ZStack(alignment: .topLeading) {
        ruler(width: width, point: point)
        // What has been cut shows as an empty bed behind the clips.
        RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.08))
          .frame(width: width, height: clipHeight).offset(y: clipTop)
          .gesture(scrub(point))
        ForEach(model.edit.clips) { clip in self.clip(clip, width: width, point: point) }
        zoomBed(width: width, point: point)
        ForEach(model.edit.zooms) { zoom in block(zoom, point: point) }
        playhead(width: width, point: point)
      }.coordinateSpace(name: "track")
    }.frame(height: zoomTop + zoomHeight)
  }

  private func scrub(_ point: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: 0, coordinateSpace: .named("track"))
      .onChanged { model.seek($0.location.x / point) }
  }

  private func ruler(width: CGFloat, point: CGFloat) -> some View {
    let spacing = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600].first { $0 * point >= 64 } ?? 1200
    return ZStack(alignment: .topLeading) {
      Color.clear.frame(width: width, height: 14).contentShape(Rectangle())
      ForEach(Array(stride(from: 0, to: duration, by: spacing)), id: \.self) { time in
        Text(Self.label(time)).font(.system(size: 10).monospacedDigit())
          .foregroundStyle(.secondary).fixedSize().offset(x: time * point)
      }
    }.gesture(scrub(point))
      .accessibilityElement().accessibilityLabel("Playhead")
      .accessibilityValue(ShotStudio.clock(model.time))
      .accessibilityAdjustableAction { model.step($0 == .increment ? 1 : -1) }
  }

  private static func label(_ time: Double) -> String {
    time < 60 && time != time.rounded()
      ? String(format: "%.1fs", time) : String(format: "%d:%02d", Int(time) / 60, Int(time) % 60)
  }

  private func filmstrip(width: CGFloat) -> some View {
    HStack(spacing: 0) {
      ForEach(Array(model.thumbnails.enumerated()), id: \.offset) { item in
        Image(nsImage: item.element).resizable().scaledToFill()
          .frame(width: width / 14, height: clipHeight).clipped()
      }
    }.frame(width: width, height: clipHeight, alignment: .leading)
  }

  private func waves() -> some View {
    Canvas { context, size in
      let peaks = model.waveform
      guard !peaks.isEmpty else { return }
      var path = Path()
      let count = Int(size.width / 3)
      for index in 0..<max(0, count) {
        let value = CGFloat(peaks[index * peaks.count / count])
        let height = max(1, value * size.height)
        path.addRect(
          CGRect(x: CGFloat(index) * 3, y: size.height - height, width: 2, height: height))
      }
      context.fill(path, with: .color(.white.opacity(0.5)))
    }.allowsHitTesting(false)
  }

  private func clip(_ clip: ShotVideoClip, width: CGFloat, point: CGFloat) -> some View {
    let x = clip.start * point
    let size = max(4, (clip.end - clip.start) * point)
    let selected = clip.id == model.clipSelection
    return ZStack(alignment: .topLeading) {
      filmstrip(width: width).offset(x: -x).frame(width: size, alignment: .leading)
        .background(Color.gray.opacity(0.4))
      LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
      waves().frame(width: width, height: 20).offset(x: -x).frame(width: size, alignment: .leading)
        .offset(y: clipHeight - 22)
      if clip.speed != 1 {
        Text("\(clip.speed.formatted())×").font(.caption.bold()).foregroundStyle(.white)
          .padding(.horizontal, 6).padding(.vertical, 2)
          .background(.black.opacity(0.7), in: Capsule()).padding(.leading, 14).padding(.top, 5)
      }
    }
    .frame(width: size, height: clipHeight).clipShape(RoundedRectangle(cornerRadius: 8))
    .overlay(
      RoundedRectangle(cornerRadius: 8)
        .strokeBorder(selected ? Color.accentColor : .yellow, lineWidth: selected ? 3 : 2)
    )
    .contentShape(Rectangle())
    .gesture(
      DragGesture(minimumDistance: 0, coordinateSpace: .named("track"))
        .onChanged { model.seek($0.location.x / point) }
        .onEnded { drag in
          if abs(drag.translation.width) <= 2 {
            model.clipSelection = model.edit.clips.count > 1 || selected ? clip.id : nil
            if model.edit.clips.count == 1 { model.selection = nil }
          }
        }
    )
    .overlay(alignment: .leading) { trimHandle(clip, leading: true, point: point) }
    .overlay(alignment: .trailing) { trimHandle(clip, leading: false, point: point) }
    .offset(x: x, y: clipTop)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Clip from \(ShotStudio.clock(clip.start))")
    .accessibilityAction { model.clipSelection = clip.id }
  }

  private func trimHandle(_ clip: ShotVideoClip, leading: Bool, point: CGFloat) -> some View {
    let time = leading ? clip.start : clip.end
    let name = leading ? "Trim start" : "Trim end"
    func set(_ value: Double) {
      model.trim(clip.id, start: leading ? value : nil, end: leading ? nil : value)
    }
    return UnevenRoundedRectangle(
      topLeadingRadius: leading ? 8 : 0, bottomLeadingRadius: leading ? 8 : 0,
      bottomTrailingRadius: leading ? 0 : 8, topTrailingRadius: leading ? 0 : 8
    ).fill(.yellow).frame(width: 11, height: clipHeight)
      .overlay(Capsule().fill(.black.opacity(0.55)).frame(width: 2.5, height: 22))
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .named("track")).onChanged { drag in
          let original = grabbedClip ?? clip
          if grabbedClip == nil {
            grabbedClip = clip
            model.checkpoint()
          }
          set((leading ? original.start : original.end) + drag.translation.width / point)
          if let now = model.edit.clips.first(where: { $0.id == clip.id }) {
            model.seek(leading ? now.start : now.end - 0.01)
          }
        }.onEnded { _ in grabbedClip = nil }
      )
      .help(name).accessibilityElement().accessibilityLabel(name)
      .accessibilityValue(ShotStudio.clock(time))
      .accessibilityAdjustableAction { set(time + ($0 == .increment ? 0.5 : -0.5)) }
  }

  private func zoomBed(width: CGFloat, point: CGFloat) -> some View {
    RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.06))
      .overlay {
        if model.edit.zooms.isEmpty {
          Label("Click to add a zoom", systemImage: "plus.magnifyingglass")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      .frame(width: width, height: zoomHeight)
      .contentShape(Rectangle())
      .onTapGesture { spot in
        let time = spot.x / point
        model.seek(time)
        model.addZoom(at: time)
      }
      .offset(y: zoomTop)
      .accessibilityElement().accessibilityLabel("Add zoom")
      .accessibilityAction { model.addZoom() }
  }

  private func block(_ zoom: ShotVideoZoom, point: CGFloat) -> some View {
    let selected = zoom.id == model.selection
    let size = max(20, (zoom.end - zoom.start) * point)
    return Label(String(format: "%.1f×", zoom.scale), systemImage: "plus.magnifyingglass")
      .font(.caption.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
      .frame(width: size, height: zoomHeight)
      .background(
        Color.accentColor.opacity(selected ? 1 : 0.65), in: RoundedRectangle(cornerRadius: 8)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 8).strokeBorder(.primary, lineWidth: selected ? 2 : 0)
      )
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .named("track")).onChanged { drag in
          let original = grabbed ?? zoom
          if grabbed == nil {
            grabbed = zoom
            model.selection = zoom.id
            model.checkpoint()
          }
          if abs(drag.translation.width) > 2 {
            model.moveZoom(original, by: drag.translation.width / point)
          }
        }.onEnded { drag in
          if abs(drag.translation.width) <= 2 {
            // Show the zoom at full size so its position is easy to adjust.
            model.seek((zoom.start + zoom.end) / 2)
          }
          grabbed = nil
        }
      )
      .overlay(alignment: .leading) { zoomHandle(zoom, leading: true, point: point) }
      .overlay(alignment: .trailing) { zoomHandle(zoom, leading: false, point: point) }
      .offset(x: zoom.start * point, y: zoomTop)
      .accessibilityElement().accessibilityLabel("Zoom at \(ShotStudio.clock(zoom.start))")
      .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
      .accessibilityAction { model.selection = zoom.id }
  }

  private func zoomHandle(_ zoom: ShotVideoZoom, leading: Bool, point: CGFloat) -> some View {
    Capsule().fill(.white.opacity(0.9)).frame(width: 3, height: 14).frame(width: 9, height: zoomHeight)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .named("track")).onChanged { drag in
          let original = grabbed ?? zoom
          if grabbed == nil {
            grabbed = zoom
            model.selection = zoom.id
            model.checkpoint()
          }
          let value = (leading ? original.start : original.end) + drag.translation.width / point
          model.resizeZoom(start: leading ? value : nil, end: leading ? nil : value)
        }.onEnded { _ in grabbed = nil }
      )
  }

  private func playhead(width: CGFloat, point: CGFloat) -> some View {
    VStack(spacing: 0) {
      Circle().fill(Color.red).frame(width: 11, height: 11)
      Rectangle().fill(Color.red).frame(width: 2, height: zoomTop + zoomHeight - 17)
    }
    .offset(x: min(width - 6, max(-5, model.time * point - 5.5)), y: 6)
    .allowsHitTesting(false)
  }
}

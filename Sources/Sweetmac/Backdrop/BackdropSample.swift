import SwiftUI

/// A made-up desktop with the current look, so trying settings never touches the real screen.
/// Click a window to bring it forward, or the button to see it without.
struct BackdropSample: View {
  @ObservedObject var store: BackdropStore
  @State private var order: [Scene]
  @State private var softened: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  enum Scene: String, CaseIterable { case photos = "Photos", mail = "Mail", note = "Note" }

  init(store: BackdropStore, front: Scene = .note, softened: Bool = true) {
    self.store = store
    _order = State(initialValue: Scene.allCases.filter { $0 != front } + [front])
    _softened = State(initialValue: softened)
  }

  var body: some View {
    let front = order.last ?? .note
    ZStack {
      ZStack {
        wallpaper
        ForEach(order.filter { $0 != front }, id: \.self) { place($0) }
      }
      .modifier(Softened(store: store, on: softened))
      place(front).shadow(color: .black.opacity(0.3), radius: 14, y: 8)
    }
    .frame(height: 260).frame(maxWidth: .infinity).clipped()
    .overlay(alignment: .bottomTrailing) {
      Button(softened ? "Show Without" : "Show With") { change { softened.toggle() } }
        .controlSize(.small).secondaryAction().padding(10)
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Sample")
  }

  private func change(_ work: () -> Void) {
    let still = reduceMotion || store.reveal == .none
    withAnimation(still ? nil : .easeInOut(duration: store.duration), work)
  }

  private var wallpaper: some View {
    ZStack {
      LinearGradient(
        colors: [Color(red: 0.98, green: 0.62, blue: 0.32), Color(red: 0.84, green: 0.3, blue: 0.42), Color(red: 0.2, green: 0.24, blue: 0.56)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
      Ellipse().fill(Color(red: 1, green: 0.84, blue: 0.5).opacity(0.75)).frame(width: 260, height: 200).offset(x: 250, y: -110)
      Ellipse().fill(Color(red: 0.12, green: 0.5, blue: 0.56).opacity(0.8)).frame(width: 420, height: 180).offset(x: -190, y: 130)
    }
  }

  private func place(_ scene: Scene) -> some View {
    let offset: CGSize =
      switch scene {
      case .photos: CGSize(width: -170, height: -34)
      case .mail: CGSize(width: 180, height: 26)
      case .note: CGSize(width: 0, height: 4)
      }
    return Button {
      change { order = order.filter { $0 != scene } + [scene] }
    } label: {
      SampleWindow(scene: scene)
    }
    .buttonStyle(.plain).offset(offset)
    .accessibilityLabel(scene.rawValue).accessibilityHint("Brings this sample window forward")
  }
}

/// The look, painted inside one view.
private struct Softened: ViewModifier {
  @ObservedObject var store: BackdropStore
  let on: Bool
  /// The sample is about a third the size of a screen.
  private let scale = 0.35

  func body(content: Content) -> some View {
    let look = store.look
    let soft = store.blur == .soft
    content
      .overlay {
        content.blur(radius: (soft ? look.radius : 30) * scale, opaque: true)
          .overlay { if !soft { Color(nsColor: .windowBackgroundColor).opacity(0.35) } }
          .opacity(!on || look.blur == 0 ? 0 : soft ? 1 : look.frostOpacity)
          .allowsHitTesting(false).accessibilityHidden(true)
      }
      .overlay {
        ZStack {
          Color(white: 0.5).opacity(store.muted ? Double(BackdropPaint.mutedOpacity) : 0)
          Color(nsColor: store.tint.color).opacity(look.tintOpacity)
          Image(decorative: BackdropGrain.tile, scale: 2).resizable(resizingMode: .tile).opacity(look.grainOpacity)
        }.opacity(on ? 1 : 0).allowsHitTesting(false)
      }
  }
}

private struct SampleWindow: View {
  let scene: BackdropSample.Scene

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 5) {
        ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 7, height: 7) }
        Text(scene.rawValue).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 4)
        Spacer(minLength: 0)
      }.padding(.horizontal, 10).frame(height: 24)
      content.padding(.horizontal, 12).padding(.bottom, 12)
      Spacer(minLength: 0)
    }
    .frame(width: scene == .note ? 230 : 210, height: scene == .note ? 170 : 150)
    .background(Color(nsColor: .textBackgroundColor), in: shape)
    .overlay(shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
    .clipShape(shape).contentShape(shape)
  }

  @ViewBuilder private var content: some View {
    switch scene {
    case .note:
      VStack(alignment: .leading, spacing: 6) {
        Text("Packing list").font(.system(size: 15, weight: .bold))
        ForEach(["Passport and tickets", "Rain jacket", "Chargers", "Book for the train"], id: \.self) { item in
          Label(item, systemImage: item == "Rain jacket" ? "checkmark.circle.fill" : "circle").font(.system(size: 11))
        }
      }
    case .mail:
      VStack(alignment: .leading, spacing: 8) {
        ForEach([("Ana", "Dinner on Friday?"), ("Sam", "New draft to read"), ("Library", "Your book is ready")], id: \.0) { mail in
          HStack(spacing: 7) {
            Circle().fill(mail.0 == "Ana" ? Color.blue : mail.0 == "Sam" ? .pink : .green).frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
              Text(mail.0).font(.system(size: 10, weight: .semibold))
              Text(mail.1).font(.system(size: 9)).foregroundStyle(.secondary)
            }
          }
        }
      }
    case .photos:
      Grid(horizontalSpacing: 5, verticalSpacing: 5) {
        ForEach(0..<2, id: \.self) { row in
          GridRow {
            ForEach(0..<3, id: \.self) { column in
              RoundedRectangle(cornerRadius: 5)
                .fill([Color.orange, .teal, .purple, .green, .pink, .blue][row * 3 + column].gradient)
            }
          }
        }
      }
    }
  }
}

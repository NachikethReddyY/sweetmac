import SwiftUI

/// Drag over a window to choose the part to float.
struct FloatSelection: View {
  var prompt = "Drag over the part to float · esc cancels"
  let cancel: () -> Void
  let done: (CGRect) -> Void
  @State private var rect = CGRect.zero

  var body: some View {
    GeometryReader { space in
      ZStack(alignment: .topLeading) {
        Color.black.opacity(0.25)
        Rectangle().fill(Color.accentColor.opacity(0.2))
          .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 2))
          .frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
        Text(prompt)
          .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
          .padding(.horizontal, 12).padding(.vertical, 7).background(.black.opacity(0.7), in: Capsule())
          .frame(maxWidth: .infinity).padding(.top, 14)
      }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { drag in
            rect = CGRect(
              x: min(drag.startLocation.x, drag.location.x), y: min(drag.startLocation.y, drag.location.y),
              width: abs(drag.translation.width), height: abs(drag.translation.height)
            ).intersection(CGRect(origin: .zero, size: space.size))
          }
          .onEnded { _ in
            guard rect.width > 20, rect.height > 20 else { return cancel() }
            done(
              FloatCrop.clamped(
                CGRect(
                  x: rect.minX / space.size.width, y: rect.minY / space.size.height,
                  width: rect.width / space.size.width, height: rect.height / space.size.height)))
          })
    }
    .focusable().focusEffectDisabled().onExitCommand(perform: cancel)
  }
}

struct FloatSettings: View {
  @ObservedObject var controller: FloatController

  @MainActor init() { controller = .shared }

  var body: some View {
    Form {
      if let problem = controller.problem {
        Section { Text(problem).foregroundStyle(.red) }
      }
      Section("Two ways to watch") {
        LabeledContent {
          Button(controller.seeking ? "Looking…" : "Float", action: controller.floatVideo)
            .disabled(controller.seeking)
        } label: {
          Text("Video")
          Text("Only the video that is playing in the front window, with play and pause.")
        }
        LabeledContent {
          Button("Float", action: controller.floatScreen)
        } label: {
          Text("Screen")
          Text("A live view of a whole display. With two, the one the pointer isn’t on.")
        }
      }
      Section {
        let titles = ["Float or unfloat the front window", "Float part of it", "Float the video", "Float the screen"]
        ForEach(Array(titles.enumerated()), id: \.offset) {
          index, title in
          LabeledContent(title) {
            KeyRecorder(label: controller.shortcuts[index].label, register: { controller.register($0, at: index) })
          }
        }
      } header: {
        Text("Shortcuts")
      }
      Section {
        Picker("Frame rate", selection: $controller.rate) {
          ForEach(FloatWindow.rates, id: \.self) { Text("\($0) fps").tag($0) }
        }
        Toggle("Fade under the pointer and click through", isOn: $controller.clickThrough)
        if controller.count > 0 {
          Button("Close All \(controller.count)") { controller.closeAll() }
        }
      } footer: {
        Text("While fading is on, hold ⌘ over a picture to move or close it.")
      }
      Section("On a floating picture") {
        LabeledContent("Go to its window", value: "Double-click")
        LabeledContent("Zoom", value: "Pinch, ⌘-scroll or = −")
        LabeledContent("Move around", value: "Scroll or ⌘-drag")
        LabeledContent("Whole window", value: "0")
        LabeledContent("Pause the picture, or the video · Close", value: "Space · ⌫")
        LabeledContent("Say when it stops changing", value: "D")
        LabeledContent("Frame rate and more", value: "Right-click")
      }
    }.formStyle(.grouped)
  }
}

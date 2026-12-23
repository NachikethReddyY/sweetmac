import SwiftUI

/// A ring around the pointer with the chosen direction lit.
struct WindowDial: View {
  @ObservedObject var controller: WindowController
  private static let order: [WindowAction] = [.right, .bottomRight, .bottom, .bottomLeft, .left, .topLeft, .top, .topRight]

  var body: some View {
    ZStack {
      Circle().stroke(.black.opacity(0.55), lineWidth: 24).padding(20)
      if let choice = controller.choice {
        if let index = Self.order.firstIndex(of: choice) {
          Circle().trim(from: 0, to: 0.125).stroke(Color.accentColor, lineWidth: 24)
            .rotationEffect(.degrees(Double(index) * 45 - 22.5)).padding(20)
        } else {
          Circle().stroke(Color.accentColor, lineWidth: 24).padding(20)
        }
        Text(choice.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
          .padding(.horizontal, 8).padding(.vertical, 4).background(.black.opacity(0.7), in: Capsule())
      }
    }.padding(2)
  }
}

struct WindowPreview: View {
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    shape.fill(Color.accentColor.opacity(0.18)).overlay(shape.strokeBorder(Color.accentColor, lineWidth: 3))
  }
}

struct WindowSettings: View {
  @ObservedObject var controller: WindowController

  @MainActor init() { controller = .shared }

  var body: some View {
    Form {
      if controller.needsAccess {
        Section {
          LabeledContent("Accessibility access is needed to move windows.") {
            Button("Allow…") { controller.requestAccess() }
          }
        }
      }
      Section {
        Picker("Hold", selection: $controller.trigger) {
          ForEach(WindowTrigger.allCases) { Text($0.rawValue).tag($0) }
        }
        Toggle("Dial around the pointer", isOn: $controller.showDial)
        Toggle("Preview where the window will go", isOn: $controller.showPreview)
        Stepper(value: $controller.gap, in: 0...40, step: 2) {
          LabeledContent("Space between windows") { Text("\(controller.gap) pt").monospacedDigit() }
        }
      } header: {
        Text("Trigger")
      } footer: {
        Text("Move the pointer toward an edge or corner, then let go. Click while holding to maximize or center.")
      }
      Section("Keys while holding") {
        LabeledContent("Halves (press again for ⅔ and ⅓)", value: "← → ↑ ↓")
        LabeledContent("Quarters", value: "U I J K")
        LabeledContent("Thirds", value: "D F G")
        LabeledContent("Maximize · Almost · Center", value: "↩ M C")
        LabeledContent("Put back · Cancel", value: "Z  esc")
      }
    }.formStyle(.grouped)
  }
}

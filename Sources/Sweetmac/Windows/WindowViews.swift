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

  @ObservedObject private var shortcuts = WindowShortcuts.shared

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
        Stepper(value: $controller.margin, in: 0...80, step: 4) {
          LabeledContent("Extra space at screen edges") { Text("\(controller.margin) pt").monospacedDigit() }
        }
      } header: {
        Text("Trigger")
      } footer: {
        Text("Move the pointer toward an edge or corner, then let go. Click while holding to maximize or center.")
      }
      SwitcherSettings()
      Section {
        Toggle("Drag a window to an edge or corner", isOn: $controller.dragToSnap)
        Toggle("Two-finger swipe on a title bar", isOn: $controller.swipeToSnap)
        Picker(selection: $controller.grab) {
          ForEach(WindowGrab.allCases) { Text($0.rawValue).tag($0) }
        } label: {
          Text("Drag from anywhere in a window")
          Text("Hold these keys and drag to move it. Add ⇧ to resize it from the nearest corner.")
        }
      } header: {
        Text("Pointer")
      } footer: {
        Text("The top edge fills the screen and the bottom gives thirds. Swipe left or right for halves, up to fill, down to put back. macOS may show its own outline too; the window goes where Sweetmac’s shows.")
      }
      Section {
        ForEach(WindowCommand.builtIn, id: \.self) { command in
          LabeledContent(command.title) { WindowKeyField(shortcuts: shortcuts, command: command) }
        }
        Button("Restore Standard Shortcuts", action: shortcuts.reset)
      } header: {
        Text("Shortcuts")
      } footer: {
        Text("Press a half again for two thirds, then one third. Delete removes a shortcut. While tiling is on, the arrows and −/= belong to it.")
      }
      Section("Your Sizes") {
        ForEach($shortcuts.custom) { $size in
          VStack(alignment: .leading) {
            HStack {
              TextField("Name", text: $size.name).labelsHidden()
              WindowKeyField(shortcuts: shortcuts, command: .custom(size.id))
              Button("Remove", systemImage: "minus.circle") { shortcuts.custom.removeAll { $0.id == size.id } }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            Slider(value: $size.width, in: 0.2...1, step: 0.05) { Text("Width \(Int(size.width * 100))%") }
            Slider(value: $size.height, in: 0.2...1, step: 0.05) { Text("Height \(Int(size.height * 100))%") }
            HStack {
              Picker("Across", selection: $size.x) {
                Text("Left").tag(0.0)
                Text("Middle").tag(0.5)
                Text("Right").tag(1.0)
              }
              Picker("Down", selection: $size.y) {
                Text("Top").tag(0.0)
                Text("Middle").tag(0.5)
                Text("Bottom").tag(1.0)
              }
            }
          }
        }
        Button("Add Size") { shortcuts.custom.append(CustomSize()) }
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

private struct SwitcherSettings: View {
  @ObservedObject private var switcher = Switcher.shared

  var body: some View {
    Section {
      Toggle("Switch windows with ⌥Tab", isOn: $switcher.on)
      Toggle("Take over ⌘Tab too", isOn: $switcher.commandTab).disabled(!switcher.on)
      Picker("Show windows as", selection: $switcher.style) {
        ForEach(SwitcherStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented).disabled(!switcher.on)
      Text("⌥` switches between the front app’s windows. While it’s open: W closes, M minimises, H hides, Q quits and / searches.")
        .font(.caption).foregroundStyle(.secondary)
    } header: {
      Text("Window Switcher")
    } footer: {
      Text(
        "Every window on every desktop, most recent app first. Choosing one on another desktop takes you there and leaves this one as it was. Tab or the arrows move, letting go chooses, Escape cancels."
      )
    }
  }
}

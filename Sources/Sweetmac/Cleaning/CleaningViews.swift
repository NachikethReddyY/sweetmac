import SwiftUI

struct CleaningCover: View {
  @ObservedObject var controller: CleaningController
  @State private var holding = false

  var body: some View {
    ZStack {
      if !controller.blackScreen { Rectangle().fill(.ultraThinMaterial) }
      Color.black.opacity(controller.blackScreen ? 1 : 0.6)
      VStack(spacing: 14) {
        Image(systemName: "keyboard").font(.system(size: 52)).accessibilityHidden(true)
        Text("Keyboard locked").font(.system(size: 40, weight: .bold))
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
          let left = max(0, Int((controller.until?.timeIntervalSince(context.date) ?? 0).rounded(.up)))
          Text("Wipe away. It unlocks by itself in \(left / 60):\(String(format: "%02d", left % 60)).")
            .font(.title3).monospacedDigit()
        }.foregroundStyle(.secondary)
        unlock.padding(.top, 18)
      }.padding(40)
    }
    .environment(\.colorScheme, .dark)
    .ignoresSafeArea()
  }

  /// Held rather than clicked, so a cloth brushing the trackpad doesn't end it.
  private var unlock: some View {
    Text("Hold to Unlock").font(.headline).frame(width: 190, height: 46)
      .background {
        ZStack(alignment: .leading) {
          Color.white.opacity(0.16)
          Color.white.opacity(0.3).frame(width: holding ? 190 : 0)
            .animation(holding ? .linear(duration: 1) : .easeOut(duration: 0.15), value: holding)
        }
      }
      .clipShape(Capsule()).contentShape(Capsule())
      .onLongPressGesture(minimumDuration: 1, perform: controller.stop) { holding = $0 }
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { controller.stop() }
  }
}

struct CleaningPage: View {
  @ObservedObject var controller: CleaningController

  @MainActor init() { controller = .shared }

  var body: some View {
    Form {
      Section {
        VStack(spacing: 12) {
          Image(systemName: "keyboard").font(.system(size: 46)).foregroundStyle(.secondary)
            .accessibilityHidden(true)
          Text("Lock the keys, then wipe.").font(.title3.weight(.semibold))
          Button("Lock Keyboard") { controller.start() }.primaryAction().controlSize(.extraLarge)
          if let problem = controller.problem {
            Text(problem).foregroundStyle(.red).multilineTextAlignment(.center)
          }
        }.frame(maxWidth: .infinity).padding(.vertical, 18)
      }
      Section {
        Picker("Unlock by itself after", selection: $controller.minutes) {
          ForEach(CleaningController.minuteChoices, id: \.self) { Text("\($0) min").tag($0) }
        }
        Toggle("Black screen, for wiping the display too", isOn: $controller.blackScreen)
      } footer: {
        Text("Your pointer keeps working: hold the on-screen button to unlock. The power and Touch ID button can’t be locked.")
      }
    }.formStyle(.grouped)
  }
}

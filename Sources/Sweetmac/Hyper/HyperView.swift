import SwiftUI

struct HyperKeycap: View {
  let title: String
  var symbol: String?
  var lit = false
  var width: CGFloat = 46
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
    VStack(spacing: 2) {
      if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .semibold)) }
      Text(title).font(.system(size: symbol == nil ? 18 : 10, weight: .medium)).lineLimit(1)
        .minimumScaleFactor(0.7)
    }
    .padding(.horizontal, 6).frame(width: width, height: 46)
    .foregroundStyle(lit ? Color.white : .primary)
    .background {
      if lit {
        shape.fill(LinearGradient(colors: SuitePage.hyperkey.gradient, startPoint: .top, endPoint: .bottom))
      } else {
        shape.fill(Color(nsColor: .controlBackgroundColor))
      }
    }
    .overlay(shape.strokeBorder(.primary.opacity(lit ? 0 : 0.12)))
    .shadow(color: .black.opacity(lit ? 0.05 : 0.14), radius: lit ? 1 : 2, y: lit ? 0.5 : 2)
    .offset(y: lit ? 1.5 : 0)
  }
}

struct HyperArtwork: View {
  let active: Bool
  var body: some View {
    HStack(spacing: 9) {
      HyperKeycap(title: "caps lock", symbol: "capslock.fill", lit: active, width: 78)
      Image(systemName: "arrow.right").font(.headline).foregroundStyle(.secondary)
      VStack(spacing: 7) {
        HStack(spacing: 7) {
          HyperKeycap(title: "⌃", lit: active)
          HyperKeycap(title: "⌥", lit: active)
        }
        HStack(spacing: 7) {
          HyperKeycap(title: "⇧", lit: active)
          HyperKeycap(title: "⌘", lit: active)
        }
      }
    }.frame(width: 230, height: 120).accessibilityHidden(true)
  }
}

struct HyperView: View {
  @ObservedObject var hyper = HyperController.shared
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    Form {
      if hyper.status == .needsAccess {
        Section {
          LabeledContent {
            Button("Allow…") { hyper.requestAccess() }.primaryAction()
          } label: {
            Label("Accessibility access needed", systemImage: "hand.raised.fill")
            Text(
              "Turn on Sweetmac in Privacy & Security → Accessibility. It lets Sweetmac add modifiers to your key presses. This page updates when it’s on."
            )
          }
        }
      }
      if let rival = hyper.rival {
        Section {
          Label("\(rival) is also running. Quit it so both apps don’t change the same key.",
            systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
      }
      Section {
        tester
      }
      Section {
        Picker("Key", selection: $hyper.trigger) {
          ForEach(HyperTrigger.allCases) { Text($0.rawValue).tag($0) }
        }
        Picker("Hold for", selection: $hyper.modifiers) {
          ForEach(HyperModifiers.allCases) { Text($0.rawValue).tag($0) }
        }
        Picker("Tap for", selection: $hyper.tap) {
          ForEach(HyperTap.allCases) { Text($0.rawValue).tag($0) }
        }
      } footer: {
        Text(
          "To use it, record a shortcut in any app while holding \(hyper.trigger.rawValue). It doesn’t work in password fields. macOS reserves Hyper with period for collecting diagnostics."
        )
      }
      Section {
        LoginToggle()
      } footer: {
        Text("Your key returns to normal when Sweetmac quits or Hyper Key is off.")
      }
    }.formStyle(.grouped)
  }

  private var tester: some View {
    VStack(spacing: 12) {
      HStack(spacing: 8) {
        ForEach(hyper.modifiers.symbols, id: \.self) { HyperKeycap(title: $0, lit: hyper.held) }
        Text("+").foregroundStyle(.tertiary)
        HyperKeycap(title: hyper.lastKey ?? "?", lit: hyper.held && hyper.lastKey != nil, width: 58)
      }
      Text(
        hyper.status == .active
          ? hyper.held
            ? "Now press another key" : "Hold \(hyper.trigger.rawValue) and press a key to try it"
          : "Allow access to try it here"
      ).font(.callout).foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity).padding(.vertical, 12)
    .animation(reduce ? nil : .easeOut(duration: 0.08), value: hyper.held)
    .accessibilityElement(children: .combine)
  }
}

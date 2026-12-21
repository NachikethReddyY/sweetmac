import SwiftUI

struct ClipboardSettings: View {
  @ObservedObject var history: History
  @State private var clearing = false
  @State private var trusted = AXIsProcessTrusted()

  var body: some View {
    Form {
      Section {
        Toggle(isOn: Binding(get: { !history.paused }, set: { history.paused = !$0 })) {
          Text("Save new copies")
          Text(
            history.paused
              ? "Paused. Copies made now won’t appear in history."
              : history.clips.count == 1
                ? "1 item saved on this Mac" : "\(history.clips.count) items saved on this Mac")
        }
      } header: {
        Text("History")
      }
      Section("Capture") {
        Toggle("Text and links", isOn: $history.captureText)
        Toggle("Images", isOn: $history.captureImages)
        Toggle("Files", isOn: $history.captureFiles)
      }.disabled(history.paused)
      Section("Keyboard") {
        LabeledContent("Show history") {
          Text("⇧⌘V").font(.body.weight(.medium)).monospaced()
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .accessibilityLabel("Shift Command V")
        }
        Toggle(isOn: $history.pasteOnReturn) {
          Text("Paste on Return")
          Text("Return pastes into the app you were using. Otherwise it copies the item.")
        }
        if history.pasteOnReturn && !trusted {
          HStack {
            Text("Return copies the item until you allow Accessibility access.").foregroundStyle(
              .secondary)
            Spacer()
            Button("Allow Access…") {
              NotificationCenter.default.post(name: .enablePaste, object: nil)
            }
          }
        }
      }
      Section {
        HStack {
          let bytes = history.diskBytes
          LabeledContent("Space used", value: bytes == 0 ? "None" : bytes.fileSize)
          Spacer()
          Button("Clear History…", role: .destructive) { clearing = true }.disabled(
            history.clips.isEmpty)
        }
        if history.storageError {
          Label(
            "Some changes couldn’t be saved to ~/.sweet/clipboard.",
            systemImage: "exclamationmark.triangle.fill"
          ).foregroundStyle(.red)
        }

      } header: {
        Text("Storage")
      } footer: {
        Text(
          "Copies stay on this Mac until you delete them. There’s no item or storage limit beyond available disk space."
        )
      }
    }.formStyle(.grouped).toggleStyle(.switch)
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in trusted = AXIsProcessTrusted() }
      .alert("Clear clipboard history?", isPresented: $clearing) {
        Button("Cancel", role: .cancel) {}
        Button("Clear History", role: .destructive) { history.clips.removeAll() }
      } message: {
        Text(
          "This removes all saved copies, including items in collections. The current system clipboard stays intact."
        )
      }
  }
}

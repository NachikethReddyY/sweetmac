import SwiftUI

/// Sections for the Switches page.
struct KeySoundsSettings: View {
  @ObservedObject var sounds = KeySounds.shared

  var body: some View {
    Section {
      Toggle(isOn: $sounds.on) {
        Text("Play a sound for each key")
        Text("Like a mechanical keyboard, in every app.")
      }
      if sounds.on {
        if sounds.needsAccess {
          LabeledContent("Accessibility access is needed to hear key presses.") {
            Button("Allow…") { sounds.requestAccess() }
          }
        }
        Picker("Sound", selection: $sounds.style) {
          ForEach(KeySoundStyle.allCases) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        LabeledContent("Volume") {
          HStack {
            Slider(value: $sounds.volume, in: 0.05...1).labelsHidden().accessibilityLabel("Volume")
            Button("Try It") { sounds.playSample() }
          }
        }
        Toggle("Also when a key is let go", isOn: $sounds.releases)
        Toggle(isOn: $sounds.quietOnMicrophone) {
          Text("Silent while Sweetmac uses the microphone")
          Text("During dictation and screen recordings with your voice.")
        }
      }
    } header: {
      Text("Key Sounds")
    } footer: {
      Text("Sweetmac never stores which keys you press. Password fields and modifier keys stay silent, and a held key sounds once.")
    }
  }
}

import SwiftUI

struct BatteryPage: View {
  @ObservedObject var battery: BatteryController
  @State private var seen = false

  @MainActor init() { self.init(battery: .shared) }
  init(battery: BatteryController) { self.battery = battery }

  var body: some View {
    Group {
      if let reading = battery.reading {
        form(reading)
      } else if BatteryReading.hasBattery {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ContentUnavailableView(
          "This Mac has no battery", systemImage: "powerplug",
          description: Text("Battery works on MacBooks. There is nothing to show here."))
      }
    }
    .background(SeenInWindow { visible in
      seen = visible
      battery.setVisible(visible, "page")
    })
  }

  private func form(_ reading: BatteryReading) -> some View {
    Form {
      Section { BatteryOverview(battery: battery, reading: reading, moving: seen).padding(.vertical, 4) }
      Section("Menu Bar") {
        Toggle(isOn: $battery.showsInMenuBar) {
          Text("Show the battery in the menu bar")
          Text("Click it for everything above. You can hide macOS’s own in System Settings → Menu Bar.")
        }
        Toggle("Show the percentage", isOn: $battery.showsPercent).disabled(!battery.showsInMenuBar)
      }
      Section {
        Toggle("When charging reaches a level", isOn: $battery.rules.remindsCharged)
        if battery.rules.remindsCharged { level($battery.rules.upper, BatteryRules.uppers) }
        Toggle("When the battery falls to a level", isOn: $battery.rules.remindsDrained)
        if battery.rules.remindsDrained { level($battery.rules.lower, BatteryRules.lowers) }
        Toggle(isOn: $battery.rules.warnsWhenFull) {
          Text("When it has been full for a long time")
          Text("After 4 hours at 100% and still plugged in.")
        }
        Toggle(isOn: $battery.rules.warnsWhenWarm) {
          Text("When it gets warm")
          Text("At \(BatteryStory.degrees(BatteryReading.warm)) or more. Charging and heavy work both warm it up.")
        }
      } header: {
        Text("Remind Me")
      } footer: {
        Text("A small banner, without a sound. Reminders don’t change how your Mac charges.")
      }
      if #available(macOS 26.4, *) { limit(reading) }
    }.formStyle(.grouped)
  }

  /// macOS’s own limit, which works without any helper. Sweetmac shows it and leads to it.
  private func limit(_ reading: BatteryReading) -> some View {
    Section {
      LabeledContent {
        Button("Open Battery Settings") { battery.openSystemSettings() }
      } label: {
        Text(reading.macLimit.map { "macOS stops charging at \($0)%" } ?? "Let macOS stop charging early")
        Text("Click ⓘ beside Charging, then choose 80 to 100%. For Macs with Apple silicon.")
      }
    } header: {
      Text("Charge Limit")
    } footer: {
      Text("macOS holds this limit itself, also during sleep, and still charges to 100% now and then to keep its readings right.")
    }
  }

  private func level(_ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
    LabeledContent("Level") {
      HStack {
        Slider(
          value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
          in: Double(range.lowerBound)...Double(range.upperBound)
        ).frame(width: 200).labelsHidden().accessibilityLabel("Level")
        Text("\(value.wrappedValue)%").monospacedDigit().frame(width: 44, alignment: .trailing)
      }
    }
  }
}

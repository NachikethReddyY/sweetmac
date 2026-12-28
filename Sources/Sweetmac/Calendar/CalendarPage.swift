import SwiftUI

/// Turns the calendar on in one place. Turning on the first is when macOS asks for access.
struct CalendarToggle: View {
  @ObservedObject var calendar: CalendarController = .shared
  let place: CalendarController.Place

  var body: some View {
    Toggle(isOn: Binding(get: { calendar.shows(place) }, set: { calendar.set(place, $0) })) {
      switch place {
      case .menuBar:
        Text("Show your calendar in the menu bar")
        Text("Today’s events in a menu, and a countdown to the next one.")
      case .notch:
        Text("Show your calendar in the notch")
        Text("The coming week on its Calendar page and Nook block.")
      case .dock:
        Text("Show your calendar beside the Dock")
        Text("What is on or next, as a section of the Dock Shelf.")
      }
    }
    if calendar.refused {
      LabeledContent {
        Button("Open Settings", action: calendar.openPrivacy)
      } label: {
        Text("Turn on Sweetmac in System Settings, under Privacy & Security → Calendars.").foregroundStyle(.red)
      }
    }
  }
}

struct CalendarPage: View {
  @ObservedObject var calendar: CalendarController = .shared
  @ObservedObject var store: UtilityStore = .shared

  var body: some View {
    Form {
      Section {
        toggle(.menuBar)
        toggle(.notch, needs: .notch)
        toggle(.dock, needs: .dockshelf)
        if calendar.refused || (calendar.access == .denied && !calendar.places.isEmpty) {
          LabeledContent {
            Button("Open Settings", action: calendar.openPrivacy)
          } label: {
            Text("Sweetmac can’t see your calendar").foregroundStyle(.red)
            Text("Turn it on in System Settings, under Privacy & Security → Calendars.")
          }
        }
      } footer: {
        Text("macOS asks for access when you turn on the first one. Events are read on this Mac and stay on it. Sweetmac adds an event only when you click Add Event.")
      }
      Section("Personal Week") {
        Toggle("Show personal week in the island", isOn: Binding(
          get: { calendar.personalWeekStart != nil },
          set: { calendar.personalWeekStart = $0 ? calendar.now : nil }))
        if calendar.personalWeekStart != nil {
          DatePicker("First day of week 1", selection: Binding(
            get: { calendar.personalWeekStart ?? calendar.now },
            set: { calendar.personalWeekStart = $0 }), displayedComponents: [.date])
        }
      }
      Section("Events") {
        Picker("Count down in the menu bar", selection: $calendar.lead) {
          ForEach(CalendarController.leads, id: \.self) { Text($0 == 0 ? "Off" : "\($0) minutes before").tag($0) }
        }.disabled(!calendar.shows(.menuBar))
        Toggle("Show all-day events", isOn: $calendar.showsAllDay)
        Toggle("Show declined and cancelled events", isOn: $calendar.showsDeclined)
      }
      if !calendar.calendars.isEmpty {
        Section("Calendars") {
          ForEach(calendar.calendars) { info in
            Toggle(isOn: Binding(
              get: { !calendar.hidden.contains(info.id) },
              set: { if $0 { calendar.hidden.remove(info.id) } else { calendar.hidden.insert(info.id) } })
            ) {
              HStack(spacing: 8) {
                Circle().fill(Color(nsColor: info.color)).frame(width: 9, height: 9).accessibilityHidden(true)
                Text(info.title)
                Text(info.account).foregroundStyle(.secondary)
              }
            }
          }
        }
      }
    }
    .formStyle(.grouped)
    .onAppear { calendar.checkAccess() }
  }

  @ViewBuilder private func toggle(_ place: CalendarController.Place, needs tool: SuitePage? = nil) -> some View {
    Toggle(isOn: Binding(get: { calendar.shows(place) }, set: { calendar.set(place, $0) })) {
      Text(place == .menuBar ? "In the menu bar" : place == .notch ? "In the notch" : "Beside the Dock")
      if let tool, !store.isEnabled(tool) {
        Text("Turn on \(tool.rawValue) in Discover first.")
      } else {
        Text(place == .menuBar ? "Today’s events in a menu, with a countdown to the next one."
          : place == .notch ? "The coming week and the month, on the notch’s Calendar page."
          : "What is on or next, as a section of the Dock Shelf.")
      }
    }.disabled(tool.map { !store.isEnabled($0) } ?? false)
  }
}

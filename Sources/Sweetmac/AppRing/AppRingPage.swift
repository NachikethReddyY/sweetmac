import SwiftUI

struct AppRingPage: View {
  @ObservedObject var ring: AppRing
  @ObservedObject private var shortcut: GlobalShortcut
  @State private var picking = false
  @State private var open: [String] = []

  @MainActor init() { self.init(ring: .shared) }

  init(ring: AppRing) {
    self.ring = ring
    shortcut = ring.shortcut
  }

  private enum Showing: String, CaseIterable { case open = "While open", always = "Always", never = "Never" }

  var body: some View {
    Form {
      Section {
        LabeledContent("Show App Ring") { KeyRecorder(label: shortcut.key.label, register: shortcut.register) }
        if let problem = shortcut.problem { Text(problem).foregroundStyle(.red) }
        Picker("Mouse button", selection: $ring.button) {
          Text("Off").tag(Int?.none)
          Text("Middle").tag(Int?.some(2))
          ForEach(3..<8) { Text("Button \($0 + 1)").tag(Int?.some($0)) }
        }
        if ring.needsAccessibility {
          LabeledContent("The mouse button needs Accessibility") {
            Button("Allow…") { Permission.accessibility.request { ring.refreshButton() } }
          }
        }
        Picker("How to use it", selection: $ring.hold) { ForEach(RingHold.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
        LabeledContent("Try it") { Button("Open App Ring") { ring.open() } }
      } header: {
        Text("Open")
      } footer: {
        Text(
          (ring.hold == .hold ? "Let go over the middle to cancel. A quick tap leaves the ring open. " : "")
            + "Point in the direction of an app, or type the start of its name. Escape or the middle cancels."
            + (ring.button == nil ? "" : " Other apps don’t get the clicks of that mouse button while App Ring is on."))
      }
      Section("Look") {
        Picker("Style", selection: $ring.style) { ForEach(RingStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
          .pickerStyle(.segmented)
        LabeledContent("Size") { Slider(value: $ring.scale, in: 0.7...1.5) }
        Picker("Animation", selection: $ring.motion) { ForEach(RingMotion.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
          .pickerStyle(.segmented)
        LabeledContent("Speed") {
          Slider(value: $ring.speed, in: 0.5...2) { Text("Speed") } minimumValueLabel: { Text("Slow") } maximumValueLabel: { Text("Fast") }
            .labelsHidden()
        }
      }
      Section {
        Picker("Order", selection: $ring.order) { ForEach(RingOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
        ForEach(listed) { app in
          HStack(spacing: 8) {
            Image(nsImage: app.icon).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
            Text(app.name)
            Spacer()
            Picker("Show \(app.name)", selection: showing(app.id)) {
              ForEach(Showing.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().fixedSize()
          }
        }
        Button("Add App…") { picking = true }
      } header: {
        Text("Apps")
      } footer: {
        Text("Apps that are always shown come first, and open when you choose them.")
      }
    }
    .formStyle(.grouped)
    .fileImporter(isPresented: $picking, allowedContentTypes: [.application], allowsMultipleSelection: true) { result in
      for url in (try? result.get()) ?? [] {
        if let id = Bundle(url: url)?.bundleIdentifier { showing(id).wrappedValue = .always }
      }
    }
    .fileDialogDefaultDirectory(URL(fileURLWithPath: "/Applications"))
    .onAppear { refresh() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
  }

  private func refresh() {
    ring.refreshButton()
    open = RingApps.running().compactMap(\.bundleIdentifier)
  }

  /// Pinned apps in their order, then everything open or hidden by name.
  private var listed: [AppRing.Item] {
    var seen = Set(ring.pinned)
    let rest = (open + ring.hidden).filter { seen.insert($0).inserted }.compactMap { ring.apps.item($0, app: nil) }
      .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    return ring.pinned.compactMap { ring.apps.item($0, app: nil) } + rest
  }

  private func showing(_ id: String) -> Binding<Showing> {
    Binding {
      ring.pinned.contains(id) ? .always : ring.hidden.contains(id) ? .never : .open
    } set: { value in
      if value != .always || !ring.pinned.contains(id) {
        ring.pinned.removeAll { $0 == id }
        if value == .always { ring.pinned.append(id) }
      }
      ring.hidden.removeAll { $0 == id }
      if value == .never { ring.hidden.append(id) }
    }
  }
}

import Dictation
import SwiftUI

enum SuitePage: String, CaseIterable, Identifiable {
  case library = "Discover"
  case clipboard = "Clipboard"
  case screenshot = "Screenshot"
  case notes = "Notes"
  case care = "Mac Care"
  case reminders = "Reminders"
  case focus = "Focus"
  case backdrop = "Backdrop"
  case calendar = "Calendar"
  case cleaning = "Clean Keyboard"
  case dictation = "Dictation"
  case skyhigh = "Sky High"
  case autocomplete = "Autocomplete"
  case notch = "Notch"
  case studio = "Studio"
  case switches = "Switches"
  case battery = "Battery"
  case windows = "Window Snap"
  case appkeys = "App Keys"
  case float = "Float"
  case orbit = "Orbit"
  case appring = "App Ring"
  case video = "Video Downloader"
  case converter = "Converter"
  case dockshelf = "Dock Shelf"
  case glance = "Glance"
  case hyperkey = "Hyper Key"
  case permissions = "Permissions"
  case general = "Settings"
  var id: Self { self }
  static var tools: [Self] { allCases.filter { ![.library, .permissions, .general].contains($0) && ($0 != .battery || BatteryReading.hasBattery) } }
  var settingsPage: Self {
    switch self {
    case .reminders: .focus
    case .appring: .appkeys
    default: self
    }
  }

  var settingsMembers: [Self] {
    switch settingsPage {
    case .focus: [.focus, .reminders]
    case .appkeys: [.appkeys, .appring]
    default: [self]
    }
  }

  static var settingsTools: [Self] { tools.filter { $0.settingsPage == $0 } }

  var settingsTitle: String {
    switch settingsPage {
    case .focus: "Focus & Reminders"
    case .appkeys: "App Launcher"
    default: rawValue
    }
  }

  var settingsSummary: String {
    switch settingsPage {
    case .focus: "Run focus sessions and keep track of timed reminders."
    case .appkeys: "Launch apps and switch windows with keys or a ring around the pointer."
    default: summary
    }
  }

  var symbol: String {
    switch self {
    case .library: return "square.grid.2x2.fill"
    case .clipboard: return "doc.on.clipboard"
    case .screenshot: return "camera.viewfinder"
    case .notes: return "note.text"
    case .care: return "sparkles"
    case .reminders: return "timer"
    case .focus: return "rhombus.fill"
    case .backdrop: return "square.stack.3d.down.right"
    case .float: return "pip"
    case .orbit: return "circle.hexagongrid"
    case .appring: return "circle.dashed"
    case .video: return "arrow.down.circle"
    case .windows: return "rectangle.split.2x1"
    case .appkeys: return "a.square"
    case .notch: return "macbook"
    case .studio: return "wand.and.stars"
    case .switches: return "switch.2"
    case .battery: return "battery.75percent"
    case .calendar: return "calendar"
    case .cleaning: return "keyboard"
    case .dictation: return "mic"
    case .skyhigh: return "text.bubble"
    case .autocomplete: return "text.cursor"
    case .converter: return "film"
    case .dockshelf: return "dock.rectangle"
    case .glance: return "faceid"
    case .hyperkey: return "capslock"
    case .permissions: return "hand.raised"
    case .general: return "gearshape"
    }
  }
  var tint: Color {
    switch self {
    case .library: return .accentColor
    case .clipboard: return .blue
    case .screenshot: return .pink
    case .notes: return .orange
    case .care: return .purple
    case .reminders: return .green
    case .focus: return FocusStyle.tint
    case .backdrop: return .teal
    case .float: return .mint
    case .orbit: return .pink
    case .appring: return .purple
    case .video: return .red
    case .windows: return .indigo
    case .appkeys: return .teal
    case .notch: return .gray
    case .studio: return .purple
    case .switches: return .blue
    case .battery: return .green
    case .calendar: return .red
    case .cleaning: return .cyan
    case .dictation: return .blue
    case .skyhigh: return .indigo
    case .autocomplete: return .cyan
    case .converter: return .teal
    case .dockshelf: return .brown
    case .glance: return .indigo
    case .hyperkey: return .red
    case .permissions: return .green
    case .general: return .secondary
    }
  }
  var summary: String {
    switch self {
    case .clipboard: return "Find and reuse copied text, links, images and files."
    case .care: return "Review storage, find duplicates and check app updates."
    case .screenshot: return "Capture, annotate, pin and extract text from your screen."
    case .notes: return "Write Markdown notes with live math, units and currencies."
    case .reminders: return "Set short timers that are hard to miss."
    case .cleaning: return "Lock your keyboard while you wipe it clean."
    case .dictation: return "Hold a key, talk, and clean text is typed where you are."
    case .skyhigh: return "Ask Claude about the window in front of you."
    case .autocomplete: return "Suggests the next words as you type, in any app."
    case .notch: return "Music, timers and alerts around the camera notch."
    case .studio: return "Arrange the notch, add plugins and build your own."
    case .switches: return "Keep awake, Dark Mode, desktop icons and more."
    case .battery: return "See where the power goes and how your battery is doing."
    case .calendar: return "Today’s events in the menu bar, the notch and beside the Dock."
    case .windows: return "Arrange windows by holding one key."
    case .appkeys: return "Hold one key and press a letter to go to an app."
    case .float: return "Keep any window in view as a floating picture."
    case .orbit: return "Open and drop onto favorites around your pointer."
    case .appring: return "Switch apps from a ring around your pointer."
    case .video: return "Save a video or its sound from a link."
    case .focus: return "Work in Pomodoro sessions, with breaks and blocking."
    case .backdrop: return "Soften everything behind the window you are using."
    case .converter: return "Convert images and audio, and compress videos into MP4."
    case .dockshelf: return "Put files, stats and your own widgets on both sides of the Dock."
    case .hyperkey: return "Turn Caps Lock into one key that holds ⌃⌥⇧⌘."
    case .glance: return "Use camera presence to hide clipboard history when you leave."
    default: return ""
    }
  }
}

final class SuiteNavigation: ObservableObject {
  @Published var showPreferences = false
  @Published var back: [SuitePage] = []
  @Published var forward: [SuitePage] = []
  private var traversing = false
  @Published var page: SuitePage = .library {
    didSet {
      if oldValue != page && !traversing {
        back.append(oldValue)
        forward = []
      }
      if page != .clipboard { showPreferences = false }
    }
  }
  func move(backwards: Bool) {
    traversing = true
    defer { traversing = false }
    if backwards, let target = back.popLast() {
      forward.append(page)
      page = target
    } else if !backwards, let target = forward.popLast() {
      back.append(page)
      page = target
    }
  }
}

struct SuiteView: View {
  @ObservedObject var navigation: SuiteNavigation
  @ObservedObject var history: History
  @ObservedObject var care: CareModel
  @AppStorage("suiteAppearance") private var appearance = "system"
  @ObservedObject var converter: ConverterModel
  @State private var filter = ""
  @State private var searchFocus = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @ObservedObject var store: UtilityStore = .shared
  @State private var removing: SuitePage?

  private var installed: [SuitePage] { SuitePage.settingsTools.filter { settingsState($0) != .available } }

  private func settingsState(_ page: SuitePage) -> InstallationState {
    if page.settingsMembers.contains(where: store.isEnabled) { return .enabled }
    return page.settingsMembers.contains(where: store.isInstalled) ? .disabled : .available
  }

  private func installSettings(_ page: SuitePage) {
    page.settingsMembers.forEach(store.install)
  }

  var body: some View {
    GeometryReader { bounds in
      NavigationSplitView {
        sidebar.navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 260)
      } detail: {
        Group {
          switch navigation.page {
          case .library: library
          case .general: general
          case .permissions: PermissionsView()
          case .clipboard, .reminders, .focus, .backdrop, .cleaning, .notch, .studio, .switches, .battery, .calendar, .windows, .appkeys, .float, .orbit, .appring, .video, .care, .glance, .converter, .notes, .screenshot, .hyperkey, .dockshelf, .dictation, .skyhigh, .autocomplete:
            GeometryReader { pane in
              detail(navigation.page)
                .frame(width: pane.size.width, height: pane.size.height, alignment: .top)
            }
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          .background(Color(nsColor: .windowBackgroundColor))
          .toolbar {
            ToolbarItemGroup(placement: .navigation) {
              Button("Back", systemImage: "chevron.backward") { navigation.move(backwards: true) }
                .disabled(navigation.back.isEmpty)
              Button("Forward", systemImage: "chevron.forward") {
                navigation.move(backwards: false)
              }
              .disabled(navigation.forward.isEmpty)
            }
          }
      }
      .frame(width: bounds.size.width, height: bounds.size.height, alignment: .top)
    }
    .frame(minWidth: 820, minHeight: 570)
    .onChange(of: navigation.page) { _, page in if page != .library { filter = "" } }
    .preferredColorScheme(appearance == "system" ? nil : appearance == "dark" ? .dark : .light)
    .alert(
      "Uninstall \(removing?.rawValue ?? "utility")?",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      presenting: removing
    ) { tool in
      Button("Cancel", role: .cancel) {}
      Button("Uninstall", role: .destructive) {
        guard !locked(tool) else { return }
        if navigation.page == tool { navigate(.library) }
        store.uninstall(tool)
      }
    } message: { tool in
      Text(
        "This stops \(tool.rawValue) and removes it from the sidebar. Your data and settings stay on this Mac, and you can get it again from Discover."
      )
    }
  }

  /// Permissions that an enabled utility can't work without.
  private var missingPermissions: Int {
    Permission.allCases.filter { permission in
      permission.tools.contains { store.isEnabled($0) } && permission.status != .allowed
    }.count
  }

  private func navigate(_ page: SuitePage) {
    navigation.page = page
  }

  private func locked(_ tool: SuitePage) -> Bool {
    (tool == .care && care.busy) || (tool == .converter && converter.busy)
  }

  // MARK: Sidebar

  /// A native source list: one selection highlight, standard row metrics and sidebar
  /// search, so the window reads like System Settings or the App Store.
  private var sidebar: some View {
    List(
      selection: Binding<SuitePage?>(
        get: { navigation.page.settingsPage }, set: { if let page = $0 { navigate(page) } })
    ) {
      sidebarLabel(.library).tag(SuitePage.library)
      if !installed.isEmpty {
        Section("Installed") {
          ForEach(installed) { tool in
            sidebarLabel(tool)
              .tag(tool)
              .contextMenu { options(tool) }
          }
        }
      }
      Section {
        sidebarLabel(.permissions).badge(missingPermissions).tag(SuitePage.permissions)
        sidebarLabel(.general).tag(SuitePage.general)
      }
    }
    .listStyle(.sidebar)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: installed)
    .searchable(text: $filter, placement: .sidebar, prompt: "Search Utilities")
    .modifier(SearchFocus(request: searchFocus))
    .onChange(of: filter) { _, value in if !value.isEmpty { navigate(.library) } }
    .background {
      if navigation.page != .clipboard || navigation.showPreferences {
        Button("Find") { searchFocus += 1 }.keyboardShortcut("f").opacity(0)
          .accessibilityHidden(true)
      }
    }
    .background(shortcuts)
  }

  private func sidebarLabel(_ page: SuitePage) -> some View {
    let off = SuitePage.tools.contains(page) && settingsState(page) != .enabled
    return HStack(spacing: 6) {
      Label {
        Text(page.settingsTitle).foregroundStyle(off ? .secondary : .primary)
      } icon: {
        UtilityIcon(tool: page, size: 20, dimmed: off)
      }
      Spacer(minLength: 4)
      if SuitePage.tools.contains(page) { sidebarStatus(page) }
    }
  }

  /// ⌘1 opens Discover, ⌘2… open installed utilities in sidebar order.
  private var shortcuts: some View {
    let pages = [SuitePage.library] + installed
    return ZStack {
      ForEach(Array(pages.prefix(9).enumerated()), id: \.element) { index, page in
        Button(page.settingsTitle) { navigate(page) }
          .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
      }
    }.opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
  }

  @ViewBuilder private func sidebarStatus(_ tool: SuitePage) -> some View {
    if settingsState(tool) != .enabled {
      Text("Off").font(.caption).foregroundStyle(.tertiary).help("\(tool.rawValue) is turned off")
    } else if tool == .converter && converter.busy {
      ProgressView().controlSize(.mini).accessibilityLabel("Converting")
    } else if tool == .care && care.busy {
      ProgressView().controlSize(.mini).accessibilityLabel(care.activity)
    } else if tool == .clipboard && history.paused {
      Image(systemName: "pause.fill").font(.caption2).foregroundStyle(.secondary)
        .help("Capture paused").accessibilityLabel("Capture paused")
    }
  }

  // MARK: Management

  @ViewBuilder private func options(_ tool: SuitePage) -> some View {
    if navigation.page.settingsPage != tool {
      Button("Open \(tool.settingsTitle)") { navigate(tool) }
    }
    if tool.settingsMembers.count > 1 {
      ForEach(tool.settingsMembers) { member in
        if store.isInstalled(member) {
          Menu(member.rawValue) {
            Button(store.isEnabled(member) ? "Turn Off" : "Turn On") {
              store.setEnabled(!store.isEnabled(member), for: member)
            }
            Button("Uninstall…", role: .destructive) { removing = member }
          }
        }
      }
    } else {
      if tool == .clipboard && store.isEnabled(tool) {
        Button("Show Clipboard History") {
          NotificationCenter.default.post(name: .openClipboard, object: nil)
        }
      }
      Divider()
      Button(store.isEnabled(tool) ? "Turn Off" : "Turn On") {
        store.setEnabled(!store.isEnabled(tool), for: tool)
      }.disabled(locked(tool))
      Button("Uninstall…", role: .destructive) { removing = tool }.disabled(locked(tool))
    }
  }

  private func perform(_ tool: SuitePage) {
    if tool.settingsMembers.count > 1 {
      if settingsState(tool) == .available { installSettings(tool) }
      navigate(tool)
      return
    }
    switch store.state(for: tool) {
    case .available:
      store.install(tool)
      navigate(tool)
    case .disabled: store.setEnabled(true, for: tool)
    case .enabled:
      if tool == .notes {
        NotesController.shared.open()
      } else if tool == .clipboard {
        NotificationCenter.default.post(name: .openClipboard, object: nil)
      } else {
        navigate(tool)
      }
    }
  }

  // MARK: Utility page

  private func detail(_ tool: SuitePage) -> some View {
    let page = tool.settingsPage
    let state = settingsState(page)
    return VStack(spacing: 0) {
      header(page, state: state)
        .padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 14)
        .frame(maxWidth: 880)
      GeometryReader { space in
        Group {
          if page == .focus {
            FocusPage(reminders: tool == .reminders || (!store.isInstalled(.focus) && store.isInstalled(.reminders)))
              .id(tool)
          } else if page == .appkeys {
            AppLauncherSettings(ring: tool == .appring || (!store.isInstalled(.appkeys) && store.isInstalled(.appring)))
              .id(tool)
          } else {
            switch state {
            case .available: productPage(tool)
            case .disabled: turnedOff(tool)
            case .enabled:
              switch tool {
              case .clipboard:
                ClipboardPage(history: history, preferences: $navigation.showPreferences)
              case .screenshot: ScreenshotPage()
              case .notes: NotesSettings(book: Notebook.shared, controller: NotesController.shared)
              case .converter: ConverterView(model: converter)
              case .glance: GlanceSettings()
              case .hyperkey: HyperView()
              case .backdrop: BackdropPage()
              case .float: FloatSettings()
              case .orbit: OrbitSettings()
              case .video: VideoPage()
              case .windows: WindowSettings()
              case .notch: NotchSettings()
              case .studio: StudioView()
              case .switches: SwitchesView()
              case .battery: BatteryPage()
              case .calendar: CalendarPage()
              case .cleaning: CleaningPage()
              case .dictation:
                Dictation.shared.page(
                  isOn: { store.isEnabled(.dictation) }, setOn: { store.setEnabled($0, for: .dictation) })
              case .skyhigh: SkyHighPage()
              case .autocomplete: AutocompletePage()
              case .care: CareView(model: care)
              case .dockshelf: DockShelfSettings()
              default: EmptyView()
              }
            }
          }
        }.frame(width: min(space.size.width, 880), height: space.size.height, alignment: .top)
      }.frame(maxWidth: 880)
    }
  }

  /// Compact identity row in the System Settings manner: icon, name and one line of context
  /// on the left; the page's primary action and its on/off switch on the right. Uninstall is
  /// destructive and rare, so it lives in the overflow menu rather than beside the primary.
  private func header(_ tool: SuitePage, state: InstallationState) -> some View {
    HStack(alignment: .center, spacing: 14) {
      UtilityIcon(tool: tool, size: 52, dimmed: state == .disabled)
      VStack(alignment: .leading, spacing: 2) {
        Text(tool.settingsTitle).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Text(tool.settingsMembers.count > 1 ? tool.settingsSummary : state == .available ? tool.summary : storageNote(tool))
          .font(.callout).foregroundStyle(.secondary).lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }
      .layoutPriority(1)
      Spacer(minLength: 12)
      HStack(spacing: 10) {
        if state == .available {
          Button("Get") { installSettings(tool) }.primaryAction().controlSize(.large)
        } else if tool.settingsMembers.count == 1 {
          if tool == .notes && state == .enabled {
            Button("Open Notes") { perform(tool) }.primaryAction().controlSize(.large)
              .help("Opens with your Notes shortcut too")
          }
          if tool == .clipboard && state == .enabled {
            Button("Open Shelf") { perform(tool) }.primaryAction().controlSize(.large)
              .help(GlobalShortcut.clipboard.key.label)
          }
          Toggle(
            "\(tool.rawValue) On",
            isOn: Binding(get: { store.isEnabled(tool) }, set: { store.setEnabled($0, for: tool) })
          )
          .toggleStyle(.switch).labelsHidden().disabled(locked(tool))
          .help(store.isEnabled(tool) ? "Turn off \(tool.rawValue)" : "Turn on \(tool.rawValue)")
          Menu {
            Button(store.isEnabled(tool) ? "Turn Off" : "Turn On") {
              store.setEnabled(!store.isEnabled(tool), for: tool)
            }.disabled(locked(tool))
            Divider()
            Button("Uninstall \(tool.rawValue)…", role: .destructive) { removing = tool }
              .disabled(locked(tool))
          } label: {
            Label("More", systemImage: "ellipsis")
          }
          .menuStyle(.button).menuIndicator(.hidden).labelStyle(.iconOnly)
          .buttonBorderShape(.circle).fixedSize().help("More options")
        }
      }
    }
  }

  private func storageNote(_ tool: SuitePage) -> String {
    switch tool {
    case .clipboard: return tool.summary + " " + history.diskBytes.fileSize + " on this Mac."
    case .notes:
      return tool.summary + " " + Notebook.shared.bytes.fileSize + " on this Mac."
    case .converter: return tool.summary + " Files are exported locally."
    case .glance: return tool.summary + " No frames are saved."
    default: return tool.summary
    }
  }

  private func turnedOff(_ tool: SuitePage) -> some View {
    VStack(spacing: 12) {
      UtilityIcon(tool: tool, size: 64, dimmed: true)
      Text("\(tool.rawValue) is off").font(.title3.weight(.semibold))
      Text(
        tool == .clipboard
          ? "Sweetmac isn’t saving new copies and \(GlobalShortcut.clipboard.key.label) does nothing. Your history is kept."
          : tool == .notes
            ? "Your notes stay on this Mac. Turn on Notes to use your shortcut."
            : tool == .converter
              ? "Turn on Converter to export images, videos and audio."
              : tool == .screenshot
                ? "Turn on Screenshot to capture your screen and use the shortcut."
              : tool == .glance
                ? "Camera monitoring is off."
              : tool == .reminders
                ? "Timers won’t alert you until you turn it on."
              : tool == .float
                ? "Floating pictures are closed. Your settings are kept."
              : tool == .video
                ? "Downloads are stopped. Saved videos stay where they are."
              : tool == .backdrop
                ? "Nothing is softened, and the shake and the shortcuts do nothing. Your settings are kept."
              : tool == .orbit
                ? "The shortcut and the shake do nothing. Your destinations are kept."
              : tool == .appring
                ? "The shortcut and the mouse button do nothing here. Your settings are kept."
              : tool == .windows
                ? "Windows stay where you put them. Your settings are kept."
              : tool == .appkeys
                ? "The key works normally. Your letters are kept."
              : tool == .switches
                ? "Keep Awake is off and nothing is changed."
              : tool == .battery
                ? "Nothing is read and there are no reminders. Your settings and the last day are kept."
              : tool == .calendar
                ? "Your calendar isn’t read and shows nowhere. Your choices are kept."
              : tool == .studio
                ? "Plugins are stopped. Your plugins and layout are kept."
              : tool == .notch
                ? "The notch is just a notch again. Your settings are kept."
              : tool == .cleaning
                ? "Your keyboard works normally. Turn on Clean Keyboard to lock it for wiping."
              : tool == .focus
                ? "The timer is paused and nothing is blocked. Your history is kept."
              : tool == .dockshelf
                ? "The shelves are hidden. Your layout and shelved files are kept."
              : tool == .hyperkey
                ? "Your keyboard works normally. Turn on Hyper Key to use it again."
              : tool == .dictation
                ? "The dictation key does nothing. Your history and dictionary are kept."
              : tool == .autocomplete
                ? "Nothing you type is read. Your settings and excluded apps are kept."
              : tool == .skyhigh
                ? "The shortcut does nothing and no window is read. Your settings are kept."
                : "Mac Care won’t scan or check for updates until you turn it on."
      )
      .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 340)
      Button("Turn On") { store.setEnabled(true, for: tool) }
        .primaryAction().controlSize(.large).padding(.top, 6)
    }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 40)
  }

  private func productPage(_ tool: SuitePage) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        ZStack {
          LinearGradient(
            colors: [tool.gradient[0].opacity(0.22), tool.gradient[1].opacity(0.08)],
            startPoint: .topTrailing, endPoint: .bottomLeading)
          ToolArtwork(tool: tool, spread: true, scanning: false)
        }
        .frame(height: 200)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(
            Color.primary.opacity(0.07)))
        Text(tool.tagline).font(.title3.weight(.semibold))
        featureGrid(tool)
        Label(
          tool == .skyhigh
            ? "Included with Sweetmac. Needs Claude Code, which sends what you ask about to Anthropic."
            : "Included with Sweetmac. Runs entirely on this Mac.", systemImage: "checkmark.seal")
          .font(.callout).foregroundStyle(.secondary)
      }.padding(26)
    }
  }

  private func featureGrid(_ tool: SuitePage) -> some View {
    HStack(alignment: .top, spacing: 12) {
      ForEach(tool.features) { feature in
        VStack(alignment: .leading, spacing: 6) {
          Image(systemName: feature.symbol).font(.system(size: 17, weight: .medium))
            .foregroundStyle(tool.gradient[1]).frame(height: 22)
          Text(feature.title).font(.headline)
          Text(feature.detail).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .surface()
      }
    }
  }

  // MARK: Discover

  /// Feature what's new to this Mac first; otherwise the everyday utility.
  private var featured: SuitePage {
    SuitePage.settingsTools.first { settingsState($0) == .available }
      ?? SuitePage.settingsTools.first { settingsState($0) == .enabled } ?? .clipboard
  }

  private var library: some View {
    let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
    let results = SuitePage.settingsTools.filter {
      query.isEmpty
        || ([$0.settingsTitle, $0.settingsSummary, $0.category, $0.tagline] + $0.settingsMembers.map(\.rawValue)).joined(separator: " ")
          .localizedCaseInsensitiveContains(query)
    }
    return ScrollView {
      VStack(alignment: .leading, spacing: 28) {
        HStack(alignment: .center, spacing: 16) {
          VStack(alignment: .leading, spacing: 2) {
            Text("Discover").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text("Small, focused utilities that live in your menu bar.")
              .font(.title3).foregroundStyle(.secondary)
          }
          Spacer()

        }

        if query.isEmpty {
          FeaturedBanner(
            tool: featured, state: settingsState(featured),
            scanning: featured == .care && care.busy, details: { navigate(featured) },
            perform: { perform(featured) })
        }

        VStack(alignment: .leading, spacing: 12) {
          HStack(alignment: .firstTextBaseline) {
            Text(query.isEmpty ? "All Utilities" : "Results").font(.title3.weight(.semibold))
              .accessibilityAddTraits(.isHeader)
            Text("\(results.count)").font(.callout).foregroundStyle(.tertiary).monospacedDigit()
          }
          if results.isEmpty {
            ContentUnavailableView.search(text: query).frame(maxWidth: .infinity).padding(
              .vertical, 30)
          } else {
            LazyVGrid(
              columns: [GridItem(.adaptive(minimum: 320, maximum: 520), spacing: 16)],
              alignment: .leading, spacing: 16
            ) {
              ForEach(results) { tool in
                UtilityLockup(tool: tool, state: settingsState(tool)) {
                  navigate(tool)
                } perform: {
                  if tool.settingsMembers.count == 1, settingsState(tool) == .enabled {
                    navigate(tool)
                  } else {
                    perform(tool)
                  }
                }
                .contextMenu { if settingsState(tool) != .available { options(tool) } }
              }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: results)
          }
        }
      }
      .padding(.horizontal, 32).padding(.top, 20).padding(.bottom, 32)
      .frame(maxWidth: 980).frame(maxWidth: .infinity)
    }
  }

  // MARK: Settings

  private var general: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 14) {
        UtilityIcon(tool: .general, size: 52)
        VStack(alignment: .leading, spacing: 2) {
          Text("Settings").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
          Text("Appearance, privacy and shortcuts for every utility.")
            .font(.callout).foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 4)
      Form {
        Section {
          Picker("Appearance", selection: $appearance) {
            Text("System").tag("system")
            Text("Light").tag("light")
            Text("Dark").tag("dark")
          }.pickerStyle(.segmented)
          LoginToggle()
        }
        Section {
          LabeledContent("Screen Recording, Accessibility and more") {
            Button("Open Permissions") { navigate(.permissions) }
          }
        } header: {
          Text("Privacy")
        }
        FindSettings()
        HighlightRaycastSettings()
        AppShortcutSettings()
        FinderToolSettings()
        Section("Menu Bar") {
          LabeledContent("Open Sweetmac") { Text("Click the menu bar icon") }
          LabeledContent("Quick actions") { Text("Right-click the menu bar icon") }
          LabeledContent("Clipboard history") {
            Text(GlobalShortcut.clipboard.key.label)
          }
          CalendarToggle(place: .menuBar)
        }
        HiddenIconsSettings()
        Section {
          HStack(spacing: 12) {
            AppIconView(size: 52)
            VStack(alignment: .leading, spacing: 1) {
              Text("Sweetmac").font(.headline)
              Text(
                "Version "
                  + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                    as? String ?? "Development")
              ).foregroundStyle(.secondary)
              Text("Closing this window keeps Sweetmac running in the menu bar.")
                .font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
            Button("Quit Sweetmac") { NSApp.terminate(nil) }
          }.padding(.vertical, 2)
        } header: {
          Text("About")
        }
      }.formStyle(.grouped)
    }.frame(maxWidth: 780)
  }
}

/// Moves keyboard focus into the sidebar's search field when `request` changes (⌘F).
private struct SearchFocus: ViewModifier {
  let request: Int
  @FocusState private var focused: Bool
  func body(content: Content) -> some View {
    if #available(macOS 15, *) {
      content.searchFocused($focused).onChange(of: request) { _, _ in focused = true }
    } else {
      content
    }
  }
}

struct UtilityFeatureToggle: View {
  let tool: SuitePage
  @ObservedObject var store: UtilityStore

  var body: some View {
    Toggle(tool.rawValue, isOn: Binding(
      get: { store.isEnabled(tool) },
      set: { on in
        if on && !store.isInstalled(tool) { store.install(tool) }
        else { store.setEnabled(on, for: tool) }
      }))
      .toggleStyle(.switch)
  }
}

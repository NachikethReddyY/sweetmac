import SwiftUI

enum SuitePage: String, CaseIterable, Identifiable {
  case library = "Discover"
  case clipboard = "Clipboard"
  case care = "Mac Care"
  case converter = "Converter"
  case glance = "Glance"
  case general = "Settings"
  var id: Self { self }
  static var tools: [Self] { allCases.filter { $0 != .library && $0 != .general } }
  var symbol: String {
    switch self {
    case .library: return "square.grid.2x2.fill"
    case .clipboard: return "doc.on.clipboard"
    case .care: return "sparkles"
    case .converter: return "film"
    case .glance: return "faceid"
    case .general: return "gearshape"
    }
  }
  var tint: Color {
    switch self {
    case .library: return .accentColor
    case .clipboard: return .blue
    case .care: return .purple
    case .converter: return .teal
    case .glance: return .indigo
    case .general: return .secondary
    }
  }
  var summary: String {
    switch self {
    case .clipboard: return "Find and reuse copied text, links, images and files."
    case .care: return "Review storage, find duplicates and check app updates."
    case .converter: return "Compress MOV recordings and other videos into MP4."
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
  @StateObject private var converter = ConverterModel()
  @State private var filter = ""
  @State private var searchFocus = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @ObservedObject var store: UtilityStore = .shared
  @State private var removing: SuitePage?

  private var installed: [SuitePage] { SuitePage.tools.filter { store.isInstalled($0) } }

  var body: some View {
    GeometryReader { bounds in
      NavigationSplitView {
        sidebar.navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 260)
      } detail: {
        Group {
          switch navigation.page {
          case .library: library
          case .general: general
          case .clipboard, .care, .glance, .converter:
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

  private func navigate(_ page: SuitePage) {
    navigation.page = page
  }

  private func locked(_ tool: SuitePage) -> Bool {
    (tool == .care && care.busy) || (tool == .converter && converter.busy)
  }

  // MARK: Sidebar

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 0) {
      SearchField(text: $filter, prompt: "Search utilities", focusRequest: searchFocus)
        .padding(.horizontal, 12).padding(.vertical, 12)
        .onChange(of: filter) { _, value in if !value.isEmpty { navigate(.library) } }
        .background {
          if navigation.page != .clipboard || navigation.showPreferences {
            Button("Find") { searchFocus += 1 }.keyboardShortcut("f").opacity(0)
              .accessibilityHidden(true)
          }
        }
      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          SidebarRow(
            title: "Discover", selected: navigation.page == .library,
            action: { navigate(.library) }
          ) {
            UtilityIcon(tool: .library, size: 20)
          } accessory: {
            EmptyView()
          }

          if !installed.isEmpty {
            Text("Installed").font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.secondary).padding(.leading, 8).padding(.top, 16).padding(
                .bottom, 4
              )
              .accessibilityAddTraits(.isHeader)
            ForEach(installed) { tool in
              SidebarRow(
                title: tool.rawValue, selected: navigation.page == tool,
                dimmed: !store.isEnabled(tool), action: { navigate(tool) }
              ) {
                UtilityIcon(tool: tool, size: 20, dimmed: !store.isEnabled(tool))
              } accessory: {
                sidebarStatus(tool)
              }
              .contextMenu { options(tool) }
            }
          }
        }.padding(.horizontal, 10)
          .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: installed)
      }

      SidebarRow(
        title: "Settings", selected: navigation.page == .general, action: { navigate(.general) }
      ) {
        UtilityIcon(tool: .general, size: 20)
      } accessory: {
        EmptyView()
      }
      .padding(10)
    }
    .background(shortcuts)
  }

  /// ⌘1 opens Discover, ⌘2… open installed utilities in sidebar order.
  private var shortcuts: some View {
    let pages = [SuitePage.library] + installed
    return ZStack {
      ForEach(Array(pages.prefix(9).enumerated()), id: \.element) { index, page in
        Button(page.rawValue) { navigate(page) }
          .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
      }
    }.opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
  }

  @ViewBuilder private func sidebarStatus(_ tool: SuitePage) -> some View {
    if !store.isEnabled(tool) {
      Text("Off").font(.caption).foregroundStyle(.tertiary).help("\(tool.rawValue) is turned off")
    } else if tool == .converter && converter.busy {
      ProgressView().controlSize(.mini).accessibilityLabel("Converting video")
    } else if tool == .care && care.busy {
      ProgressView().controlSize(.mini).accessibilityLabel(care.activity)
    } else if tool == .clipboard && history.paused {
      Image(systemName: "pause.fill").font(.caption2).foregroundStyle(.secondary)
        .help("Capture paused").accessibilityLabel("Capture paused")
    }
  }

  // MARK: Management

  @ViewBuilder private func options(_ tool: SuitePage) -> some View {
    if navigation.page != tool {
      Button("Open \(tool.rawValue)") { navigate(tool) }
    }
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

  private func perform(_ tool: SuitePage) {
    switch store.state(for: tool) {
    case .available:
      store.install(tool)
      navigate(tool)
    case .disabled: store.setEnabled(true, for: tool)
    case .enabled:
      if tool == .clipboard {
        NotificationCenter.default.post(name: .openClipboard, object: nil)
      } else {
        navigate(tool)
      }
    }
  }

  // MARK: Utility page

  private func detail(_ tool: SuitePage) -> some View {
    let state = store.state(for: tool)
    return VStack(spacing: 0) {
      HStack(spacing: 20) {
        UtilityIcon(tool: tool, size: 94, dimmed: state == .disabled)
        VStack(alignment: .leading, spacing: 5) {
          Text(tool.rawValue).font(.system(size: 25, weight: .bold)).accessibilityAddTraits(
            .isHeader)
          Text(tool.summary).foregroundStyle(.secondary).fixedSize(
            horizontal: false, vertical: true)
          HStack(spacing: 10) {
            if state == .available {
              Button("Get") { store.install(tool) }.primaryAction()
            } else {
              if tool == .clipboard && state == .enabled {
                Button("Open Shelf") { perform(tool) }.primaryAction().help("⇧⌘V")
              }
              Button("Uninstall…") { removing = tool }.secondaryAction().disabled(locked(tool))
              Text(
                tool == .clipboard
                  ? history.diskBytes.fileSize + " saved"
                  : tool == .converter
                    ? "Local export" : tool == .glance ? "No saved frames" : "No saved reports"
              )
              .foregroundStyle(.secondary).font(.callout)
            }
          }.padding(.top, 6)
        }
        Spacer(minLength: 0)
        if state != .available {
          Toggle(
            "Enabled",
            isOn: Binding(get: { store.isEnabled(tool) }, set: { store.setEnabled($0, for: tool) })
          )
          .toggleStyle(.switch).disabled(locked(tool)).fixedSize()
        }
      }
      .padding(.horizontal, 28).padding(.vertical, 20)
      .frame(maxWidth: 880)
      Divider()
      GeometryReader { space in
        Group {
          switch state {
          case .available: productPage(tool)
          case .disabled: turnedOff(tool)
          case .enabled:
            switch tool {
            case .clipboard:
              ClipboardPage(history: history, preferences: $navigation.showPreferences)
            case .converter: ConverterView(model: converter)
            case .glance: GlanceSettings()
            case .care: CareView(model: care)
            default: EmptyView()
            }
          }
        }.frame(width: min(space.size.width, 880), height: space.size.height, alignment: .top)
      }.frame(maxWidth: 880)
    }
  }

  private func turnedOff(_ tool: SuitePage) -> some View {
    VStack(spacing: 12) {
      UtilityIcon(tool: tool, size: 64, dimmed: true)
      Text("\(tool.rawValue) is off").font(.title3.weight(.semibold))
      Text(
        tool == .clipboard
          ? "Sweetmac isn’t saving new copies and ⇧⌘V does nothing. Your history is kept."
          : tool == .converter
            ? "Turn on Converter to export videos as MP4."
            : tool == .glance
              ? "Camera monitoring is off."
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
        Label("Included with Sweetmac. Runs entirely on this Mac.", systemImage: "checkmark.seal")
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
    SuitePage.tools.first { !store.isInstalled($0) }
      ?? SuitePage.tools.first { store.isEnabled($0) } ?? .clipboard
  }

  private var library: some View {
    let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
    let results = SuitePage.tools.filter {
      query.isEmpty
        || [$0.rawValue, $0.summary, $0.category, $0.tagline].joined(separator: " ")
          .localizedCaseInsensitiveContains(query)
    }
    return ScrollView {
      VStack(alignment: .leading, spacing: 26) {
        HStack(alignment: .center, spacing: 16) {
          VStack(alignment: .leading, spacing: 2) {
            Text("Discover").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text("Small, focused utilities that live in your menu bar.")
              .foregroundStyle(.secondary)
          }
          Spacer()

        }

        if query.isEmpty {
          FeaturedBanner(
            tool: featured, state: store.state(for: featured),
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
              columns: [GridItem(.adaptive(minimum: 300, maximum: 520), spacing: 14)],
              alignment: .leading, spacing: 14
            ) {
              ForEach(results) { tool in
                UtilityLockup(tool: tool, state: store.state(for: tool)) {
                  navigate(tool)
                } perform: {
                  switch store.state(for: tool) {
                  case .available:
                    store.install(tool)
                    navigate(tool)
                  case .disabled: store.setEnabled(true, for: tool)
                  case .enabled: navigate(tool)
                  }
                }
                .contextMenu { if store.isInstalled(tool) { options(tool) } }
              }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: results)
          }
        }
      }
      .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 28)
      .frame(maxWidth: 980).frame(maxWidth: .infinity)
    }
  }

  // MARK: Settings

  private var general: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Settings").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
        .padding(.leading, 28).padding(.top, 22)
      Form {
        Section {
          Picker("Appearance", selection: $appearance) {
            Text("System").tag("system")
            Text("Light").tag("light")
            Text("Dark").tag("dark")
          }.pickerStyle(.segmented)
        }
        Section {
          LabeledContent("Full Disk Access") { DiskAccessLink() }
          Text(
            "Optional for Mac Care. Grant access to Sweetmac in System Settings, then reopen it to include protected folders in a startup disk scan. The permission applies to the whole app."
          ).font(.callout).foregroundStyle(.secondary)
        } header: {
          Text("Privacy")
        }
        Section("Menu Bar") {
          LabeledContent("Open Sweetmac") { Text("Click the menu bar icon") }
          LabeledContent("Quick actions") { Text("Right-click the menu bar icon") }
          LabeledContent("Clipboard history") {
            Text("⇧⌘V").accessibilityLabel("Shift Command V")
          }
        }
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

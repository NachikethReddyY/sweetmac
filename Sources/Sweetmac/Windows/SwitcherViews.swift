import SwiftUI

struct SwitcherView: View {
  @ObservedObject var switcher: Switcher
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let padding: CGFloat = 12
  /// Kept clear above and below for the search and the keys, so neither moves the windows.
  static let margin: CGFloat = 56

  var body: some View {
    let shown = switcher.shown
    let layout = switcher.layout
    Group {
      if layout.scrolls {
        ScrollViewReader { scroll in
          ScrollView { cards(shown, layout) }
            .onChange(of: switcher.index) { _, index in
              if shown.indices.contains(index) { scroll.scrollTo(shown[index].id) }
            }
            .onAppear { if shown.indices.contains(switcher.index) { scroll.scrollTo(shown[switcher.index].id) } }
        }
      } else {
        cards(shown, layout)
      }
    }
    .frame(width: layout.visible.width, height: layout.visible.height)
    .overlay { if shown.isEmpty && switcher.query != nil { nothing } }
    .padding(Self.padding)
    .windowGlass(RoundedRectangle(cornerRadius: 14 + Self.padding, style: .continuous))
    .overlay(alignment: .top) {
      if let query = switcher.query { search(query, count: shown.count).offset(y: -46) }
    }
    .overlay(alignment: .bottom) {
      if switcher.hinting && switcher.query == nil { hints.offset(y: 40).transition(.opacity) }
    }
    .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: switcher.closed)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: switcher.hinting)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // The panel never takes the keyboard, so draw it as the thing in use.
    .environment(\.controlActiveState, .key)
  }

  private func cards(_ shown: [Switcher.Entry], _ layout: SwitcherLayout) -> some View {
    PlacedCards(frames: layout.frames, size: layout.size) {
      ForEach(Array(zip(shown.indices, shown)), id: \.1.id) { at, entry in
        WindowCard(info: switcher.info(entry, at: at)) { switcher.press($0, on: entry) }
          .equatable()
          .onTapGesture { switcher.choose(entry) }
          .onContinuousHover { phase in
            if case .active = phase { switcher.hover(entry) } else { switcher.leave(entry) }
          }
          .accessibilityAction { switcher.choose(entry) }
      }
    }
  }

  private var nothing: some View {
    VStack(spacing: 6) {
      Image(systemName: "magnifyingglass").font(.system(size: 24, weight: .light))
      Text("No matching windows").font(.system(size: 13))
    }.foregroundStyle(.secondary)
  }

  private func search(_ query: String, count: Int) -> some View {
    HStack(spacing: 7) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      Text(query.isEmpty ? "Search windows" : query).foregroundStyle(query.isEmpty ? .secondary : .primary)
        .lineLimit(1).truncationMode(.head)
      Spacer(minLength: 0)
      if !query.isEmpty { Text("\(count)").monospacedDigit().foregroundStyle(.secondary) }
    }
    .font(.system(size: 14))
    .padding(.horizontal, 13).frame(width: 260, height: 36)
    .windowGlass(Capsule())
    .accessibilityElement(children: .ignore).accessibilityLabel("Search, \(query), \(count) windows")
  }

  private var hints: some View {
    HStack(spacing: 14) {
      ForEach(Self.keys, id: \.0) { key, does in
        HStack(spacing: 5) {
          Text(key).font(.system(size: 11, weight: .semibold)).frame(minWidth: 18, minHeight: 17)
            .background(.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
          Text(does).font(.system(size: 12))
        }
      }
    }
    .fixedSize()
    .padding(.horizontal, 13).frame(height: 32)
    .windowGlass(Capsule())
    .accessibilityHidden(true)
  }

  private static let keys = [
    ("W", "Close"), ("M", "Minimise"), ("F", "Full screen"), ("H", "Hide"), ("Q", "Quit"), ("/", "Search"),
  ]
}

struct SwitcherSettings: View {
  @ObservedObject var switcher = Switcher.shared

  var body: some View {
    Section {
      Toggle("Switch windows with ⌥Tab", isOn: $switcher.on)
      Group {
        Toggle("Take over ⌘Tab too", isOn: $switcher.commandTab)
        Picker("Show windows as", selection: $switcher.style) {
          ForEach(SwitcherStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        if switcher.style != .list {
          Picker("Size", selection: $switcher.size) {
            ForEach(SwitcherSize.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.segmented)
          Toggle(isOn: $switcher.titles) {
            Text("Show every title")
            Text("When off, only the highlighted window has one.")
          }
        }
        Picker("Show windows from", selection: $switcher.scope) {
          ForEach(SwitcherScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        Toggle("Include minimised windows", isOn: $switcher.minimized)
        Toggle("Include hidden apps", isOn: $switcher.hidden)
      }.disabled(!switcher.on)
    } header: {
      Text("Window Switcher")
    } footer: {
      Text(
        "Hold ⌥ and press Tab, then let go on the window you want. ⌥` shows only the front app’s windows. While it’s open: W closes, M minimises, F fills the screen, H hides, Q quits and / searches. Any other letter starts a search with it. Many windows are drawn smaller so they all fit."
      )
    }
  }
}

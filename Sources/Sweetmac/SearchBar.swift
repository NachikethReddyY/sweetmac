import SwiftUI

struct SearchBar: View {
  @ObservedObject var history: History
  @Binding var active: Bool
  @FocusState private var focused: Bool
  @State private var highlight: Int?
  @State private var kind: String?
  @State private var input = ""
  init(history: History, active: Binding<Bool>) {
    self.history = history
    _active = active
    _input = State(initialValue: history.query)
  }
  private let kinds = ["Link", "Image", "Text", "File"]
  private let symbols = ["Link": "link", "Image": "photo", "Text": "text.alignleft", "File": "doc"]

  private var options: [String] {
    guard focused, !input.isEmpty || kind != nil else { return [] }
    let needle = input.lowercased().replacingOccurrences(of: "from ", with: "")
    let apps = history.sources.filter { app in
      (needle.isEmpty || app.localizedCaseInsensitiveContains(needle))
        && history.clips.contains { $0.source == app && $0.label.hasPrefix(kind ?? "") }
    }
    let types = kind == nil ? kinds.filter { $0.lowercased().hasPrefix(needle) } : []
    return Array((types + apps).prefix(5))
  }

  var body: some View {
    HStack(spacing: 6) {
      Button {
        active = true
        focused = true
      } label: {
        Image(systemName: "magnifyingglass").font(.system(size: 15)).frame(width: 20, height: 20)
      }.help("Search (⌘F)").accessibilityLabel("Search clipboard")
      if active || !history.query.isEmpty {
        if let kind {
          Button {
            self.kind = nil
            update()
          } label: {
            Label(kind, systemImage: symbols[kind] ?? "line.3.horizontal.decrease")
              .padding(.horizontal, 7).padding(.vertical, 3).background(
                .primary.opacity(0.1), in: Capsule())
          }.help("Remove type filter")
        }
        TextField("Search clips or apps", text: $input)
          .focused($focused).textFieldStyle(.plain)
          .onChange(of: input) { _, _ in update() }
          .onKeyPress(.downArrow) { step(1) }
          .onKeyPress(.upArrow) { step(-1) }
          .onKeyPress(.tab) {
            guard !options.isEmpty else { return .ignored }
            choose(options[min(highlight ?? 0, options.count - 1)])
            return .handled
          }
        if !input.isEmpty || kind != nil {
          Button {
            reset()
            focused = true
          } label: {
            Image(systemName: "xmark.circle.fill")
          }
          .accessibilityLabel("Clear search")
        }
        Menu {
          ForEach(kinds, id: \.self) { value in Button(value) { choose(value) } }
        } label: {
          Image(systemName: "line.3.horizontal.decrease")
        }
        .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().help("Filter by type")
      }
    }
    .padding(.horizontal, 8).frame(width: active || !history.query.isEmpty ? 418 : 36, height: 34)
    .background(.primary.opacity(active ? 0.08 : 0), in: Capsule())
    .overlay(Capsule().strokeBorder(Color.accentColor, lineWidth: focused ? 2 : 0))
    .contentShape(Capsule())
    .onTapGesture {
      active = true
      focused = true
    }
    .overlay(alignment: .topLeading) {
      if !options.isEmpty {
        VStack(spacing: 1) {
          ForEach(Array(options.enumerated()), id: \.element) { i, item in
            Button {
              choose(item)
            } label: {
              HStack {
                if let icon = history.clips.first(where: { $0.source == item })?.icon {
                  Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                } else {
                  Image(systemName: symbols[item] ?? "app").frame(width: 20)
                }
                Text(item)
                Spacer()
              }.padding(5).contentShape(Rectangle())
            }
            .foregroundStyle(highlight == i ? Color.white : .primary)
            .background(
              highlight == i ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6)
            )
            .onHover { if $0 { highlight = i } }
          }
        }.padding(5).frame(width: 210).background(
          .thickMaterial, in: RoundedRectangle(cornerRadius: 11)
        )
        .shadow(color: .black.opacity(0.16), radius: 12, y: 6).offset(x: 32, y: 36)
        .transition(.opacity)
      }
    }
    .onChange(of: active) { _, value in
      if value {
        focused = true
      } else {
        reset()
        focused = false
      }
    }
    .onChange(of: focused) { _, value in
      history.searchFocused = value
      if !value && input.isEmpty && kind == nil { active = false }
    }
    .onReceive(NotificationCenter.default.publisher(for: .searchShelf)) { _ in
      active = true
      focused = true
    }
    .onReceive(NotificationCenter.default.publisher(for: .dismissSearch)) { _ in active = false }
    .onReceive(NotificationCenter.default.publisher(for: .acceptSearch)) { _ in
      if let highlight, options.indices.contains(highlight) {
        choose(options[highlight])
      } else if kind == nil, let exact = kinds.first(where: { $0.caseInsensitiveCompare(input) == .orderedSame }) {
        choose(exact)
      } else {
        update()
      }
      focused = false
      history.selected = history.visible.first?.id
    }
    .onChange(of: options) { _, _ in highlight = nil }
  }

  private func step(_ direction: Int) -> KeyPress.Result {
    guard !options.isEmpty else { return .ignored }
    highlight =
      ((highlight ?? (direction == 1 ? -1 : 0)) + direction + options.count) % options.count
    return .handled
  }

  private func choose(_ item: String) {
    if kinds.contains(item) {
      kind = item
      input = ""
      focused = true
    } else {
      input = "from " + item
      focused = false
    }
    update()
  }

  private func update() {
    highlight = nil
    history.query = [kind, input].compactMap { $0 }.joined(separator: " ").trimmingCharacters(
      in: .whitespaces)
  }

  private func reset() {
    input = ""
    kind = nil
    update()
  }
}

extension Notification.Name {
  static let dismissSearch = Notification.Name("DismissSearch")
  static let acceptSearch = Notification.Name("AcceptSearch")
}

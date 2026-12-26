import SwiftUI

/// The open notch in miniature, to arrange by dragging, with its size and glass below.
struct NotchLayoutEditor: View {
  @ObservedObject private var controller = NotchController.shared

  private var layout: NotchLayout { controller.arrangement }
  private var shownPages: [NotchTab] { layout.orderedPages.filter { !layout.hiddenPages.contains($0.rawValue) } }

  var body: some View {
    ScrollView {
      VStack(spacing: 14) {
        preview
        Text("Click + to add. Drag to move things around. Click × to remove.")
          .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        options
        Button("Reset Layout") { controller.arrangement = NotchLayout() }
          .disabled(layout == NotchLayout()).frame(maxWidth: .infinity, alignment: .trailing)
      }.padding(.horizontal, 20).padding(.bottom, 20)
    }
    .animation(.snappy, value: layout)
  }

  private var preview: some View {
    VStack(spacing: 10) {
      HStack(alignment: .top, spacing: 10) {
        side(left: true)
        island
        side(left: false)
      }
      HStack(spacing: 8) {
        ForEach(shownPages, id: \.self) { page in pageButton(page) }
        let hidden = layout.orderedPages.filter { layout.hiddenPages.contains($0.rawValue) }
        if !hidden.isEmpty {
          add("Add a page") {
            ForEach(hidden, id: \.self) { page in
              Button(page.rawValue, systemImage: page.symbol) { controller.arrangement.hiddenPages.remove(page.rawValue) }
            }
          }
        }
      }
    }
    .padding(.vertical, 22).frame(maxWidth: .infinity)
    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }

  private var island: some View {
    let hidden = layout.orderedWidgets.filter { !layout.shows($0) }
    return HStack(spacing: 6) {
      ForEach(layout.shownWidgets, id: \.self) { widget in block(widget) }
      if !hidden.isEmpty {
        add("Add a block") {
          ForEach(hidden, id: \.self) { widget in
            Button(widget.rawValue, systemImage: widget.symbol) {
              controller.arrangement.show(widget, true)
            }
          }
        }
      }
    }
    .padding(.horizontal, 26).padding(.top, 30).padding(.bottom, 14)
    .frame(width: 400 * layout.scale, height: 128 * layout.scale)
    .background(.black, in: NotchShape(radius: 24, flare: 12))
  }

  private func block(_ widget: NookWidget) -> some View {
    VStack(spacing: 6) {
      Image(systemName: widget.symbol).font(.title3)
      Text(widget.rawValue).font(.caption2.weight(.semibold)).lineLimit(1)
    }
    .foregroundStyle(.white)
    .frame(maxWidth: widget.width / 2, maxHeight: .infinity)
    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(alignment: .topTrailing) {
      remove("Remove \(widget.rawValue)") { controller.arrangement.show(widget, false) }
    }
    .draggable(widget.rawValue)
    .dropDestination(for: String.self) { items, _ in
      var list = layout.orderedWidgets.map(\.rawValue)
      guard let item = items.first, list.contains(item) else { return false }
      NotchLayout.move(item, onto: widget.rawValue, in: &list)
      controller.arrangement.widgets = list
      return true
    }
  }

  private func round(_ symbol: String) -> some View {
    Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
      .frame(width: 36, height: 36).background(.black, in: Circle()).contentShape(Circle())
  }

  private func pageButton(_ page: NotchTab) -> some View {
    round(page.symbol)
      .overlay(alignment: .topTrailing) {
        // One page has to stay, or there would be nothing to open.
        if shownPages.count > 1 {
          remove("Remove the \(page.rawValue) page") { controller.arrangement.hiddenPages.insert(page.rawValue) }
        }
      }
      .help(page.rawValue)
      .draggable(page.rawValue)
      .dropDestination(for: String.self) { items, _ in
        var list = layout.orderedPages.map(\.rawValue)
        guard let item = items.first, list.contains(item) else { return false }
        NotchLayout.move(item, onto: page.rawValue, in: &list)
        controller.arrangement.pages = list
        return true
      }
  }

  private func side(left: Bool) -> some View {
    let actions = left ? layout.leftActions : layout.rightActions
    let unused = NotchAction.allCases.filter { !layout.leftActions.contains($0) && !layout.rightActions.contains($0) }
    return VStack(spacing: 8) {
      ForEach(actions, id: \.self) { action in
        round(action.symbol)
          .overlay(alignment: .topTrailing) {
            remove("Remove \(action.rawValue)") {
              controller.arrangement.left.removeAll { $0 == action.rawValue }
              controller.arrangement.right.removeAll { $0 == action.rawValue }
            }
          }
          // Its utility is off, so the notch leaves it out.
          .opacity(action.tool.map { UtilityStore.shared.isEnabled($0) } ?? true ? 1 : 0.4)
          .help(action.rawValue)
          .draggable(action.rawValue)
          .dropDestination(for: String.self) { items, _ in drop(items, left: left, before: action.rawValue) }
      }
      if actions.count < NotchLayout.perSide && !unused.isEmpty {
        add("Add a button") {
          ForEach(unused, id: \.self) { action in
            Button(action.rawValue, systemImage: action.symbol) {
              controller.arrangement.place(action.rawValue, onLeft: left)
            }
          }
        }
        .dropDestination(for: String.self) { items, _ in drop(items, left: left, before: nil) }
      }
    }.frame(width: 40).padding(.top, 8)
  }

  private func drop(_ items: [String], left: Bool, before target: String?) -> Bool {
    guard let item = items.first, NotchAction(rawValue: item) != nil else { return false }
    controller.arrangement.place(item, onLeft: left, before: target)
    return true
  }

  private func add<Items: View>(_ title: String, @ViewBuilder items: () -> Items) -> some View {
    Menu(content: items) {
      Image(systemName: "plus").font(.system(size: 15, weight: .medium)).foregroundStyle(Color.accentColor)
        .frame(width: 36, height: 36)
        .overlay(Circle().strokeBorder(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
        .contentShape(Circle())
    }
    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize().help(title).accessibilityLabel(title)
  }

  private func remove(_ title: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: "xmark").font(.system(size: 7, weight: .black)).foregroundStyle(.white)
        .frame(width: 14, height: 14).background(Color.gray, in: Circle())
    }.buttonStyle(.plain).offset(x: 4, y: -4).help(title).accessibilityLabel(title)
  }

  private var options: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Size").font(.headline)
      HStack(spacing: 10) {
        ForEach(NotchScale.allCases, id: \.self) { size in
          let chosen = layout.size == size.rawValue
          Button { controller.arrangement.size = size.rawValue } label: {
            VStack(spacing: 6) {
              Image(systemName: size.symbol).font(.title3)
              Text(size.rawValue).font(.callout.weight(.medium))
            }
            .foregroundStyle(chosen ? Color.accentColor : .primary)
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(
              chosen ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.045),
              in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(chosen ? 0.6 : 0)))
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
        }
      }
      choice(
        "Liquid Glass background", "When open, the notch shows what is behind it through glass.", "drop",
        $controller.arrangement.glass)
      choice(
        "Glass instead of black", "When closed, the sides of the notch are glass rather than solid black.",
        "square.on.square", $controller.arrangement.glassClosed)
    }
    .padding(14)
    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  private func choice(_ title: String, _ detail: String, _ symbol: String, _ on: Binding<Bool>) -> some View {
    HStack(spacing: 12) {
      Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 28, height: 28)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
      VStack(alignment: .leading, spacing: 1) {
        Text(title)
        Text(detail).font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      Toggle(title, isOn: on).toggleStyle(.switch).labelsHidden()
    }
  }
}

/// The Nook's blocks: a switch for each, their order and width, and the pages.
struct NotchWidgets: View {
  @ObservedObject private var controller = NotchController.shared
  @State private var selected = NookWidget.player
  @State private var available: [String] = []

  private var layout: NotchLayout { controller.arrangement }

  var body: some View {
    HStack(alignment: .top, spacing: 14) {
      ScrollView { list }.frame(width: 210)
      ScrollView {
        VStack(spacing: 16) {
          strip
          detail
          pages
        }
      }
    }.padding(.horizontal, 20).padding(.bottom, 12)
      .animation(.snappy, value: layout)
  }

  private var list: some View {
    VStack(spacing: 2) {
      ForEach(layout.orderedWidgets, id: \.self) { widget in
        let room = layout.shows(widget) || layout.fits(widget)
        HStack(spacing: 10) {
          Image(systemName: widget.symbol).foregroundStyle(.white).frame(width: 28, height: 28)
            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
          VStack(alignment: .leading, spacing: 0) {
            Text(widget.rawValue).font(.body.weight(.medium))
            Text(room ? "\(Int(layout.width(widget))) pt" : "No room").font(.caption).foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
          Toggle(
            widget.rawValue,
            isOn: Binding(
              get: { layout.shows(widget) },
              set: {
                controller.arrangement.show(widget, $0)
                selected = widget
              })
          ).toggleStyle(.switch).controlSize(.mini).labelsHidden().disabled(!room)
        }
        .padding(8)
        .background(
          selected == widget ? Color.accentColor.opacity(0.16) : .clear,
          in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { selected = widget }
      }
    }
    .padding(6).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }

  /// The page as it will be, to drag about or step along with the arrows.
  private var strip: some View {
    HStack(spacing: 6) {
      ForEach(layout.shownWidgets, id: \.self) { widget in
        VStack(spacing: 4) {
          Image(systemName: widget.symbol)
          Text(widget.rawValue).font(.caption2.weight(.semibold)).lineLimit(1)
          if selected == widget {
            HStack(spacing: 10) {
              step(widget, -1, "arrow.left")
              step(widget, 1, "arrow.right")
            }
          }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: layout.width(widget), minHeight: 72)
        .background(.white.opacity(selected == widget ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture { selected = widget }
        .draggable(widget.rawValue)
        .dropDestination(for: String.self) { items, _ in
          var order = layout.orderedWidgets.map(\.rawValue)
          guard let item = items.first, order.contains(item) else { return false }
          NotchLayout.move(item, onto: widget.rawValue, in: &order)
          controller.arrangement.widgets = order
          return true
        }
      }
      if layout.shownWidgets.isEmpty { Text("Nothing on this page").foregroundStyle(.white.opacity(0.6)) }
    }
    .padding(8).frame(maxWidth: .infinity, minHeight: 88)
    .background(.black, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }

  private func step(_ widget: NookWidget, _ by: Int, _ symbol: String) -> some View {
    let shown = layout.shownWidgets
    let next = shown.firstIndex(of: widget).map { $0 + by }
    let target = next.flatMap { shown.indices.contains($0) ? shown[$0] : nil }
    return Button {
      guard let target else { return }
      var order = layout.orderedWidgets.map(\.rawValue)
      NotchLayout.move(widget.rawValue, onto: target.rawValue, in: &order)
      controller.arrangement.widgets = order
    } label: {
      Image(systemName: symbol).font(.system(size: 10, weight: .bold)).frame(width: 18, height: 16)
    }
    .buttonStyle(.plain).disabled(target == nil).opacity(target == nil ? 0.3 : 1)
    .accessibilityLabel(by < 0 ? "Move left" : "Move right")
  }

  private var detail: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(selected.rawValue).font(.headline)
      HStack {
        Text("Width")
        Slider(
          value: Binding(
            get: { Double(layout.width(selected)) },
            set: { controller.arrangement.widths[selected.rawValue] = $0.rounded() }),
          in: Double(NotchLayout.range(selected).lowerBound)...Double(NotchLayout.range(selected).upperBound))
        Text("\(Int(layout.width(selected))) pt").monospacedDigit().foregroundStyle(.secondary).frame(width: 52)
      }
      switch selected {
      case .calendar:
        CalendarToggle(place: .notch)
      case .mirror:
        Text("The camera is off until you click the block, and stops when the notch closes.")
          .font(.caption).foregroundStyle(.secondary)
      case .shortcuts:
        Text("Pick up to four from the Shortcuts app.").font(.caption).foregroundStyle(.secondary)
        ForEach(available, id: \.self) { name in
          Toggle(
            name,
            isOn: Binding(
              get: { layout.shortcuts.contains(name) },
              set: { on in
                controller.arrangement.shortcuts.removeAll { $0 == name }
                if on { controller.arrangement.shortcuts.append(name) }
              })
          ).disabled(!layout.shortcuts.contains(name) && layout.shortcuts.count >= 4)
        }
        if available.isEmpty { Text("No shortcuts found.").font(.caption) }
      default: EmptyView()
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .task(id: selected) { if selected == .shortcuts { available = await MacShortcuts.list() } }
  }

  private func move(_ page: NotchTab, by step: Int) {
    var order = layout.orderedPages.map(\.rawValue)
    guard let at = order.firstIndex(of: page.rawValue), order.indices.contains(at + step) else { return }
    order.swapAt(at, at + step)
    controller.arrangement.pages = order
  }

  private var pages: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Pages").font(.headline)
      Text("Drag to reorder.").font(.caption).foregroundStyle(.secondary)
      ForEach(layout.orderedPages, id: \.self) { page in
        let on = !layout.hiddenPages.contains(page.rawValue)
        HStack {
          Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
          Label(page.rawValue, systemImage: page.symbol)
          if page == .plugins {
            Text("Once a plugin is on in Studio").font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Toggle(
            page.rawValue,
            isOn: Binding(
              get: { on },
              set: { show in
                if show {
                  controller.arrangement.hiddenPages.remove(page.rawValue)
                } else {
                  controller.arrangement.hiddenPages.insert(page.rawValue)
                }
              })
          ).toggleStyle(.switch).controlSize(.mini).labelsHidden()
            // One page has to stay.
            .disabled(on && layout.hiddenPages.count >= NotchTab.allCases.count - 1)
        }
        .contentShape(Rectangle())
        .draggable(page.rawValue)
        .dropDestination(for: String.self) { items, _ in
          var order = layout.orderedPages.map(\.rawValue)
          guard let item = items.first, order.contains(item) else { return false }
          NotchLayout.move(item, onto: page.rawValue, in: &order)
          controller.arrangement.pages = order
          return true
        }
        .accessibilityAction(named: "Move up") { move(page, by: -1) }
        .accessibilityAction(named: "Move down") { move(page, by: 1) }
      }
    }
    .padding(14).background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }
}

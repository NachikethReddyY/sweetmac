import SwiftUI

enum ShotCardAction: String, CaseIterable, Identifiable {
  case copy, save, edit, pin, share, text, finder, trash, close, none
  var id: Self { self }
  var title: String {
    switch self {
    case .copy: "Copy"
    case .save: "Save"
    case .edit: "Edit"
    case .pin: "Pin"
    case .share: "Share"
    case .text: "Copy Text"
    case .finder: "Show in Finder"
    case .trash: "Move to Trash"
    case .close: "Close"
    case .none: "Empty"
    }
  }
  /// Fits a pill in the middle of the card.
  var shortTitle: String {
    switch self {
    case .finder: "Finder"
    case .trash: "Trash"
    default: title
    }
  }
  var symbol: String {
    switch self {
    case .copy: "doc.on.doc.fill"
    case .save: "arrow.down.to.line"
    case .edit: "pencil"
    case .pin: "pin.fill"
    case .share: "square.and.arrow.up"
    case .text: "text.viewfinder"
    case .finder: "folder.fill"
    case .trash: "trash.fill"
    case .close: "xmark"
    case .none: "plus"
    }
  }
}

/// Which action sits in each place on the floating preview.
struct ShotCardLayout: RawRepresentable, Equatable {
  enum Slot: Int, CaseIterable, Identifiable {
    case topLeft, topRight, bottomLeft, bottomRight, first, second
    var id: Self { self }
    var isPill: Bool { self == .first || self == .second }
    var name: String {
      switch self {
      case .topLeft: "Top left"
      case .topRight: "Top right"
      case .bottomLeft: "Bottom left"
      case .bottomRight: "Bottom right"
      case .first: "First center"
      case .second: "Second center"
      }
    }
    var alignment: Alignment {
      switch self {
      case .topLeft: .topLeading
      case .topRight: .topTrailing
      case .bottomLeft: .bottomLeading
      case .bottomRight: .bottomTrailing
      case .first, .second: .center
      }
    }
  }

  static let standard = ShotCardLayout(actions: [.pin, .close, .edit, .share, .copy, .save])
  private var actions: [ShotCardAction]
  private init(actions: [ShotCardAction]) { self.actions = actions }

  init?(rawValue: String) {
    let actions = rawValue.split(separator: ",").compactMap { ShotCardAction(rawValue: String($0)) }
    guard actions.count == Slot.allCases.count else { return nil }
    self.actions = actions
  }
  var rawValue: String { actions.map(\.rawValue).joined(separator: ",") }

  /// Choosing an action that is already on the card swaps the two places.
  subscript(slot: Slot) -> ShotCardAction {
    get { actions[slot.rawValue] }
    set {
      if newValue != .none, let other = actions.firstIndex(of: newValue) {
        actions[other] = actions[slot.rawValue]
      }
      actions[slot.rawValue] = newValue
    }
  }
}

/// Fixed colors, because system buttons turn gray in a panel that never becomes key.
struct ShotCardButtonStyle: ButtonStyle {
  let pill: Bool
  var empty = false
  func makeBody(configuration: Configuration) -> some View {
    Face(configuration: configuration, pill: pill, empty: empty)
  }

  private struct Face: View {
    let configuration: Configuration
    let pill: Bool
    let empty: Bool
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
      configuration.label
        .font(.system(size: pill ? 13 : 12, weight: pill ? .medium : .semibold))
        .foregroundStyle(empty ? Color.white : .black.opacity(0.85))
        .padding(.horizontal, pill ? 15 : 0)
        .frame(minWidth: pill ? 72 : 28, minHeight: 28, maxHeight: 28)
        .background(.white.opacity(empty ? 0.15 : hover ? 1 : 0.86), in: Capsule())
        .overlay {
          if empty {
            Capsule().strokeBorder(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3]))
          }
        }
        .shadow(color: .black.opacity(empty ? 0 : 0.16), radius: 3, y: 1)
        .contentShape(Capsule())
        .scaleEffect(configuration.isPressed && !reduce ? 0.94 : 1)
        .animation(reduce ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
        .onHover { hover = $0 }
    }
  }
}

/// Places a control for every slot. The live card and the settings preview share it.
struct ShotCardSlots<Control: View>: View {
  @ViewBuilder let control: (ShotCardLayout.Slot) -> Control
  var body: some View {
    ZStack {
      VStack(spacing: 8) {
        control(.first)
        control(.second)
      }
      ForEach(ShotCardLayout.Slot.allCases.filter { !$0.isPill }) { slot in
        control(slot).padding(10)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: slot.alignment)
      }
    }
  }
}

struct ShotCardLabel: View {
  let action: ShotCardAction
  let pill: Bool
  var body: some View {
    if pill { Text(action.shortTitle) } else { Image(systemName: action.symbol) }
  }
}

/// A sample card whose buttons are menus.
struct ShotCardEditor: View {
  @AppStorage("shotCard") private var layout = ShotCardLayout.standard
  var body: some View {
    VStack(spacing: 10) {
      ShotCardSlots { slot in
        Menu {
          Picker(slot.name, selection: Binding(get: { layout[slot] }, set: { layout[slot] = $0 })) {
            ForEach(ShotCardAction.allCases) { action in
              Label(action.title, systemImage: action == .none ? "circle.dashed" : action.symbol)
                .tag(action)
            }
          }.pickerStyle(.inline).labelsHidden()
        } label: {
          ShotCardLabel(action: layout[slot], pill: slot.isPill)
        }.menuStyle(.button).menuIndicator(.hidden)
          .buttonStyle(ShotCardButtonStyle(pill: slot.isPill, empty: layout[slot] == .none))
          .fixedSize().help(slot.name + ": " + layout[slot].title)
          .accessibilityLabel(slot.name + " button").accessibilityValue(layout[slot].title)
      }.frame(width: 264, height: 165)
        .background(
          LinearGradient(
            colors: [Color(red: 0.56, green: 0.45, blue: 0.52), Color(red: 0.24, green: 0.25, blue: 0.4)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
        ).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      HStack {
        Text("Click a button to change it.").foregroundStyle(.secondary)
        Button("Reset") { layout = .standard }.disabled(layout == .standard)
      }.font(.callout)
    }.frame(maxWidth: .infinity).padding(.vertical, 6)
  }
}

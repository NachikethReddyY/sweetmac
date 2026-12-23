import AppKit
import SwiftUI

// MARK: - Catalog metadata

struct UtilityFeature: Identifiable {
  let symbol: String
  let title: String
  let detail: String
  var id: String { title }
}

extension SuitePage {
  var category: String {
    switch self {
    case .clipboard: return "Productivity"
    case .screenshot: return "Productivity"
    case .notes: return "Calculator"
    case .converter: return "Images & Video"
    case .glance: return "Privacy"
    case .hyperkey: return "Keyboard"
    case .reminders: return "Productivity"
    case .care: return "Maintenance"
    case .dockshelf: return "Productivity"
    default: return ""
    }
  }

  /// One-line pitch used in the featured banner and product pages.
  var tagline: String {
    switch self {
    case .clipboard: return "Everything you copy, one shortcut away."
    case .screenshot: return "Capture a detail. Point out what matters."
    case .notes: return "Do the math right where you write."
    case .converter: return "Drop a photo or video. Choose a format."
    case .glance: return "Hide your clipboard when you step away."
    case .hyperkey: return "One extra key for all your shortcuts."
    case .reminders: return "A short reminder in a few seconds."
    case .dockshelf: return "Make the space beside your Dock useful."
    case .care: return "A calm checkup for storage, duplicates and updates."
    default: return ""
    }
  }

  var features: [UtilityFeature] {
    switch self {
    case .clipboard:
      return [
        .init(
          symbol: "magnifyingglass", title: "Find anything",
          detail: "Search text, links, images and files you copied."),
        .init(
          symbol: "command", title: "Always at hand",
          detail: "Press ⇧⌘V in any app to bring up your history."),
        .init(
          symbol: "lock", title: "Stays on this Mac",
          detail: "Keep your history until you delete it."),
      ]
    case .care:
      return [
        .init(
          symbol: "internaldrive", title: "Understand storage",
          detail: "See which folders take up the most space."),
        .init(
          symbol: "doc.on.doc", title: "Find duplicates",
          detail: "Review identical files before anything moves to Trash."),
        .init(
          symbol: "arrow.down.app", title: "Keep apps current",
          detail: "Check for updates to the apps you already use."),
      ]
    case .screenshot:
      return [
        .init(symbol: "viewfinder", title: "Quick capture",
          detail: "Select an area, a window or the main display."),
        .init(symbol: "pencil.tip", title: "Mark up",
          detail: "Add arrows, crop the image or cover private details."),
        .init(symbol: "text.viewfinder", title: "Copy text",
          detail: "Recognize text on your Mac without uploading the image."),
      ]
    case .notes:
      return [
        .init(
          symbol: "equal", title: "Live results",
          detail: "Use variables, percentages and unit conversions."),
        .init(
          symbol: "textformat", title: "Markdown",
          detail: "Mix headings, lists and calculations in one note."),
        .init(
          symbol: "keyboard", title: "Quick access",
          detail: "Press your shortcut from any app. Swipe between notes."),
      ]
    case .converter:
      return [
        .init(
          symbol: "film", title: "Drag and drop", detail: "Convert HEIC to JPG or PNG to WebP."),
        .init(
          symbol: "arrow.down.right.and.arrow.up.left", title: "Choose a size",
          detail: "Choose a 1080p, 720p or 540p preset."),
        .init(symbol: "folder", title: "Keep the original", detail: "Save a new file on your Mac."),
      ]
    case .hyperkey:
      return [
        .init(symbol: "capslock", title: "Use a spare key",
          detail: "Choose Caps Lock or any Control, Option, Shift or Command key."),
        .init(symbol: "command", title: "No more clashes",
          detail: "Hold it for ⌃⌥⇧⌘, a combination other apps rarely use."),
        .init(symbol: "hand.tap", title: "Tap for more",
          detail: "A quick tap can still be Caps Lock, or Escape, Tab and others."),
      ]
    case .reminders:
      return [
        .init(symbol: "hand.draw", title: "Set in seconds",
          detail: "Drag to pick the minutes, name the task and press Return."),
        .init(symbol: "bell.badge", title: "Hard to miss",
          detail: "A full-screen alert with sound, or a small banner."),
        .init(symbol: "iphone", title: "On every device",
          detail: "Optionally add timers to Apple Reminders."),
      ]
    case .dockshelf:
      return [
        .init(symbol: "tray.and.arrow.down", title: "Drop and drag",
          detail: "Park files by the Dock and drag them out later."),
        .init(symbol: "clock", title: "Recent files",
          detail: "Screenshots, downloads or any folder you choose."),
        .init(symbol: "slider.horizontal.3", title: "Make it yours",
          detail: "Add system stats, life stats or your own command."),
      ]
    case .glance:
      return [
        .init(
          symbol: "camera", title: "Presence", detail: "Look for a face while history is on screen."
        ),
        .init(
          symbol: "touchid", title: "Unlock", detail: "Use Touch ID or your Mac password to return."
        ),
        .init(symbol: "eye.slash", title: "Private", detail: "Camera frames are never saved."),
      ]
    default: return []
    }
  }

  /// Two-stop gradient for the utility's icon tile.
  var gradient: [Color] {
    switch self {
    case .clipboard:
      return [Color(red: 0.35, green: 0.68, blue: 1.0), Color(red: 0.11, green: 0.42, blue: 0.96)]
    case .care:
      return [Color(red: 0.84, green: 0.45, blue: 0.98), Color(red: 0.49, green: 0.25, blue: 0.93)]
    case .screenshot: return [.pink, .red]
    case .notes: return [.yellow, .orange]
    case .converter: return [.mint, .teal]
    case .dockshelf: return [Color(red: 0.72, green: 0.54, blue: 0.4), Color(red: 0.45, green: 0.3, blue: 0.2)]
    case .glance: return [.cyan, .indigo]
    case .hyperkey: return [.orange, .red]
    case .reminders: return [Color(red: 0.36, green: 0.82, blue: 0.4), Color(red: 0.05, green: 0.52, blue: 0.2)]
    case .library:
      return [Color(red: 1.0, green: 0.62, blue: 0.32), Color(red: 0.98, green: 0.36, blue: 0.40)]
    case .permissions: return [.green, Color(red: 0.1, green: 0.55, blue: 0.35)]
    case .general:
      return [Color(white: 0.62), Color(white: 0.44)]
    }
  }

  var glyph: String {
    switch self {
    case .clipboard: return "doc.on.clipboard.fill"
    case .care: return "sparkles"
    case .screenshot: return "camera.viewfinder"
    case .notes: return "note.text"
    case .converter: return "photo.on.rectangle.angled"
    case .dockshelf: return "dock.rectangle"
    case .glance: return "faceid"
    case .hyperkey: return "capslock.fill"
    case .reminders: return "timer"
    case .library: return "bag.fill"
    case .permissions: return "hand.raised.fill"
    case .general: return "gearshape.fill"
    }
  }
}

// MARK: - App icon

enum AppIcon {
  /// The real app icon. Inside the bundle it comes from Resources; in `swift run` and tests,
  /// fall back to the repository's artwork so the harness never shows a generic folder.
  static let image: NSImage = {
    if let url = Bundle.main.url(forResource: "Sweetmac", withExtension: "icns"),
      let image = NSImage(contentsOf: url)
    {
      return image
    }
    let repository = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()  // Suite
      .deletingLastPathComponent()  // Sweetmac
      .deletingLastPathComponent()  // Sources
      .deletingLastPathComponent()
    if let image = NSImage(contentsOf: repository.appendingPathComponent("Artwork/Sweetmac.icns")) {
      return image
    }
    return NSApp.applicationIconImage
  }()
}

struct AppIconView: View {
  var size: CGFloat
  var body: some View {
    Image(nsImage: AppIcon.image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
      .frame(width: size, height: size).accessibilityHidden(true)
  }
}

// MARK: - Utility icon

/// A System Settings–style tile: continuous rounded square, soft top light, white glyph.
struct UtilityIcon: View {
  let tool: SuitePage
  var size: CGFloat
  var dimmed = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
    ZStack {
      shape.fill(
        LinearGradient(colors: tool.gradient, startPoint: .top, endPoint: .bottom))
      shape.fill(
        LinearGradient(
          colors: [.white.opacity(0.22), .white.opacity(0)], startPoint: .top, endPoint: .center))
      Image(systemName: tool.glyph)
        .font(.system(size: size * 0.5, weight: .medium))
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.15), radius: size * 0.02, y: size * 0.015)
    }
    .frame(width: size, height: size)
    .overlay(shape.strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
    .shadow(color: .black.opacity(size > 30 ? 0.12 : 0), radius: size * 0.06, y: size * 0.03)
    .saturation(dimmed ? 0 : 1).opacity(dimmed ? 0.6 : 1)
    .accessibilityHidden(true)
  }
}

// MARK: - Surfaces & buttons

extension View {
  /// Grouped-content surface matching `Form(.grouped)` sections.
  func surface(cornerRadius: CGFloat = 12) -> some View {
    background(
      RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.quinary)
    )
    .overlay(
      RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
  }
}

extension View {
  @ViewBuilder func primaryAction() -> some View {
    if #available(macOS 26, *) {
      self.buttonStyle(.glassProminent).buttonBorderShape(.capsule).tint(.blue)
    } else {
      self.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(.blue)
    }
  }

  @ViewBuilder func secondaryAction() -> some View {
    if #available(macOS 26, *) {
      self.buttonStyle(.glass).buttonBorderShape(.capsule)
    } else {
      self.buttonStyle(.bordered).buttonBorderShape(.capsule)
    }
  }
}

// MARK: - Sidebar row

struct SidebarRow<Icon: View, Accessory: View>: View {
  let title: String
  let selected: Bool
  var dimmed = false
  let action: () -> Void
  @ViewBuilder let icon: () -> Icon
  @ViewBuilder let accessory: () -> Accessory
  @State private var hovering = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        icon()
        Text(title).lineLimit(1).foregroundStyle(dimmed ? .secondary : .primary)
        Spacer(minLength: 4)
        accessory()
      }
      .font(.system(size: 13, weight: selected ? .medium : .regular))
      .padding(.horizontal, 8).frame(height: 30)
      .background(
        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(
          Color.primary.opacity(
            selected ? (scheme == .dark ? 0.14 : 0.09) : hovering ? 0.045 : 0))
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .accessibilityAddTraits(selected ? [.isSelected] : [])
  }
}

// MARK: - Native search field

struct SearchField: NSViewRepresentable {
  @Binding var text: String
  var prompt: String
  /// Increment to move keyboard focus into the field.
  var focusRequest: Int
  /// Called when Return is pressed in the field.
  var onSubmit: (() -> Void)? = nil

  func makeNSView(context: Context) -> NSSearchField {
    let field = NSSearchField()
    field.placeholderString = prompt
    field.delegate = context.coordinator
    field.sendsSearchStringImmediately = true
    field.controlSize = .large
    field.focusRingType = .default
    return field
  }

  func updateNSView(_ field: NSSearchField, context: Context) {
    if field.stringValue != text { field.stringValue = text }
    context.coordinator.onSubmit = onSubmit
    if context.coordinator.focusRequest != focusRequest {
      context.coordinator.focusRequest = focusRequest
      DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(text: $text, focusRequest: focusRequest) }

  final class Coordinator: NSObject, NSSearchFieldDelegate {
    var text: Binding<String>
    var focusRequest: Int
    var onSubmit: (() -> Void)?
    init(text: Binding<String>, focusRequest: Int) {
      self.text = text
      self.focusRequest = focusRequest
    }
    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSSearchField else { return }
      text.wrappedValue = field.stringValue
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      guard selector == #selector(NSResponder.insertNewline(_:)), let onSubmit else { return false }
      onSubmit()
      return true
    }
  }
}

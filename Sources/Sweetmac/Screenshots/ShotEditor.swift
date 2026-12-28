import AppKit
import SwiftUI

/// Annotates one capture. Give the view a new `.id` to load a different image.
struct ShotEditor: View {
  @StateObject private var session: ShotSession
  @AppStorage("shotEditorCloses") private var closesAfterCopy = true
  @State private var exportFailed = false
  @State private var configured = false
  @State private var showsResize = false
  /// When the image was last copied, while the button still says so.
  @State private var copied: Date?
  private let onCopy: (NSImage) -> Bool
  private let onCopyAndClose: () -> Void
  private let onSave: (NSImage) -> Void
  private let onPin: (NSImage) -> Void
  private let startsWithCrop: Bool

  init(
    image: NSImage, onCopy: @escaping (NSImage) -> Bool, onSave: @escaping (NSImage) -> Void,
    onPin: @escaping (NSImage) -> Void, onCopyAndClose: @escaping () -> Void = {}
  ) {
    _session = StateObject(wrappedValue: ShotSession(image: image, defaults: .standard))
    self.onCopy = onCopy
    self.onSave = onSave
    self.onPin = onPin
    startsWithCrop = true
    self.onCopyAndClose = onCopyAndClose
  }

  /// Shows an existing session, for previews and tests.
  init(session: ShotSession) {
    _session = StateObject(wrappedValue: session)
    onCopy = { _ in true }
    onSave = { _ in }
    onPin = { _ in }
    startsWithCrop = false
    onCopyAndClose = {}
  }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      if session.source == nil {
        ContentUnavailableView(
          "Can’t open this screenshot", systemImage: "photo",
          description: Text("Take the screenshot again.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        options
        Divider()
        HStack(spacing: 0) {
          ShotCanvas(session: session)
          if session.showsBackgrounds {
            Divider()
            ShotBackgroundPanel(session: session)
          }
        }
        Divider()
        status
      }
    }
    .frame(minWidth: 780, minHeight: 420)
    .onAppear {
      session.finish = copy
      if startsWithCrop && !configured { session.setTool(.crop) }
      configured = true
    }
    .alert("Couldn’t create the image", isPresented: $exportFailed) {
      Button("OK", role: .cancel) {}
    } message: {
      Text("Your edits are still here. Try again.")
    }
  }

  // MARK: Toolbar

  private var toolbar: some View {
    HStack(spacing: 6) {
      ShotToolButton(title: "Close Editor", symbol: "chevron.left", help: "Close Screenshot Editor") {
        session.requestClose()
      }
      Text("Edit Screenshot").font(.headline)
      Spacer(minLength: 0)
      HStack(spacing: 0) {
        ShotToolButton(title: "Undo", symbol: "arrow.uturn.backward", help: "Undo (⌘Z)") {
          session.undo()
        }
        .keyboardShortcut(shortcut("z"))
        .disabled(!session.history.canUndo || session.editing != nil)
        ShotToolButton(title: "Redo", symbol: "arrow.uturn.forward", help: "Redo (⇧⌘Z)") {
          session.redo()
        }
        .keyboardShortcut(shortcut("z", [.command, .shift]))
        .disabled(!session.history.canRedo || session.editing != nil)
        Divider().frame(height: 20).padding(.horizontal, 3)
        ShotToolButton(title: "Pin", symbol: "pin", help: "Pin to screen (⌘P)") { export(onPin) }
          .keyboardShortcut("p")
        ShotToolButton(title: "Save", symbol: "square.and.arrow.down", help: "Save (⌘S)") {
          export(onSave)
        }
        .keyboardShortcut("s")
        ShotToolButton(
          title: "Background", symbol: "sidebar.right", help: "Background panel (B)",
          isOn: session.showsBackgrounds
        ) { session.toggleBackgrounds() }
      }
      Button(action: copy) {
        // Both are laid out, so the button keeps its width as they swap.
        ZStack {
          Text("Copy").opacity(copied == nil ? 1 : 0)
          Image(systemName: "checkmark").opacity(copied == nil ? 0 : 1)
        }
      }
      .buttonStyle(.borderedProminent)
      .tint(copied == nil ? nil : .green)
      .keyboardShortcut(shortcut("c"))
      .help(closesAfterCopy ? "Copy and close (⌘C or Return)" : "Copy (⌘C or Return)")
      .contextMenu { Toggle("Close After Copying", isOn: $closesAfterCopy) }
      .task(id: copied) {
        guard copied != nil else { return }
        try? await Task.sleep(for: .seconds(1.6))
        if !Task.isCancelled { copied = nil }
      }
    }
    .disabled(session.source == nil)
    .padding(.horizontal, 10)
    .frame(height: 44)
    .background(.bar)
  }

  // MARK: Options for the current tool

  private var options: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 12) {
        HStack(spacing: 0) {
          ForEach(ShotTool.allCases) { tool in
            if tool.startsGroup { Divider().frame(height: 20).padding(.horizontal, 3) }
            ShotToolButton(
              title: tool.title, symbol: tool.symbol, help: tool.help, isOn: session.tool == tool
            ) { session.setTool(tool) }
          }
        }
        Divider().frame(height: 20)
        toolOptions
      }
      .padding(.horizontal, 10)
    }
    .scrollIndicators(.hidden)
    .controlSize(.small)
    .frame(height: 40)
    .background(.bar)
  }

  private var toolOptions: some View {
    HStack(spacing: 12) {
      if session.tool == .crop {
        cropOptions
      } else {
        if let kind = session.styledKind {
          styleOptions(kind)
        } else if session.tool == .extract {
          Button("Copy All Text") { session.readText() }
          hint("Drag over text or a QR code to copy just that")
        } else {
          hint("Click a mark to move or change it. ⌥-drag duplicates, arrow keys nudge")
        }
        Spacer(minLength: 0)
      }
    }
    .fixedSize(horizontal: true, vertical: false)
  }

  @ViewBuilder private func styleOptions(_ kind: ShotMark.Kind) -> some View {
    let style = session.style
    let mark = session.editing ?? session.selectedMark
    if kind.hasColor {
      HStack(spacing: 0) {
        ForEach(ShotColor.allCases) { choice in
          let isOn = style.color == choice
          Button { session.setColor(choice) } label: {
            Circle()
              .fill(Color(nsColor: choice.nsColor))
              .overlay(Circle().strokeBorder(.primary.opacity(0.2)))
              .frame(width: 14, height: 14)
              .padding(3)
              .overlay(Circle().strokeBorder(.primary.opacity(isOn ? 0.8 : 0), lineWidth: 1.5))
              .frame(width: 22, height: 28)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(choice.rawValue.capitalized)
          .accessibilityLabel(choice.rawValue.capitalized)
          .accessibilityAddTraits(isOn ? .isSelected : [])
        }
      }
    }
    if kind.hasSize {
      HStack(spacing: 2) {
        ForEach(ShotSize.allCases) { choice in
          let isOn = mark.map { $0.sizeChoice(session.strokeUnit) == choice } ?? (session.size == choice)
          Button { session.setSize(choice) } label: {
            Capsule()
              .fill(.primary)
              .frame(width: 14, height: choice.rawValue * 0.8)
              .frame(width: 26, height: 24)
              .background(.primary.opacity(isOn ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help("\(choice.title) ([ and ])")
          .accessibilityLabel(choice.title)
          .accessibilityAddTraits(isOn ? .isSelected : [])
        }
      }
    }
    switch kind {
    case .arrow:
      segments("Arrow style", ShotArrow.allCases.map { ($0.rawValue, $0) }, \.arrow)
      hint("Drag the middle handle to curve")
    case .rectangle:
      segments("Shape", [("Rectangle", false), ("Oval", true)], \.oval)
      toggle("Filled", \.filled)
    case .text: toggle("Background", \.filled)
    case .pixelate, .redact:
      segments("Style", ShotHide.allCases.map { ($0.rawValue, ShotTool.pixelate, $0) }
        + [("Black Box", .redact, style.hide)])
      if kind == .pixelate { toggle("Text only", \.textOnly) }
      Button("Hide Private Text") { session.hideSensitive() }
        .help("Cover email addresses, card and phone numbers, and keys")
    case .spotlight:
      segments("Dimming", [("Light", CGFloat(0.4)), ("Medium", 0.6), ("Dark", 0.8)], \.dim)
    case .magnify:
      segments("Magnification", [("2×", CGFloat(2)), ("3×", 3), ("4×", 4)], \.magnification)
      hint("Drag out from the detail")
    case .ruler:
      segments("Units", [("Pixels", false), ("Points", true)], \.inPoints)
      hint("← → ↑ ↓ measures under the pointer")
    case .highlight: hint("Drag across text")
    case .line, .pen, .step: EmptyView()
    }
  }

  private func segments<Value: Hashable>(
    _ title: String, _ choices: [(String, Value)], _ path: WritableKeyPath<ShotStyle, Value>
  ) -> some View {
    Picker(
      title,
      selection: Binding {
        session.style[keyPath: path]
      } set: { value in
        session.setStyle { $0[keyPath: path] = value }
      }
    ) {
      ForEach(choices, id: \.1) { Text($0.0).tag($0.1) }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .fixedSize()
  }

  /// Pixelate, blur and erase share a picker with the black box tool.
  private func segments(_ title: String, _ choices: [(String, ShotTool, ShotHide)]) -> some View {
    let current = session.styledKind == .redact ? "Black Box" : session.style.hide.rawValue
    return Picker(
      title,
      selection: Binding {
        current
      } set: { name in
        guard let choice = choices.first(where: { $0.0 == name }) else { return }
        session.setTool(choice.1)
        if choice.1 == .pixelate { session.setStyle { $0.hide = choice.2 } }
      }
    ) {
      ForEach(choices, id: \.0) { Text($0.0).tag($0.0) }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .fixedSize()
  }

  private func toggle(_ title: String, _ path: WritableKeyPath<ShotStyle, Bool>) -> some View {
    Toggle(
      title,
      isOn: Binding {
        session.style[keyPath: path]
      } set: { value in
        session.setStyle { $0[keyPath: path] = value }
      }
    )
    .toggleStyle(.checkbox)
  }

  private func hint(_ text: String) -> some View {
    Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
  }

  @ViewBuilder private var cropOptions: some View {
    let crop = session.pendingCrop ?? session.bounds
    Picker("Aspect ratio", selection: Binding { session.cropRatio } set: { session.setCropRatio($0) }) {
      Text("Freeform").tag(CGFloat?.none)
      Text("Original").tag(CGFloat?.some(session.bounds.width / session.bounds.height))
      Divider()
      ForEach(ShotBackdrop.Ratio.allCases.filter { $0.value != nil }) {
        Text($0.rawValue).tag($0.value)
      }
    }
    .labelsHidden()
    .frame(width: 120)
    HStack(spacing: 6) {
      ShotPixelField(title: "Width", value: crop.width) { session.setCropSize(width: $0) }
      Text(verbatim: "×").foregroundStyle(.secondary).fixedSize()
      ShotPixelField(title: "Height", value: crop.height) { session.setCropSize(height: $0) }
      Text(verbatim: "px").foregroundStyle(.secondary).fixedSize()
    }
    .fixedSize()
    Spacer()
    Button("Reset") { session.resetCrop() }
      .disabled(crop == session.bounds && session.cropRatio == nil)
    Button("Cancel") { session.cancelCrop() }
    Button("Apply") {
      commitField()
      session.applyCrop()
    }
    .buttonStyle(.borderedProminent)
    .help("Apply crop (Return)")
  }

  // MARK: Status bar

  private var status: some View {
    HStack(spacing: 10) {
      Menu("\(session.percent)%") {
        Button("Zoom to Fit  ⌘1") { session.zoomCanvas(nil) }
        ForEach([50, 100, 200, 400, 800], id: \.self) { percent in
          Button(percent == 100 ? "100%  ⌘0" : "\(percent)%") {
            session.zoomCanvas(CGFloat(percent) / 100 / session.pixelsPerPoint)
          }
        }
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
      .help("Zoom: pinch, ⌘-scroll, ⌘+ and ⌘−. Scroll or space-drag to pan")
      ShotPointerReadout(pointer: session.pointer)
      if let notice = session.notice {
        Text(notice).lineLimit(1).foregroundStyle(.primary)
      }
      Spacer(minLength: 0)
      Label("Drag Out", systemImage: "square.and.arrow.up.on.square")
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(.primary.opacity(0.07), in: Capsule())
        .contentShape(Capsule())
        .onDrag {
          commitField()
          guard let image = session.export() else { return NSItemProvider() }
          session.markExported()
          return ScreenshotController.shared.dragProvider(image)
        }
        .help("Drag the edited image into another app")
      Button { showsResize = true } label: {
        Text(verbatim: "\(Int(session.outputSize.width)) × \(Int(session.outputSize.height)) px")
          .monospacedDigit()
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("Resize the exported image")
      .popover(isPresented: $showsResize, arrowEdge: .top) { resize }
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 12)
    .frame(height: 28)
    .background(.bar)
  }

  private var resize: some View {
    let full = session.fullSize
    return VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        ShotPixelField(title: "Width", value: session.outputSize.width) {
          session.setScale($0 / full.width)
        }
        Text(verbatim: "×").foregroundStyle(.secondary)
        ShotPixelField(title: "Height", value: session.outputSize.height) {
          session.setScale($0 / full.height)
        }
        Text("px").foregroundStyle(.secondary)
      }
      HStack(spacing: 6) {
        ForEach([25, 50, 75, 100, 200], id: \.self) { percent in
          Button("\(percent)%") { session.setScale(CGFloat(percent) / 100) }
            .disabled(abs(session.document.scale * 100 - CGFloat(percent)) < 0.01)
        }
      }
      .controlSize(.small)
    }
    .padding(14)
  }

  // MARK: Actions

  /// While text is being typed, ⌘C and ⌘Z belong to the text field.
  private func shortcut(
    _ key: KeyEquivalent, _ modifiers: EventModifiers = .command
  ) -> KeyboardShortcut? {
    session.editing == nil ? KeyboardShortcut(key, modifiers: modifiers) : nil
  }

  /// Buttons don't take focus, so a size still being typed has to be committed by hand.
  private func commitField() {
    if session.tool == .crop { NSApp.keyWindow?.makeFirstResponder(nil) }
  }

  private func copy() {
    commitField()
    guard let image = session.export() else {
      exportFailed = true
      return
    }
    guard onCopy(image) else { return }
    session.markExported()
    if closesAfterCopy {
      session.closeWindow()
      onCopyAndClose()
    } else {
      copied = Date()
      NSAccessibility.post(
        element: NSApp as Any, notification: .announcementRequested,
        userInfo: [.announcement: "Copied"])
    }
  }

  private func export(_ action: (NSImage) -> Void) {
    commitField()
    if let image = session.export() {
      action(image)
      session.markExported()
    } else {
      exportFailed = true
    }
  }
}

private struct ShotPointerReadout: View {
  @ObservedObject var pointer: ShotPointer

  var body: some View {
    if let point = pointer.point, let hex = pointer.hex {
      HStack(spacing: 6) {
        Text(verbatim: "\(Int(point.x)), \(Int(point.y))")
        RoundedRectangle(cornerRadius: 3)
          .fill(Color(nsColor: NSColor(hex: hex)))
          .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.2)))
          .frame(width: 11, height: 11)
        Text(verbatim: hex)
        Text("⇥ copies").foregroundStyle(.tertiary)
      }
      .monospacedDigit()
    }
  }
}

extension NSColor {
  /// "#RRGGBB" as read from a pixel.
  fileprivate convenience init(hex: String) {
    let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
    self.init(
      srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
      blue: CGFloat(value & 255) / 255, alpha: 1)
  }
}

/// A whole number of pixels, applied on Return or when focus leaves the field.
private struct ShotPixelField: View {
  let title: String
  let value: CGFloat
  let onCommit: (CGFloat) -> Void

  var body: some View {
    TextField(
      title,
      value: Binding { Int(value) } set: { if $0 > 0, $0 != Int(value) { onCommit(CGFloat($0)) } },
      format: .number.grouping(.never)
    )
    .textFieldStyle(.roundedBorder)
    .multilineTextAlignment(.trailing)
    .monospacedDigit()
    .frame(width: 64)
    .labelsHidden()
    .accessibilityLabel(title)
  }
}

private struct ShotToolButton: View {
  let title: String
  let symbol: String
  let help: String
  var isOn = false
  let action: () -> Void
  @State private var hovering = false
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(isOn ? Color.white : .primary.opacity(isEnabled ? 0.85 : 0.3))
        .frame(width: 28, height: 28)
        .background(
          isOn ? Color.accentColor : .primary.opacity(hovering && isEnabled ? 0.08 : 0),
          in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .help(help)
    .accessibilityLabel(title)
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }
}

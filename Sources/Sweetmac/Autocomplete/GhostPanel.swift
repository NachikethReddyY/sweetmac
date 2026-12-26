import AppKit

/// Grey text at the caret, in a panel that takes no clicks and no focus.
@MainActor final class GhostPanel: CompletionDisplay {
  private var panel: NSPanel?
  private let label = NSTextField(labelWithString: "")

  func show(_ text: String, at context: CompletionContext) -> Bool {
    let caret = context.caret
    // Without a caret, a one-line field still has an obvious place just below it.
    let field = context.fieldFrame.flatMap { $0.height <= 60 ? $0 : nil }
    guard let anchor = caret ?? field else { return false }
    let size = caret.map { min(40, max(10, $0.height * 0.78)) } ?? NSFont.systemFontSize
    label.font = .systemFont(ofSize: size)
    label.textColor = caret == nil ? .labelColor : NSColor.systemGray.withAlphaComponent(0.85)
    label.stringValue = text
    label.lineBreakMode = .byTruncatingTail
    label.sizeToFit()

    let panel = panel ?? makePanel()
    self.panel = panel
    let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.minX, y: anchor.midY)) } ?? NSScreen.main
    var frame = NSRect(origin: .zero, size: label.frame.size)
    if caret != nil {
      frame.origin = CGPoint(x: anchor.maxX - 1, y: (anchor.midY - frame.height / 2).rounded())
    } else {
      frame.size.width += 12
      frame.size.height += 6
      frame.origin = CGPoint(x: anchor.minX, y: anchor.minY - frame.height - 3)
    }
    if let right = screen?.visibleFrame.maxX { frame.size.width = min(frame.width, right - frame.minX) }
    guard frame.width > 12 else { return false }
    let background = panel.contentView?.layer
    background?.cornerRadius = 6
    background?.backgroundColor = caret == nil ? NSColor.windowBackgroundColor.cgColor : nil
    panel.hasShadow = caret == nil
    panel.setFrame(frame, display: true)
    label.frame = caret == nil ? NSRect(x: 6, y: 3, width: frame.width - 12, height: frame.height - 6)
      : NSRect(origin: .zero, size: frame.size)
    panel.orderFrontRegardless()
    return true
  }

  func advance(past typed: String, showing rest: String) {
    guard let panel, panel.isVisible, let font = label.font else { return }
    let width = (typed as NSString).size(withAttributes: [.font: font]).width
    label.stringValue = rest
    var frame = panel.frame
    frame.origin.x += width
    frame.size.width = max(20, frame.width - width)
    panel.setFrame(frame, display: true)
  }

  func hide() { panel?.orderOut(nil) }

  private func makePanel() -> NSPanel {
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.ignoresMouseEvents = true
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.animationBehavior = .none
    let content = NSView()
    content.wantsLayer = true
    content.addSubview(label)
    panel.contentView = content
    return panel
  }
}

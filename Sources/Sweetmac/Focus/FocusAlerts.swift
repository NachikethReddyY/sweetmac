import SwiftUI

/// Says that a session or break is over, as a banner or over the whole screen.
@MainActor final class FocusAlerts {
  private var panels: [Panel] = []
  private var expiry: DispatchWorkItem?

  func present(
    finished: FocusPhase, next: FocusPhase, minutes: Int, started: Bool, fullScreen: Bool,
    sound: String, start: @escaping () -> Void
  ) {
    dismiss()
    if !sound.isEmpty { NSSound(named: sound)?.play() }
    let title = finished == .focus ? "Focus complete" : "Break’s over"
    let what = next == .focus ? "focus" : next == .longBreak ? "long break" : "break"
    let detail =
      started
      ? "Your \(minutes) min \(what) has started." : "Next: a \(minutes) min \(what)."
    let close: () -> Void = { [weak self] in self?.dismiss() }
    let view = FocusAlert(
      title: title, detail: detail, symbol: finished == .focus ? "cup.and.saucer.fill" : "rhombus.fill",
      large: fullScreen, startTitle: started ? nil : "Start \(what.capitalized)",
      start: { close(); start() }, close: close)
    if fullScreen {
      for screen in NSScreen.screens { show(view, frame: screen.frame, level: .screenSaver) }
    } else {
      let size = NSHostingView(rootView: view).fittingSize
      let screen = NSScreen.main?.visibleFrame ?? .zero
      show(
        view,
        frame: NSRect(
          x: screen.maxX - size.width - 12, y: screen.maxY - size.height - 12, width: size.width,
          height: size.height), level: .statusBar)
      let expiry = DispatchWorkItem(block: close)
      self.expiry = expiry
      DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: expiry)
    }
  }

  func dismiss() {
    expiry?.cancel()
    panels.forEach { $0.orderOut(nil) }
    panels = []
  }

  private func show(_ view: FocusAlert, frame: NSRect, level: NSWindow.Level) {
    let panel = Panel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = level
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.contentView = FirstClickHostingView(rootView: view)
    panel.setFrame(frame, display: true)
    panel.orderFrontRegardless()
    panels.append(panel)
  }
}

struct FocusAlert: View {
  let title: String
  let detail: String
  let symbol: String
  let large: Bool
  let startTitle: String?
  let start: () -> Void
  let close: () -> Void

  var body: some View {
    if large {
      ZStack {
        Rectangle().fill(.ultraThinMaterial)
        Color.black.opacity(0.55)
        VStack(spacing: 16) {
          Image(systemName: symbol).font(.system(size: 56))
            .foregroundStyle(FocusStyle.tint.gradient).accessibilityHidden(true)
          Text(title).font(.system(size: 52, weight: .bold))
          Text(detail).font(.title3).foregroundStyle(.secondary)
          HStack(spacing: 14) {
            if let startTitle {
              Button("Later", action: close).secondaryAction()
              Button(startTitle, action: start).primaryAction()
            } else {
              Button("OK", action: close).primaryAction()
            }
          }.controlSize(.extraLarge).padding(.top, 16)
        }.padding(40)
      }
      .environment(\.colorScheme, .dark)
      .environment(\.controlActiveState, .key)
      .ignoresSafeArea()
    } else {
      HStack(spacing: 10) {
        UtilityIcon(tool: .focus, size: 34)
        VStack(alignment: .leading, spacing: 1) {
          Text(title).font(.headline)
          Text(detail).lineLimit(2)
        }.frame(width: 190, alignment: .leading)
        if let startTitle { Button(startTitle, systemImage: "play.fill", action: start) }
        Button("Dismiss", systemImage: "xmark", action: close)
      }
      .labelStyle(.iconOnly).controlSize(.large)
      .padding(12)
      .widgetGlass(RoundedRectangle(cornerRadius: 18, style: .continuous))
      .padding(8)
    }
  }
}

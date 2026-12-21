import Carbon.HIToolbox
import SwiftUI

final class Panel: NSPanel {
  override var canBecomeKey: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  let history = History(preferences: .standard)
  let panel = Panel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: false)
  let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  var hotKey: EventHotKeyRef?
  var lastChange = NSPasteboard.general.changeCount

  func applicationDidFinishLaunching(_ notification: Notification) {
    status.button?.image = NSImage(
      systemSymbolName: "doc.on.clipboard", accessibilityDescription: "Sweetmac")
    status.button?.target = self
    status.button?.action = #selector(clicked)
    status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    status.button?.toolTip = "Sweetmac • Right-click for options"
    panel.delegate = self
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.contentView = NSHostingView(
      rootView: Shelf(history: history) { [weak self] clip in
        self?.copy(clip)
      })
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.window === self.panel else { return event }
      return self.handle(event) ? nil : event
    }
    var type = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, context in
        guard let context else { return OSStatus(eventNotHandledErr) }
        Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue().toggle()
        return noErr
      }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), nil)
    let result = RegisterEventHotKey(
      UInt32(kVK_ANSI_V), UInt32(cmdKey | shiftKey),
      EventHotKeyID(signature: 0x5357_4D43, id: 1),
      GetApplicationEventTarget(), 0, &hotKey)
    if result != noErr { status.button?.toolTip = "Shortcut unavailable • Click to open Sweetmac" }
    Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in self?.poll() }
    toggle()
  }

  func poll() {
    let board = NSPasteboard.general
    guard board.changeCount != lastChange else { return }
    lastChange = board.changeCount
    let frontmost = NSWorkspace.shared.frontmostApplication
    guard !history.paused, let payload = Payload.read(board), board.changeCount == lastChange else {
      return
    }
    let source = board.string(forType: .init("org.nspasteboard.source"))
      .flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
    history.insert(payload, app: source ?? frontmost)
  }

  func copy(_ clip: Clip) {
    guard clip.payload.write(to: .general) else {
      NSSound.beep()
      return
    }
    lastChange = NSPasteboard.general.changeCount
    panel.orderOut(nil)
  }

  func handle(_ event: NSEvent) -> Bool {
    let editing = panel.firstResponder is NSTextView
    switch Int(event.keyCode) {
    case kVK_Escape:
      if editing || !history.query.isEmpty {
        NotificationCenter.default.post(name: .dismissSearch, object: nil)
      } else {
        panel.orderOut(nil)
      }
    case kVK_ANSI_F where event.modifierFlags.contains(.command):
      NotificationCenter.default.post(name: .searchShelf, object: nil)
    case kVK_Return, kVK_ANSI_KeypadEnter:
      if history.hasSuggestion {
        NotificationCenter.default.post(name: .acceptSearch, object: nil)
        return true
      }
      if let clip = history.visible.first(where: { $0.id == history.selected }) { copy(clip) }
    case kVK_LeftArrow, kVK_RightArrow:
      if editing { return false }
      let items = history.visible
      guard !items.isEmpty else { return true }
      let index = items.firstIndex { $0.id == history.selected } ?? 0
      history.selected =
        items[min(items.count - 1, max(0, index + (event.keyCode == kVK_LeftArrow ? -1 : 1)))].id
    default: return false
    }
    return true
  }

  @objc func clicked() {
    if NSApp.currentEvent?.type == .rightMouseUp {
      let menu = NSMenu()
      for (title, action) in [
        ("Show Clipboard", #selector(toggle)),
        (history.paused ? "Resume Capture" : "Pause Capture", #selector(pause)),
        ("Clear History…", #selector(clear)),
        ("Quit Sweetmac", #selector(quit)),
      ] {
        menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
      }
      menu.popUp(positioning: nil, at: .zero, in: status.button)
    } else {
      toggle()
    }
  }

  @objc func pause() {
    lastChange = NSPasteboard.general.changeCount
    history.paused.toggle()
    status.button?.appearsDisabled = history.paused
  }

  @objc func clear() {
    let alert = NSAlert()
    alert.messageText = "Clear all clipboard history?"
    alert.informativeText =
      "This removes every saved clip, including those in collections. Your current system clipboard stays intact."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Clear History")
    if alert.runModal() == .alertSecondButtonReturn { history.clips.removeAll() }
  }

  @objc func quit() { NSApp.terminate(nil) }

  func windowDidResignKey(_ notification: Notification) {
    if panel.childWindows?.isEmpty != false { panel.orderOut(nil) }
  }

  @objc func toggle() {
    if panel.isVisible {
      panel.orderOut(nil)
      return
    }
    guard
      let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
        ?? NSScreen.main
    else { return }
    poll()
    NotificationCenter.default.post(name: .dismissSearch, object: nil)
    history.group = nil
    history.query = ""
    history.selected = history.clips.first?.id
    let frame = screen.visibleFrame
    panel.setFrame(
      NSRect(x: frame.minX + 10, y: frame.minY + 8, width: frame.width - 20, height: 328),
      display: true)
    let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    panel.alphaValue = animate ? 0 : 1
    if animate { panel.setFrameOrigin(NSPoint(x: frame.minX + 10, y: frame.minY - 14)) }
    panel.makeKeyAndOrderFront(nil)
    if animate {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.18
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.animator().setFrameOrigin(NSPoint(x: frame.minX + 10, y: frame.minY + 8))
        panel.animator().alphaValue = 1
      }
    }
    panel.makeFirstResponder(nil)
  }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()

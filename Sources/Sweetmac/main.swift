import Dictation
import Combine
import Carbon.HIToolbox
import SwiftUI

final class Panel: NSPanel {
  override var canBecomeKey: Bool { true }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect // Deliberately cover the Dock, while preserving the screen-edge inset.
  }

  static func shelfFrame(on screen: NSRect) -> NSRect {
    let inset: CGFloat = 10
    return NSRect(x: screen.minX + inset, y: screen.minY + inset,
                  width: screen.width - 2 * inset, height: 328)
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  @MainActor private lazy var suite = SuiteWindow(history: history)
  private var storeObserver: AnyCancellable?
  private var captureTimer: Timer?
  private var pauseObserver: AnyCancellable?
  let history = History(preferences: .standard, directory: ClipboardStore.defaultDirectory, active: UtilityStore.shared.isEnabled(.clipboard))
  let panel = Panel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: false)
  let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private var awake: AnyCancellable?
  private var menuObserver: AnyCancellable?
  @MainActor fileprivate(set) lazy var menuPanel = MenuPanel(app: self)
  @MainActor private(set) lazy var find = QuickFind(app: self)
  private var pasteTarget: PasteTarget?
  var lastChange = NSPasteboard.general.changeCount

  func applicationDidFinishLaunching(_ notification: Notification) {
    installMainMenu()
    MainActor.assumeIsolated { NSApp.servicesProvider = FinderServices.shared }
    NotificationCenter.default.addObserver(self, selector: #selector(copySaved), name: .copySaved, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(toggle), name: .openClipboard, object: nil)
    NotificationCenter.default.addObserver(forName: .openSuitePage, object: nil, queue: .main) { [weak self] note in
      let page = note.object as? SuitePage
      MainActor.assumeIsolated { self?.suite.open(page) }
    }
    NotificationCenter.default.addObserver(self, selector: #selector(enablePaste), name: .enablePaste, object: nil)
    pauseObserver = history.$paused.sink { [weak self] paused in
      self?.lastChange = NSPasteboard.general.changeCount
      self?.status.button?.toolTip = paused ? "Open Sweetmac · Clipboard paused" : "Open Sweetmac · Right-click for options"
    }
    status.button?.setAccessibilityLabel("Open Sweetmac")
    status.button?.target = self
    status.button?.action = #selector(clicked)
    status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    panel.delegate = self
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    let host = NSHostingView(
      rootView: ProtectedHistory { [weak self, history] in Shelf(history: history) { clip in self?.copy(clip) } })
    host.sizingOptions = []
    panel.contentView = host
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.window === self.panel else { return event }
      return self.handle(event) ? nil : event
    }
    var type = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, context in
        guard let context, let event else { return OSStatus(eventNotHandledErr) }
        var key = EventHotKeyID()
        guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
          nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr, key.signature == 0x5357_4D43
          else { return OSStatus(eventNotHandledErr) }
        let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
        // A shortcut must not leave the quick actions panel open over its result or in a capture.
        MainActor.assumeIsolated { delegate.menuPanel.close() }
        switch key.id {
        case DictationShortcuts.ids:
          let id = key.id
          MainActor.assumeIsolated { DictationShortcuts.shared.handle(id) }
        case WindowShortcuts.ids:
          let id = key.id
          MainActor.assumeIsolated { WindowShortcuts.shared.handle(id) }
        case AppShortcuts.ids:
          let id = key.id
          MainActor.assumeIsolated { AppShortcuts.shared.handle(id) }
        case DesktopShortcuts.ids:
          let id = key.id
          MainActor.assumeIsolated { DesktopShortcuts.shared.handle(id) }
        case BackdropController.ids:
          let id = key.id
          MainActor.assumeIsolated { BackdropController.shared.handle(id) }
        case 1: delegate.toggle()
        case GlobalShortcut.clipCycleID: MainActor.assumeIsolated { ClipCycleController.shared.press() }
        case GlobalShortcut.findID: MainActor.assumeIsolated { delegate.find.toggle() }
        case GlobalShortcut.skyHighID: MainActor.assumeIsolated { SkyHigh.shared.pressed() }
        case GlobalShortcut.appRingID: MainActor.assumeIsolated { AppRing.shared.toggle() }
        case 2: MainActor.assumeIsolated { delegate.toggleNotes() }
        case RemindersController.hotKeyID:
          MainActor.assumeIsolated { RemindersController.shared.toggleWidget() }
        case FloatController.hotKeyIDs[0]:
          MainActor.assumeIsolated { FloatController.shared.floatFront() }
        case FloatController.hotKeyIDs[1]:
          MainActor.assumeIsolated { FloatController.shared.floatRegion() }
        case FloatController.hotKeyIDs[2]:
          MainActor.assumeIsolated { FloatController.shared.floatVideo() }
        case FloatController.hotKeyIDs[3]:
          MainActor.assumeIsolated { FloatController.shared.floatScreen() }
        case OrbitController.hotKeyID:
          MainActor.assumeIsolated { OrbitController.shared.toggle() }
        case FocusController.hotKeyID:
          MainActor.assumeIsolated { FocusController.shared.toggle() }
        default:
          guard let command = ShotCommand(hotKeyID: key.id) else { return OSStatus(eventNotHandledErr) }
          MainActor.assumeIsolated {
            delegate.panel.orderOut(nil)
            ScreenshotController.shared.run(command)
          }
        }
        return noErr
      }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), nil)
    MainActor.assumeIsolated {
      GlobalShortcut.find.setEnabled(true)
      AppShortcuts.shared.start()
      AppIndex.shared.refresh()
      SendTo.convert = { [weak self] in self?.suite.convert($0) }
      Dictation.shared.textMenu = { AnyView(SendToMenu(.text($0))) }
    }
    NotesController.shared.observe()
    ScreenshotController.shared.observe()
    HyperController.shared.observe()
    awake = UtilityStore.shared.$installations.map { $0["switches"] == InstallationState.enabled.rawValue }
      .removeDuplicates().sink {
        KeepAwake.shared.setEnabled($0)
        ExtraBrightness.shared.setEnabled($0)
      }
    DockShelfController.shared.openSettings = { [weak self] in self?.suite.open(.dockshelf) }
    DockShelfController.shared.observe()
    NotificationCenter.default.addObserver(forName: .openPage, object: nil, queue: .main) { [weak self] note in
      MainActor.assumeIsolated { self?.suite.open(note.object as? SuitePage) }
    }
    RemindersController.shared.openPage = { [weak self] in self?.suite.open(.reminders) }
    RemindersController.shared.observe()
    RemindersController.shared.closeMenu = { [weak self] in self?.menuPanel.close() }
    BackdropController.shared.observe()
    FocusController.shared.observe()
    NotchController.shared.observe()
    FloatController.shared.observe()
    OrbitController.shared.observe()
    AppRing.shared.observe()
    VideoController.shared.observe()
    WindowController.shared.observe()
    DictationShortcuts.shared.observe()
    WatchedFolders.shared.observe()
    CalendarController.shared.observe()
    KeySounds.shared.observe()
    SkyHigh.shared.observe()
    AutocompleteController.shared.observe()
    KeepAwake.shared.recover()
    AppKeys.shared.find = { [weak self] in self?.find.open() }
    AppKeys.shared.observe()
    BatteryController.shared.observe()
    HiddenIcons.shared.observe(own: status)
    // A running focus session takes the menu bar, then the next reminder. Events have their own item.
    menuObserver = FocusController.shared.$menuTitle.combineLatest(RemindersController.shared.$menuTitle)
      .sink { [weak self] focus, reminder in
        let shown = Brand.menu(focus: focus, reminder: reminder)
        self?.status.button?.image = Brand.menuPill(time: shown.text, label: shown.label, focusing: shown.focusing)
      }
    CaptureShelf.shared.pastesOnReturn = { [history] in history.pasteOnReturn }
    ScreenshotController.shared.openPage = { [weak self] in self?.suite.open(.screenshot) }
    storeObserver = UtilityStore.shared.clipboardEnabled.sink { [weak self] enabled in
      MainActor.assumeIsolated { self?.configureClipboard(enabled:enabled) }
    }
    openSuite()
  }

  @MainActor private func configureClipboard(enabled: Bool) {
    captureTimer?.invalidate()
    captureTimer = nil
    GlobalShortcut.clipboard.setEnabled(false)
    history.setActive(enabled)
    ClipCycleController.shared.configure(app: self, clipboard: enabled)
    guard enabled else {
      panel.orderOut(nil)
      pasteTarget = nil
      status.button?.toolTip = "Open Sweetmac"
      return
    }
    lastChange = NSPasteboard.general.changeCount
    let claimed = GlobalShortcut.clipboard.setEnabled(true)
    status.button?.toolTip = claimed ? "Open Sweetmac · Right-click for options" : "Shortcut unavailable · Right-click for Clipboard"
    captureTimer = Timer.scheduledTimer(withTimeInterval:0.45,repeats:true) { [weak self] _ in self?.poll() }
    captureTimer?.tolerance = 0.1
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    openSuite()
    return false
  }

  @MainActor @objc func settings() {
    panel.orderOut(nil)
    suite.open(.general)
  }

  private func installMainMenu() {
    let main = NSMenu()
    func submenu(_ title: String) -> NSMenu {
      let menu = NSMenu(title:title)
      main.addItem(withTitle:title,action:nil,keyEquivalent:"").submenu = menu
      return menu
    }
    let app = submenu("Sweetmac")
    app.addItem(withTitle:"About Sweetmac",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
    app.addItem(.separator())
    app.addItem(withTitle:"Settings…",action:#selector(settings),keyEquivalent:",").target = self
    app.addItem(.separator())
    app.addItem(withTitle:"Hide Sweetmac",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
    app.addItem(withTitle:"Quit Sweetmac",action:#selector(quit),keyEquivalent:"q").target = self
    let edit = submenu("Edit")
    for (title,selector,key) in [("Undo","undo:","z"),("Cut","cut:","x"),("Copy","copy:","c"),("Paste","paste:","v"),("Select All","selectAll:","a")] {
      edit.addItem(withTitle:title,action:NSSelectorFromString(selector),keyEquivalent:key)
    }
    let window = submenu("Window")
    window.addItem(withTitle:"Open Sweetmac",action:#selector(openSuite),keyEquivalent:"0").target = self
    window.addItem(withTitle:"Minimize",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
    window.addItem(withTitle:"Close",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
    NSApp.windowsMenu = window
    NSApp.mainMenu = main
  }

  func poll() {
    guard UtilityStore.shared.isEnabled(.clipboard) else { return }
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

  @objc private func copySaved(_ note: Notification) {
    guard !GlanceGuard.shared.locked, let clip = note.object as? Clip,
      [clip].writeSelection(to: .general) else { NSSound.beep(); return }
    lastChange = NSPasteboard.general.changeCount
  }

  func copy(_ clip: Clip, paste: Bool = false) {
    guard !GlanceGuard.shared.locked, history.batch(for: clip).writeSelection(to: .general) else {
      NSSound.beep()
      return
    }
    lastChange = NSPasteboard.general.changeCount
    let target = pasteTarget
    panel.orderOut(nil)
    guard paste else { return }
    if let target {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self, lastChange] in
        guard self?.panel.isVisible == false else { return }
        target.pasteIfStillFocused(changeCount: lastChange)
      }
    } else if !AXIsProcessTrusted() && !UserDefaults.standard.bool(forKey: "askedForPasteAccess") {
      UserDefaults.standard.set(true, forKey: "askedForPasteAccess")
      enablePaste()
    }
  }

  /// Copies something Quick Find turned up and pastes it where the keyboard was.
  /// A clip is in the history already, so it isn't saved again.
  @MainActor func use(_ payload: Payload, at target: PasteTarget?, saved: Bool) {
    guard payload.write(to: .general) else { return NSSound.beep() }
    let change = NSPasteboard.general.changeCount
    if saved { lastChange = change }
    guard history.pasteOnReturn, let target else { return ScreenshotController.shared.notify("Copied") }
    target.pasteIfStillFocused(changeCount: change)
  }

  @objc func enablePaste() {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
    _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
  }

  func handle(_ event: NSEvent) -> Bool {
    if GlanceGuard.shared.locked { return false }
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
      guard !event.isARepeat else { return true }
      if editing || history.searchFocused {
        if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        NotificationCenter.default.post(name: .acceptSearch, object: nil)
        return true
      }
      if let clip = history.visible.first(where: { $0.id == history.selected }) { copy(clip, paste: history.pasteOnReturn) }
    case kVK_ANSI_A, kVK_ANSI_C:
      guard !editing, !history.searchFocused, event.modifierFlags.contains(.command) else { return false }
      if event.keyCode == kVK_ANSI_A {
        history.selection.selectAll(history.visible.map(\.id))
      } else if let clip = history.visible.first(where: { $0.id == history.selected }) {
        copy(clip)
      }
    case kVK_LeftArrow, kVK_RightArrow:
      if editing { return false }
      let items = history.visible
      guard !items.isEmpty else { return true }
      let index = items.firstIndex { $0.id == history.selected } ?? 0
      let next = min(items.count - 1, max(0, index + (event.keyCode == kVK_LeftArrow ? -1 : 1)))
      history.select(items[next].id, modifiers: event.modifierFlags.intersection(.shift))
    default: return false
    }
    return true
  }

  @MainActor func applicationWillTerminate(_ notification: Notification) {
    DesktopController.shared.stop(quitting: true)
    NotesController.shared.terminate()
    ShotOptimizer.shared.clean()
    HyperController.shared.terminate()
    CleaningController.shared.stop()
    Dictation.shared.shutdown()
    ExtraBrightness.shared.stop()
    SkyHigh.shared.terminate()
    KeepAwake.shared.terminate()
  }

  @MainActor @objc func shotAction(_ sender: NSMenuItem) {
    let shots = ScreenshotController.shared
    panel.orderOut(nil)
    switch sender.tag {
    case 1: shots.capture(.text)
    case 2: shots.capture(.scroll)
    case 3: ShotRecorder.shared.stop()
    case 4: CaptureShelf.shared.open()
    default:
      shots.tab = sender.tag == 5 ? "Optimize" : "Record"
      suite.open(.screenshot)
    }
  }

  @MainActor @objc func takeScreenshot() {
    panel.orderOut(nil)
    let shots = ScreenshotController.shared
    if shots.busy { shots.cancelCapture() } else { shots.capture(.area) }
  }

  /// The shortcut closes a focused note. A note that is open behind something comes forward.
  @MainActor func toggleNotes() {
    if NotesController.shared.isFocused { NotesController.shared.close() } else { showNotes() }
  }

  @MainActor @objc func showNotes() {
    panel.orderOut(nil)
    suite.hideForQuickNote()
    NotesController.shared.open()
  }

  @MainActor @objc func newReminder() {
    panel.orderOut(nil)
    RemindersController.shared.newReminder()
  }

  @MainActor @objc func toggleFocus() { FocusController.shared.toggle() }

  @MainActor @objc func quickFind() { find.open() }

  @MainActor @objc func openCare() {
    panel.orderOut(nil)
    suite.open(.care)
  }

  @MainActor @objc func openSuite() {
    panel.orderOut(nil)
    suite.open()
  }

  @MainActor @objc func clipboardSettings() {
    panel.orderOut(nil)
    suite.navigation.showPreferences = true
    suite.open(.clipboard)
  }

  @MainActor @objc func clicked() {
    if NSApp.currentEvent?.type == .rightMouseUp {
      menuPanel.close()
      let menu = NSMenu()
      func item(_ title: String, _ action: Selector) {
        menu.addItem(withTitle:title,action:action,keyEquivalent:"").target = self
      }
      let store = UtilityStore.shared
      item("Open Sweetmac",#selector(openSuite))
      item("Quick Find…",#selector(quickFind))
      if store.isEnabled(.screenshot) {
        let shots = ScreenshotController.shared
        item(shots.busy ? "Cancel Capture" : "Take Screenshot…", #selector(takeScreenshot))
        func action(_ title: String, _ tag: Int) {
          item(title, #selector(shotAction(_:)))
          menu.items.last?.tag = tag
        }
        if !shots.busy {
          action("Copy Text or QR Code…", 1)
          action("Scrolling Capture…", 2)
        }
        if ShotRecorder.shared.isActive { action("Stop Recording", 3) }
        else { action("Record Screen…", 6) }
        action("Capture History", 4)
        action("Optimize Images & Videos", 5)
      }
      if store.isEnabled(.reminders) { item("New Reminder", #selector(newReminder)) }
      if store.isEnabled(.focus) {
        item(FocusController.shared.store.clock.running ? "Pause Focus" : "Start Focus", #selector(toggleFocus))
      }
      if store.isEnabled(.notes) { item("Quick Note", #selector(showNotes)) }
      if store.isInstalled(.care) { item("Mac Care",#selector(openCare)) }
      if store.isInstalled(.clipboard) {
        menu.addItem(.separator())
        if store.isEnabled(.clipboard) {
          item("Show Clipboard",#selector(toggle))
          item(history.paused ? "Resume Capture" : "Pause Capture",#selector(pause))
          item("Clear History…",#selector(clear))
          if history.storageError { menu.addItem(withTitle:"Clipboard storage error",action:nil,keyEquivalent:"") }
        }
        item("Clipboard Settings…",#selector(clipboardSettings))
      }
      menu.addItem(.separator())
      item("Settings…",#selector(settings))
      item("Quit Sweetmac",#selector(quit))
      menu.popUp(positioning: nil, at: .zero, in: status.button)
    } else {
      menuPanel.toggle(from: status.button)
    }
  }

  @objc func pause() {
    lastChange = NSPasteboard.general.changeCount
    history.paused.toggle()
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
    guard UtilityStore.shared.isEnabled(.clipboard) else { return }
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
    pasteTarget = PasteTarget.focused()
    let frame = screen.frame
    panel.setFrame(Panel.shelfFrame(on: frame), display: true)
    let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    panel.alphaValue = animate ? 0 : 1
    panel.makeKeyAndOrderFront(nil)
    if animate {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.18
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.animator().alphaValue = 1
      }
    }
    panel.makeFirstResponder(nil)
  }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()

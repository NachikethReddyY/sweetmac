import SwiftUI

extension Notification.Name {
  static let openPage = Notification.Name("Sweetmac.OpenPage")
  static let copySaved = Notification.Name("Sweetmac.CopySaved")
  static let openClipboard = Notification.Name("Sweetmac.OpenClipboard")
  /// The object is the `SuitePage` to show.
  static let openSuitePage = Notification.Name("Sweetmac.OpenSuitePage")
  static let enablePaste = Notification.Name("Sweetmac.EnablePaste")
}

@MainActor final class SuiteWindow: NSObject, NSWindowDelegate {
  let history: History
  let navigation = SuiteNavigation()
  let care = CareModel()
  let converter = ConverterModel()
  private var wheel: ConverterWheel?
  init(history: History) {
    self.history = history
    super.init()
    wheel = ConverterWheel(model: converter)
  }

  /// Made when opened and let go when closed, so its pages take no memory in between.
  private var window: NSWindow?

  private func makeWindow() -> NSWindow {
    let controller = NSHostingController(
      rootView: SuiteView(
        navigation: navigation, history: history, care: care, converter: converter))
    controller.sizingOptions = []
    let window = NSWindow(contentViewController: controller)
    window.contentMinSize = NSSize(width: 820, height: 570)
    window.delegate = self
    window.title = "Sweetmac"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.styleMask = [.fullSizeContentView, .titled, .closable, .miniaturizable, .resizable]
    window.toolbarStyle = .unified
    window.isReleasedWhenClosed = false
    window.setContentSize(NSSize(width: 980, height: 680))
    window.center()
    window.setFrameAutosaveName("SweetmacSuite")
    return window
  }

  func open(_ page: SuitePage? = nil) {
    if let page { navigation.page = page }
    if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    NSApp.unhide(nil)
    let window = window ?? makeWindow()
    self.window = window
    if window.isMiniaturized { window.deminiaturize(nil) }
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }

  /// Shows the Converter page and starts on a file sent from elsewhere.
  func convert(_ file: URL) {
    if converter.busy {
      ScreenshotController.shared.notify("Converter is busy with another file")
    } else {
      converter.start(file)
    }
    open(.converter)
  }

  func hideForQuickNote() {
    // Order out before activating Notes so AppKit cannot raise the suite alongside it.
    window?.orderOut(nil)
    if NSApp.activationPolicy() == .regular { NSApp.setActivationPolicy(.accessory) }
  }

  func windowWillClose(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    // After AppKit has finished closing it.
    DispatchQueue.main.async { [weak self] in
      guard let self, let window, !window.isVisible, !window.isMiniaturized else { return }
      window.setFrameAutosaveName("")
      window.delegate = nil
      window.contentViewController = nil
      self.window = nil
      malloc_zone_pressure_relief(nil, 0)
    }
  }
}

import AppKit
import QuickLookUI
import SwiftUI

/// What Quick Look shows for a folder or archive. It lives here so the app can test it.
open class PeekPreviewController: NSViewController, QLPreviewingController {
  public private(set) var model: PeekModel?
  private lazy var options = PeekOptions()

  open override func loadView() {
    view = NSView(frame: NSRect(x: 0, y: 0, width: 860, height: 560))
    preferredContentSize = view.frame.size
  }

  public func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
    // Quick Look can hand the same controller another file.
    model?.stop()
    let model = PeekModel(url, options: options)
    self.model = model
    view.subviews.forEach { $0.removeFromSuperview() }
    let host = NSHostingView(rootView: PeekView(model: model))
    host.sizingOptions = []
    host.frame = view.bounds
    host.autoresizingMask = [.width, .height]
    view.addSubview(host)
    model.start()
    Task { @MainActor in
      // Come up with something in it, but never make anyone wait for a slow disk.
      for _ in 0..<12 where !model.hasContent { try? await Task.sleep(for: .milliseconds(25)) }
      handler(nil)
    }
  }

  open override func viewDidDisappear() {
    super.viewDidDisappear()
    model?.stop()
  }
}

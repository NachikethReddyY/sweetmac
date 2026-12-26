import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

/// What could be read of the window in front. It only ever lives in memory.
struct SkyScreen {
  var app: String
  var title = ""
  var text = ""
  /// The text came from recognizing a picture, on this Mac.
  var recognized = false
  /// A JPEG, when pictures are sent.
  var picture: Data?
  /// The window in the picture, to draw on.
  var place: SkyPlace?

  /// For the line under a question: what went to Claude.
  var looked: String {
    let parts = [text.isEmpty ? nil : "text", picture == nil ? nil : "a picture"].compactMap { $0 }
    return parts.isEmpty ? "Couldn’t read \(app)" : "Looked at \(parts.joined(separator: " and ")) from \(app)"
  }
}

/// Part of a window, as Accessibility describes it.
protocol SkyNode {
  var role: String { get }
  var subrole: String { get }
  var label: String { get }
  func value() -> String?
  /// Made one at a time, since asking another app about each takes a moment.
  func children() -> AnySequence<Self>
}

/// Collects a window's text without letting a huge one take over.
struct SkyReader {
  var depth = 40
  var count = 2_500
  var seconds = 1.5
  var length = 20_000
  /// The most one element may add, so a long document leaves room for the rest.
  var each = 8_000

  func text(_ root: some SkyNode, clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) -> String {
    let end = clock() + seconds
    var left = count
    var found: [String] = []
    var size = 0

    func more() -> Bool { left > 0 && size < length && clock() < end }
    func visit(_ node: some SkyNode, _ level: Int) {
      left -= 1
      let label = tidy(node.label)
      // A password's value is never asked for, and nothing inside its field is read.
      if node.subrole == kAXSecureTextFieldSubrole || node.role == kAXSecureTextFieldSubrole {
        return add(label.isEmpty ? "(password field)" : "\(label): (password field)")
      }
      if [kAXScrollBarRole, kAXMenuBarRole, kAXMenuRole].contains(node.role) { return }
      let value = tidy(node.value() ?? "")
      add(label.isEmpty || value.isEmpty || value.hasPrefix(label) ? (value.isEmpty ? label : value) : "\(label): \(value)")
      guard level < depth else { return }
      var children = node.children().makeIterator()
      while more(), let child = children.next() { visit(child, level + 1) }
    }
    func tidy(_ text: String) -> String { text.prefix(each).trimmingCharacters(in: .whitespacesAndNewlines) }
    func add(_ line: String) {
      // Buttons and their captions often say the same thing twice.
      guard !line.isEmpty, line != found.last else { return }
      let kept = String(line.prefix(length - size))
      found.append(kept)
      size += kept.count + 1
    }
    visit(root, 0)
    return found.joined(separator: "\n")
  }

  /// For text that arrives in one piece.
  func cut(_ text: String) -> String { String(text.prefix(length)) }
}

/// An element of another app.
struct SkyElement: SkyNode {
  private let element: AXUIElement
  let role: String
  let subrole: String
  let label: String

  init(_ element: AXUIElement) {
    self.element = element
    AXUIElementSetMessagingTimeout(element, 0.25)
    let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
    var values: CFArray?
    AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values)
    let texts = (values as? [Any])?.map { $0 as? String ?? "" } ?? []
    func text(_ index: Int) -> String { texts.indices.contains(index) ? texts[index] : "" }
    role = text(0)
    subrole = text(1)
    label = text(2).isEmpty ? text(3) : text(2)
  }

  func value() -> String? {
    // The visible part of a long document or a terminal, rather than its beginning.
    if role == kAXTextAreaRole, let range = Self.get(element, kAXVisibleCharacterRangeAttribute) {
      var text: CFTypeRef?
      let status = AXUIElementCopyParameterizedAttributeValue(
        element, kAXStringForRangeParameterizedAttribute as CFString, range, &text)
      if status == .success, let text = text as? String, !text.isEmpty { return text }
    }
    return Self.get(element, kAXValueAttribute) as? String
  }

  func children() -> AnySequence<SkyElement> {
    let rows = [kAXTableRole, kAXOutlineRole].contains(role) ? Self.get(element, kAXVisibleRowsAttribute) as? [AXUIElement] : nil
    return AnySequence((rows ?? Self.get(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).lazy.map(SkyElement.init))
  }

  static func get(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
  }

  /// The window an app is working in.
  static func window(of pid: pid_t) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.25)
    for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
      guard let found = get(app, name), CFGetTypeID(found) == AXUIElementGetTypeID() else { continue }
      let window = found as! AXUIElement
      // With the screen locked, macOS gives the app itself in place of its window.
      if get(window, kAXRoleAttribute) as? String != kAXApplicationRole { return window }
    }
    return nil
  }

  static func frame(_ window: AXUIElement) -> CGRect? {
    guard let at = get(window, kAXPositionAttribute), let size = get(window, kAXSizeAttribute),
      CFGetTypeID(at) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
    else { return nil }
    var frame = CGRect.zero
    guard AXValueGetValue(at as! AXValue, .cgPoint, &frame.origin), AXValueGetValue(size as! AXValue, .cgSize, &frame.size)
    else { return nil }
    return frame
  }
}

/// Reads one window. Everything slow happens away from the main thread.
enum SkyLook {
  /// Less text than this from Accessibility, and the picture is read too.
  static let little = 200
  static let side = 1568

  /// The app in front, or the one behind Sweetmac when that is in front itself.
  static func front() -> NSRunningApplication? {
    if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() { return app }
    return windows().lazy.filter { $0.pid != getpid() }
      .compactMap { NSRunningApplication(processIdentifier: $0.pid) }.first { $0.activationPolicy == .regular }
  }

  static func read(_ app: NSRunningApplication, picture: Bool) async -> SkyScreen {
    let pid = app.processIdentifier
    let name = app.localizedName ?? "this app"
    return await Task.detached(priority: .userInitiated) {
      var screen = SkyScreen(app: name)
      guard pid != getpid() else { return screen }
      var frame: CGRect?
      if AXIsProcessTrusted(), let window = SkyElement.window(of: pid) {
        frame = SkyElement.frame(window)
        screen.title = SkyElement.get(window, kAXTitleAttribute) as? String ?? ""
        screen.text = SkyReader().text(SkyElement(window))
      }
      let little = screen.text.count < Self.little
      guard picture || little, !Task.isCancelled, let image = await capture(pid, frame: frame) else { return screen }
      if screen.title.isEmpty { screen.title = image.title }
      if little, let words = try? ShotRecognition.read(image.pixels, codes: false), words.count > screen.text.count {
        screen.text = SkyReader().cut(words)
        screen.recognized = true
      }
      if picture {
        screen.picture = jpeg(image.pixels)
        screen.place = image.place
      }
      return screen
    }.value
  }

  /// Ordinary windows on screen, front to back.
  private static func windows() -> [(id: CGWindowID, pid: pid_t, frame: CGRect)] {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[CFString: Any]] ?? []
    return list.compactMap { info in
      guard info[kCGWindowLayer] as? Int == 0, info[kCGWindowAlpha] as? Double ?? 1 > 0,
        let id = info[kCGWindowNumber] as? CGWindowID, let pid = info[kCGWindowOwnerPID] as? pid_t,
        let bounds = info[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
        frame.width > 40, frame.height > 40
      else { return nil }
      return (id, pid, frame)
    }
  }

  /// One picture of one window, so nothing else on the screen is in it.
  private static func capture(_ pid: pid_t, frame: CGRect?) async -> (pixels: CGImage, title: String, place: SkyPlace)? {
    let own = windows().filter { $0.pid == pid }
    let same = own.first { window in
      frame.map { abs($0.minX - window.frame.minX) < 3 && abs($0.minY - window.frame.minY) < 3
        && abs($0.width - window.frame.width) < 3 && abs($0.height - window.frame.height) < 3 } ?? false
    }
    guard CGPreflightScreenCaptureAccess(), let id = (same ?? own.first)?.id,
      let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
      let window = content.windows.first(where: { $0.windowID == id })
    else { return nil }
    let setup = SCStreamConfiguration()
    // Sharp enough to recognize small text. What is sent is made smaller.
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let size = fit(window.frame.size, scale: CGFloat(filter.pointPixelScale), side: side * 2)
    setup.width = size.width
    setup.height = size.height
    setup.showsCursor = false
    // Only the window itself, so a place in the picture is a place in the window.
    setup.ignoreShadowsSingleWindow = true
    guard let pixels = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: setup) else { return nil }
    return (pixels, window.title ?? "", SkyPlace(window: id, pid: pid, frame: window.frame))
  }

  static func fit(_ size: CGSize, scale: CGFloat = 1, side: Int = side) -> (width: Int, height: Int) {
    let scale = min(scale, CGFloat(side) / max(size.width, size.height, 1))
    return (max(1, Int((size.width * scale).rounded())), max(1, Int((size.height * scale).rounded())))
  }

  static func jpeg(_ pixels: CGImage) -> Data? {
    let size = fit(CGSize(width: pixels.width, height: pixels.height))
    guard let context = CGContext(
      data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    let area = CGRect(x: 0, y: 0, width: size.width, height: size.height)
    // Rounded corners are clear, and a JPEG would make them black.
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(area)
    context.interpolationQuality = .high
    context.draw(pixels, in: area)
    let data = NSMutableData()
    guard let small = context.makeImage(),
      let file = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(file, small, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    return CGImageDestinationFinalize(file) ? data as Data : nil
  }
}

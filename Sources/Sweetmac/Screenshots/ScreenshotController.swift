import Combine
import SwiftUI
import Vision

@MainActor final class ScreenshotController: NSObject, ObservableObject, NSWindowDelegate {
  static let shared = ScreenshotController()
  @Published private(set) var busy = false
  private var observation: AnyCancellable?
  private var process: Process?
  private var pendingCapture: Task<Void, Never>?
  private var previews: [(id: UUID, panel: NSPanel)] = []
  private var toast: NSPanel?
  @Published var tab = "Capture"
  @Published var reading = false
  private var windows: [NSWindow] = []
  private var copyPreview: UUID?
  private var captureOrigin: NSRunningApplication?
  private var recognition: Task<Void, Never>?

  func observe() {
    observation = UtilityStore.shared.$installations.map {
      $0["screenshot"] == InstallationState.enabled.rawValue
    }.removeDuplicates().sink { [weak self] enabled in
      guard let self else { return }
      ShotOptimizer.shared.configure(enabled)
      ShotShortcuts.shared.setEnabled(enabled)
      if !enabled {
        ShotRecorder.shared.stop()
        CaptureShelf.shared.close()
        cancelReading()
        toast?.close()
        cancelCapture()
        for entry in previews { dismiss(entry.id) }
        for window in windows { window.close() }
      }
    }
  }

  /// Runs a global shortcut. Any capture shortcut also cancels a capture in progress.
  func run(_ command: ShotCommand) {
    if command == .launcher {
      tab = "Capture"
      openPage()
    } else if command == .history {
      if !busy { CaptureShelf.shared.toggle() }
    } else if let mode = command.mode {
      if busy { cancelCapture() } else { capture(mode) }
    } else if ShotRecorder.shared.isActive {
      ShotRecorder.shared.stop()
    } else if UtilityStore.shared.isEnabled(.screenshot), !busy {
      ShotRecorder.shared.start(onRecorded: recorded)
    }
  }

  /// Set by the app, which owns the main window.
  var openPage: () -> Void = {}
  func showSettings() {
    tab = "Settings"
    openPage()
  }

  func cancelCapture() {
    ShotScroll.shared.cancel()
    DesktopCover.shared.hide()
    pendingCapture?.cancel()
    pendingCapture = nil
    if process?.isRunning == true { process?.terminate() }
    process = nil
    busy = false
    arrange()
  }

  func openImage() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    guard let image = NSImage(contentsOf: url), image.isValid else {
      showError("Couldn’t open image", "Choose another image and try again.")
      return
    }
    ShotOptimizer.shared.add(url)
    openEditor(image)
  }

  func capture(_ mode: ShotMode, hiding window: NSWindow? = nil) {
    guard UtilityStore.shared.isEnabled(.screenshot), !busy else { return }
    guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
      let alert = NSAlert()
      alert.messageText = "Allow screen capture"
      alert.informativeText =
        "Enable Sweetmac in Privacy & Security → Screen & System Audio Recording, then reopen Sweetmac if requested."
      alert.addButton(withTitle: "Open Settings")
      alert.addButton(withTitle: "Cancel")
      if alert.runModal() == .alertFirstButtonReturn,
        let url = URL(
          string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
      {
        NSWorkspace.shared.open(url)
      }
      return
    }
    captureOrigin = NSWorkspace.shared.frontmostApplication
    let defaults = UserDefaults.standard
    let delay = max(0, min(10, defaults.integer(forKey: "shotDelay")))
    let command = Process()
    command.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let file = folder.appendingPathComponent("Capture.png")
    command.arguments =
      mode.arguments(
        shadow: defaults.object(forKey: "shotShadow") as? Bool ?? true,
        cursor: defaults.bool(forKey: "shotCursor")) + [file.path]
    process = command
    busy = true
    window?.orderOut(nil)
    CaptureShelf.shared.close()
    ShotCopyKey.shared.stop()
    for entry in previews { entry.panel.orderOut(nil) }
    if defaults.bool(forKey: "shotHideDesktop") { DesktopCover.shared.show() }
    pendingCapture = Task {
      // Let WindowServer remove the launcher and preview before taking the picture.
      try? await Task.sleep(for: .milliseconds(180 + delay * 1000))
      guard process === command else {
        window?.makeKeyAndOrderFront(nil)
        return
      }
      defer {
        try? FileManager.default.removeItem(at: folder)
        if process === command {
          DesktopCover.shared.hide()
          busy = false
          process = nil
          pendingCapture = nil
        }
      }
      do {
        if mode == .scroll {
          let result: NSImage? = await withCheckedContinuation { continuation in
            ShotScroll.shared.start { continuation.resume(returning: $0) }
          }
          if let result, process === command {
            accept(result, data: try Self.png(result), mode: mode)
            window?.orderBack(nil)
          } else {
            window?.makeKeyAndOrderFront(nil)
            arrange()
          }
          return
        }
        try FileManager.default.createDirectory(
          at: folder, withIntermediateDirectories: false,
          attributes: [.posixPermissions: 0o700])
        try await withCheckedThrowingContinuation {
          (continuation: CheckedContinuation<Void, Error>) in
          command.terminationHandler = { _ in continuation.resume() }
          do { try command.run() } catch { continuation.resume(throwing: error) }
        }
        guard process === command else {
          window?.makeKeyAndOrderFront(nil)
          return
        }
        if mode != .display && !FileManager.default.fileExists(atPath: file.path) {
          // The interactive picker exits without a file on Escape.
          arrange()
          window?.makeKeyAndOrderFront(nil)
          return
        }
        let data = try Data(contentsOf: file)
        guard let image = NSImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
        if mode == .text {
          arrange()
          readImage(image)
        } else { accept(image, data: data, mode: mode) }
        if let window { window.orderBack(nil) }
      } catch {
        window?.makeKeyAndOrderFront(nil)
        arrange()
        showError("Couldn’t take screenshot", error.localizedDescription)
      }
    }
  }

  func dismiss(_ id: UUID) {
    if id == copyPreview { ShotCopyKey.shared.stop() }
    previews.first { $0.id == id }?.panel.close()
    previews.removeAll { $0.id == id }
    arrange()
  }

  func arrange() {
    guard let bounds = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame else { return }
    var y = bounds.minY + 16
    for entry in previews {
      let panel = entry.panel
      let x = UserDefaults.standard.bool(forKey: "shotRight") ? bounds.maxX - panel.frame.width - 16 : bounds.minX + 16
      panel.setFrameOrigin(NSPoint(x: x, y: y))
      panel.orderFrontRegardless()
      y += panel.frame.height + 10
    }
  }

  private func accept(_ image: NSImage, data: Data, mode: ShotMode) {
    var job: ShotJob?
    do {
      let file = try CaptureArchive.shared.archive(data, kind: mode.rawValue)
      job = ShotOptimizer.shared.add(file)
    } catch { showError("Couldn’t add to History", error.localizedDescription) }
    switch UserDefaults.standard.string(forKey: "shotAfter") {
    case "Edit": arrange(); openEditor(image, returningTo: captureOrigin)
    case "Copy": arrange(); if copy(image) { notify("Image copied") }
    case "Pin": arrange(); pin(image)
    default:
      let id = present(image, job: job)
      copyWithKey(image, preview: id)
    }
  }

  /// ⌘C copies the new capture until you click elsewhere. See `ShotCopyKey`.
  private func copyWithKey(_ image: NSImage, preview id: UUID) {
    copyPreview = id
    ShotCopyKey.shared.start(
      card: { [weak self] in self?.previews.first { $0.id == id }?.panel.frame },
      copy: { [weak self] in
        guard let self, copy(image) else { return }
        dismiss(id)
        notify("Image copied")
      })
  }

  @discardableResult func present(_ image: NSImage, job: ShotJob? = nil) -> UUID {
    let id = UUID()
    presentCard(id: id, view: ShotPreview(image: image, controller: self, id: id, job: job))
    return id
  }

  private func presentCard(id: UUID, view: some View) {
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.isMovableByWindowBackground = true
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let host = NSHostingView(rootView: view)
    panel.contentView = host
    panel.setContentSize(host.fittingSize)
    previews.insert((id, panel), at: 0)
    let limit = max(1, min(3, Int(((NSScreen.main?.visibleFrame.height ?? 700) - 32) / (panel.frame.height + 10))))
    while previews.count > limit { previews.removeLast().panel.close() }
    arrange()
  }

  func withImage(_ url: URL, action: (NSImage) -> Void) {
    guard let image = NSImage(contentsOf: url), image.isValid else {
      showError("Couldn’t open capture", "The original may have moved.")
      return
    }
    action(image)
  }

  func restore(_ file: ShotFile, quick: Bool = false) {
    if file.movie { studio(file.url); return }
    withImage(file.url) { image in
      if quick { present(image, job: ShotOptimizer.shared.add(file.url)) }
      else { openEditor(image) }
    }
  }

  func recorded(_ temporary: URL) {
    archiveMovie(temporary) { file in
      let id = UUID()
      presentCard(id: id, view: ShotRecordingPreview(
        file: ShotFile(url: file, date: .now), id: id,
        open: { [weak self] in self?.dismiss(id); self?.studio(file) },
        close: { [weak self] in self?.dismiss(id) }))
    }
  }

  func recordedGIF(_ temporary: URL) {
    archiveMovie(temporary) { file in
      Task {
        do {
          let source = try await ShotVideoSource.load(file)
          guard source.duration <= ShotVideoExport.longestGIF else {
            studio(file)
            notify("Trim the recording to 60 seconds to export a GIF")
            return
          }
          let output = file.deletingPathExtension().appendingPathExtension("gif")
          notify("Making GIF…")
          try await ShotVideoExport.write(
            source, ShotVideoEdit(end: source.duration), as: .gif, longest: 960, to: output, progress: { _ in })
          NSWorkspace.shared.activateFileViewerSelecting([output])
        } catch {
          showError("Couldn’t make GIF", error.localizedDescription)
          studio(file)
        }
      }
    }
  }

  func imported(_ temporary: URL) {
    archiveMovie(temporary, then: studio)
  }

  private func archiveMovie(_ temporary: URL, then present: (URL) -> Void) {
    do {
      let file = try CaptureArchive.shared.archiveMovie(temporary)
      if UtilityStore.shared.isEnabled(.screenshot) {
        present(file)
      }
    } catch {
      showError("Couldn’t archive recording", "Your video is at " + temporary.path)
      NSWorkspace.shared.activateFileViewerSelecting([temporary])
    }
  }

  func studio(_ url: URL) {
    open(ShotStudio(url: url), size: NSSize(width: 1180, height: 800), pinned: false, title: "Studio")
  }

  func windowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    windows.removeAll { $0 === window }
    DispatchQueue.main.async {
      window.contentViewController = nil
      malloc_zone_pressure_relief(nil, 0)
    }
  }

  private func open<Content: View>(_ view: Content, size: NSSize, pinned: Bool, title: String = "Edit Screenshot") {
    let controller = NSHostingController(rootView: view)
    controller.sizingOptions = []
    let window = NSWindow(contentViewController: controller)
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
    window.isReleasedWhenClosed = false
    window.title = pinned ? "Pinned Screenshot" : title
    if !pinned && title == "Edit Screenshot" { window.titleVisibility = .hidden }
    window.contentMinSize =
      pinned ? NSSize(width: 100, height: 60) : NSSize(width: 780, height: 420)
    window.setContentSize(size)
    if pinned {
      window.level = .floating
      window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      window.isMovableByWindowBackground = true
    }
    window.delegate = self
    windows.append(window)
    window.center()
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }

  func openEditor(_ image: NSImage, returningTo origin: NSRunningApplication? = nil) {
    let previous = origin ?? NSWorkspace.shared.frontmostApplication
    let editor = ShotEditor(
      image: image,
      onCopy: { [weak self] in
        guard let self, copy($0) else { return false }
        notify("Image copied")
        return true
      },
      onSave: { [weak self] in self?.saveOptimized($0) }, onPin: { [weak self] in self?.pin($0) },
      onCopyAndClose: {
        if let previous, previous.processIdentifier != ProcessInfo.processInfo.processIdentifier {
          previous.activate()
        }
      })
    let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    open(
      editor,
      size: Self.editorSize(image.size, on: screen?.visibleFrame.size ?? NSSize(width: 1440, height: 900)),
      pinned: false)
  }

  /// A window that shows the capture at actual size when the screen has room for it.
  static func editorSize(_ image: NSSize, on screen: NSSize) -> NSSize {
    // The bars above and below the canvas, and the margin around the picture.
    let chrome = NSSize(width: 56, height: 111 + 56)
    return NSSize(
      width: max(820, min(image.width + chrome.width, screen.width * 0.9)).rounded(),
      height: max(500, min(image.height + chrome.height, screen.height * 0.9)).rounded())
  }

  func pin(_ image: NSImage) {
    let scale = min(1, 480 / image.size.width, 360 / image.size.height)
    open(
      PinnedShot(image: image),
      size: NSSize(width: image.size.width * scale, height: image.size.height * scale), pinned: true
    )
  }

  static func png(_ image: NSImage) throws -> Data {
    guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let data = NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:])
    else { throw CocoaError(.fileWriteUnknown) }
    return data
  }

  @discardableResult func copy(_ image: NSImage) -> Bool {
    let board = NSPasteboard.general
    var png = try? Self.png(image)
    if !UserDefaults.standard.bool(forKey: "shotSkipOptimize"), let original = png,
      let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
      pixels.bitsPerComponent == 8, pixels.width <= 4096, pixels.height <= 4096,
      pixels.alphaInfo == .none || pixels.alphaInfo == .noneSkipLast || pixels.alphaInfo == .noneSkipFirst,
      let compact = try? PNGOptimizer.palette(pixels, dpi: 72 * CGFloat(pixels.width) / max(1, image.size.width), lossless: true),
      compact.count < original.count
    {
      png = compact
    }
    board.clearContents()
    if !(png.map { board.setData($0, forType: .png) } ?? board.writeObjects([image])) {
      showError("Couldn’t copy screenshot", "Try saving a PNG instead.")
      return false
    }
    return true
  }

  private static var newName: String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    return "Screenshot " + format.string(from: Date())
  }

  /// Where Save puts files. Nil means ask every time.
  static func saveFolder(_ setting: String) -> URL? {
    switch setting {
    case "ask": nil
    case "": FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
    default: URL(fileURLWithPath: setting, isDirectory: true)
    }
  }

  /// Copies a file under the first free name.
  static func place(_ file: URL, in folder: URL, name: String) throws -> URL {
    let ext = file.pathExtension
    var number = 1
    while true {
      let url = folder.appendingPathComponent(
        name + (number == 1 ? "" : " \(number)") + "." + ext)
      if FileManager.default.fileExists(atPath: url.path) {
        number += 1
        continue
      }
      ShotOptimizer.shared.ignore(url)
      try FileManager.default.copyItem(at: file, to: url)
      return url
    }
  }

  /// Saves once optimization ends. Cancel keeps the original file.
  func save(_ job: ShotJob, reveal: Bool = false, finished: @escaping () -> Void = {}) {
    if job.pending { notify("Optimizing…", cancel: { job.revert() }) }
    Task {
      if job.pending { for await pending in job.$pending.values where !pending { break } }
      toast?.close()
      guard let folder = Self.saveFolder(UserDefaults.standard.string(forKey: "shotSaveFolder") ?? "")
      else {
        if let file = job.save(), reveal { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        return
      }
      do {
        let file = try Self.place(job.current, in: folder, name: Self.newName)
        if reveal { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        notify("Saved to " + FileManager.default.displayName(atPath: folder.path))
        finished()
      } catch { showError("Couldn’t save screenshot", error.localizedDescription) }
    }
  }

  func optimizeClipboardImage(_ data: Data) {
    do {
      guard let image = NSImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
      let source = try ShotOptimizer.shared.stage(Self.png(image), name: Self.newName)
      guard let job = ShotOptimizer.shared.add(source, manual: true) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      save(job, reveal: true)
    } catch {
      showError("Couldn’t optimize image", error.localizedDescription)
    }
  }

  /// Saves an image without a job, as when auto-optimize is off.
  func saveNow(_ image: NSImage) {
    guard let folder = Self.saveFolder(UserDefaults.standard.string(forKey: "shotSaveFolder") ?? "")
    else {
      save(image)
      return
    }
    do {
      let file = try ShotOptimizer.shared.stage(Self.png(image), name: "Screenshot")
      _ = try Self.place(file, in: folder, name: Self.newName)
      notify("Saved to " + FileManager.default.displayName(atPath: folder.path))
    } catch { showError("Couldn’t save screenshot", error.localizedDescription) }
  }

  /// A PNG file for dragging the edited image into another app.
  func dragProvider(_ image: NSImage) -> NSItemProvider {
    if let file = try? ShotOptimizer.shared.stage(Self.png(image), name: Self.newName),
      let provider = NSItemProvider(contentsOf: file)
    {
      return provider
    }
    return NSItemProvider(object: image)
  }

  /// Saves an edited image in the format chosen in Optimize. Cancel keeps the original PNG.
  func saveOptimized(_ image: NSImage) {
    do {
      guard let job = try ShotOptimizer.shared.add(Self.png(image), name: Self.newName) else {
        saveNow(image)
        return
      }
      save(job)
    } catch { showError("Couldn’t save screenshot", error.localizedDescription) }
  }

  func save(_ image: NSImage) {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.png]
    panel.nameFieldStringValue = Self.newName + ".png"
    NSApp.activate(ignoringOtherApps: true)
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do { try Self.png(image).write(to: url, options: .atomic) } catch {
      showError("Couldn’t save screenshot", error.localizedDescription)
    }
  }

  nonisolated static func recognize(_ pixels: CGImage) async throws -> String {
    try ShotRecognition.read(pixels)
  }

  func chooseDocument() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image, .pdf]
    if panel.runModal() == .OK, let url = panel.url { readFile(url) }
  }

  func readFile(_ url: URL) {
    read { try await ShotRecognition.readFile(url) }
  }

  func readImage(_ image: NSImage) {
    guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { notify("Can’t read image"); return }
    read { try await Self.recognize(pixels) }
  }

  func cancelReading() {
    recognition?.cancel()
    recognition = nil
    reading = false
    toast?.close()
  }

  private func read(_ operation: @escaping () async throws -> String) {
    cancelReading()
    reading = true
    notify("Reading text and QR codes…", cancel: { [weak self] in self?.cancelReading() })
    recognition = Task {
      defer { if !Task.isCancelled { reading = false; recognition = nil } }
      do {
        let text = try await operation()
        guard !Task.isCancelled else { return }
        guard !text.isEmpty else { notify("No text or QR code found"); return }
        let board = NSPasteboard.general
        board.clearContents()
        notify(board.setString(text, forType: .string) ? "Copied to clipboard" : "Copy failed")
      } catch { if !Task.isCancelled { notify("Couldn’t read document") } }
    }
  }

  func notify(_ text: String, cancel: (() -> Void)? = nil) {
    toast?.close()
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
    let host = NSHostingView(rootView: HStack {
      Text(text)
      if let cancel { Button("Cancel", action: cancel) }
    }.padding(12).background(.regularMaterial, in: Capsule()))
    panel.contentView = host
    panel.setContentSize(host.fittingSize)
    if let frame = NSScreen.main?.visibleFrame {
      panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + 40))
    }
    panel.orderFrontRegardless()
    toast = panel
    if cancel == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { panel.close() } }
  }

  private func showError(_ title: String, _ detail: String) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.runModal()
  }

}


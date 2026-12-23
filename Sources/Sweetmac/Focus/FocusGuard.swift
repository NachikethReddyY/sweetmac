import SwiftUI

/// Keeps chosen apps and websites out of the way while a focus session runs.
@MainActor final class FocusGuard {
  /// Browsers whose front tab can be asked for its address. Firefox has no way to ask.
  nonisolated static let browsers: Set<String> = [
    "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome",
    "com.google.Chrome.canary", "com.brave.Browser", "com.microsoft.edgemac",
    "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "com.ardia.browser",
  ]

  /// Turns what someone types, such as https://www.YouTube.com/feed, into youtube.com.
  nonisolated static func domain(_ text: String) -> String? {
    var value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if !value.contains("://") { value = "https://" + value }
    guard var host = URL(string: value)?.host() else { return nil }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    return host.contains(".") && !host.hasSuffix(".") ? host : nil
  }

  /// A blocked domain covers its subdomains, but not other sites whose names end the same way.
  nonisolated static func blockedDomain(for address: String, in domains: [String]) -> String? {
    guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()),
      let host = url.host()?.lowercased()
    else { return nil }
    return domains.first { host == $0 || host.hasSuffix("." + $0) }
  }

  private(set) var apps: Set<String> = []
  private(set) var domains: [String] = []
  /// Called when the browser refuses to say which page it is showing.
  var denied: (Bool) -> Void = { _ in }
  var pause: () -> Void = {}

  private var watching = false
  private var observer: NSObjectProtocol?
  private var checking = false
  private var covers: [Panel] = []
  private var covered: String?
  private var notice: Panel?
  private var noticeExpiry: DispatchWorkItem?

  func update(active: Bool, apps: Set<String>, domains: [String]) {
    self.apps = apps
    self.domains = domains
    let on = active && !(apps.isEmpty && domains.isEmpty)
    guard on != watching else { return }
    watching = on
    if on {
      observer = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
      check()
    } else {
      if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
      observer = nil
      uncover()
      dismissNotice()
    }
  }

  /// Run every couple of seconds, since a browser doesn't announce a new page.
  func check() {
    guard watching, let front = NSWorkspace.shared.frontmostApplication,
      let id = front.bundleIdentifier
    else { return }
    if apps.contains(id) {
      uncover()
      front.hide()
      announce("\(front.localizedName ?? "That app") can wait until your break.")
      return
    }
    guard Self.browsers.contains(id), !domains.isEmpty else {
      // Clicking a button on the cover must not take it away.
      if id != Bundle.main.bundleIdentifier { uncover() }
      return
    }
    guard !checking else { return }
    checking = true
    let tab = id.hasPrefix("com.apple.Safari") ? "current tab" : "active tab"
    Self.script("tell application id \"\(id)\" to get URL of \(tab) of front window") {
      [weak self] address, refused in
      guard let self else { return }
      checking = false
      denied(refused)
      guard watching, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == id else { return }
      if let address, let site = Self.blockedDomain(for: address, in: domains) {
        cover(site, browser: id)
      } else {
        uncover()
      }
    }
  }

  nonisolated static func script(
    _ source: String, _ done: @escaping @MainActor (String?, Bool) -> Void
  ) {
    DispatchQueue.global(qos: .userInitiated).async {
      let process = Process()
      let output = Pipe(), errors = Pipe()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
      process.arguments = ["-e", source]
      process.standardOutput = output
      process.standardError = errors
      var address: String?
      var refused = false
      if (try? process.run()) != nil {
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let problem = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 0 {
          address = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
          // errAEEventNotPermitted
          refused = String(decoding: problem, as: UTF8.self).contains("-1743")
        }
      }
      DispatchQueue.main.async { [address, refused] in MainActor.assumeIsolated { done(address, refused) } }
    }
  }

  // MARK: Panels

  /// Covers the page without touching it. The browser keeps the keyboard, so ⌘W still works.
  private func cover(_ site: String, browser: String) {
    guard covered != site else { return }
    uncover()
    covered = site
    for screen in NSScreen.screens {
      let panel = panel(screen.frame, level: .floating)
      panel.contentView = FirstClickHostingView(
        rootView: FocusCover(
          site: site,
          close: { [weak self] in
            let tab = browser.hasPrefix("com.apple.Safari") ? "current tab" : "active tab"
            Self.script("tell application id \"\(browser)\" to close \(tab) of front window") { _, _ in
              self?.check()
            }
          },
          pause: { [weak self] in self?.pause() }))
      panel.setFrame(screen.frame, display: true)
      panel.orderFrontRegardless()
      covers.append(panel)
    }
  }

  private func uncover() {
    covers.forEach { $0.orderOut(nil) }
    covers = []
    covered = nil
  }

  private func announce(_ text: String) {
    dismissNotice()
    let host = NSHostingView(
      rootView: Label(text, systemImage: "shield.lefthalf.filled")
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 14).padding(.vertical, 10)
        .widgetGlass(Capsule()).padding(10))
    let size = host.fittingSize
    let screen = NSScreen.main?.visibleFrame ?? .zero
    let frame = NSRect(
      x: screen.midX - size.width / 2, y: screen.maxY - size.height, width: size.width,
      height: size.height)
    let panel = panel(frame, level: .statusBar)
    panel.ignoresMouseEvents = true
    panel.contentView = host
    panel.orderFrontRegardless()
    notice = panel
    let expiry = DispatchWorkItem { [weak self] in self?.dismissNotice() }
    noticeExpiry = expiry
    DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: expiry)
  }

  private func dismissNotice() {
    noticeExpiry?.cancel()
    notice?.orderOut(nil)
    notice = nil
  }

  private func panel(_ frame: NSRect, level: NSWindow.Level) -> Panel {
    let panel = Panel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = level
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    return panel
  }
}

struct FocusCover: View {
  let site: String
  let close: () -> Void
  let pause: () -> Void

  var body: some View {
    ZStack {
      Rectangle().fill(.ultraThickMaterial)
      Color.black.opacity(0.5)
      VStack(spacing: 14) {
        Image(systemName: "shield.lefthalf.filled").font(.system(size: 52))
          .foregroundStyle(FocusStyle.tint.gradient).accessibilityHidden(true)
        Text("\(site) can wait").font(.system(size: 40, weight: .bold))
        Text("You’re in a focus session.").font(.title3).foregroundStyle(.secondary)
        HStack(spacing: 14) {
          Button("Pause Focus", action: pause).secondaryAction()
          Button("Close Tab", action: close).primaryAction()
        }.controlSize(.extraLarge).padding(.top, 14)
      }.padding(40)
    }
    .environment(\.colorScheme, .dark)
    .environment(\.controlActiveState, .key)
    .ignoresSafeArea()
  }
}

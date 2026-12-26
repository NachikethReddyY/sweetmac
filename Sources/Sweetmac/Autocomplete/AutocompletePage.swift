import FoundationModels
import SwiftUI

struct AutocompletePage: View {
  @ObservedObject private var complete = AutocompleteController.shared
  @State private var picking = false
  @State private var trusted = AXIsProcessTrusted()

  var body: some View {
    Form {
      if let problem = Self.modelProblem {
        Section { Label(problem, systemImage: "exclamationmark.triangle") }
      }
      if !trusted {
        Section {
          LabeledContent("Completing in other apps needs Accessibility") {
            Button("Allow…") { Permission.accessibility.request { complete.start() } }
          }
        }
      }
      Section {
        TryField().frame(height: 90)
      } header: {
        Text("Try it here")
      } footer: {
        Text("Type a few words and pause.")
      }
      Section {
        Picker("Tab accepts", selection: $complete.tabTakesWord) {
          Text("Whole suggestion").tag(false)
          Text("One word").tag(true)
        }
        LabeledContent("→ accepts") { Text(complete.tabTakesWord ? "Whole suggestion" : "One word") }
        LabeledContent("Esc") { Text("Dismisses") }
        Toggle("Pause", isOn: $complete.paused)
      } header: {
        Text("Keys")
      } footer: {
        Text("The keys work as usual when no suggestion is showing.")
      }
      Section {
        ForEach(installed, id: \.id) { app in
          HStack(spacing: 8) {
            Image(nsImage: app.icon).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
            Text(app.name)
            Spacer()
            Button("Remove", systemImage: "minus.circle") { complete.excluded.removeAll { $0 == app.id } }
              .labelStyle(.iconOnly).buttonStyle(.borderless).help("Complete in \(app.name) again")
              .accessibilityLabel("Remove \(app.name)")
          }
        }
        Button("Add App…") { picking = true }
      } header: {
        Text("Never complete in")
      } footer: {
        Text("Password fields are never read. Terminals and password managers start on this list. What you type is read only to suggest the next words, on this Mac, and is not saved.")
      }
    }
    .formStyle(.grouped)
    .fileImporter(isPresented: $picking, allowedContentTypes: [.application], allowsMultipleSelection: true) { result in
      for url in (try? result.get()) ?? [] {
        if let id = Bundle(url: url)?.bundleIdentifier { complete.exclude(id) }
      }
    }
    .fileDialogDefaultDirectory(URL(fileURLWithPath: "/Applications"))
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      trusted = AXIsProcessTrusted()
    }
  }

  private var installed: [(id: String, name: String, icon: NSImage)] {
    complete.excluded.compactMap { id in
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map {
        (id, FileManager.default.displayName(atPath: $0.path), NSWorkspace.shared.icon(forFile: $0.path))
      }
    }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  static var modelProblem: String? {
    guard #available(macOS 26.0, *) else { return "Autocomplete needs macOS 26 or later." }
    switch SystemLanguageModel.default.availability {
    case .available: return nil
    case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings."
    case .unavailable(.deviceNotEligible): return "This Mac does not support Apple Intelligence."
    default: return "Apple’s model is still downloading."
    }
  }
}

/// A text view that completes itself, so the page works before any permission is given.
final class TryTextView: NSTextView, CompletionSource {
  var engine: CompletionEngine?

  func read(allowing: (String?) -> Bool) -> CompletionContext? {
    guard window?.firstResponder === self, !hasMarkedText() else { return nil }
    let range = selectedRange(), text = string as NSString
    var context = CompletionContext(before: text.substring(to: range.location))
    context.after = text.substring(from: NSMaxRange(range))
    context.hasSelection = range.length > 0
    context.caret = firstRect(forCharacterRange: NSRange(location: range.location, length: 0), actualRange: nil)
    return context
  }

  override func keyDown(with event: NSEvent) {
    guard let engine, !hasMarkedText() else { return super.keyDown(with: event) }
    let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
    let key = CompletionKey(code: Int(event.keyCode), flags: flags, characters: event.characters ?? "")
    // The view takes the key first, so the engine reads the text with it in.
    switch key {
    case .text, .delete, .other: super.keyDown(with: event)
    case .tab, .rightArrow, .escape: break
    }
    if !key.apply(to: engine, tabTakesWord: AutocompleteController.shared.tabTakesWord),
       key == .tab || key == .rightArrow || key == .escape {
      super.keyDown(with: event)
    }
  }

  override func mouseDown(with event: NSEvent) {
    engine?.reset()
    super.mouseDown(with: event)
  }

  override func resignFirstResponder() -> Bool {
    engine?.reset()
    return super.resignFirstResponder()
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    let center = NotificationCenter.default
    center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    if let newWindow {
      center.addObserver(self, selector: #selector(leave), name: NSWindow.didResignKeyNotification, object: newWindow)
    } else {
      engine?.reset()
    }
    super.viewWillMove(toWindow: newWindow)
  }

  /// The ghost text floats on its own, so it has to leave with the window.
  @objc private func leave() { engine?.reset() }
}

private struct TryField: NSViewRepresentable {
  func makeNSView(context: Context) -> NSScrollView {
    let view = TryTextView(frame: .zero)
    view.isRichText = false
    view.drawsBackground = false
    view.font = .systemFont(ofSize: 14)
    view.isVerticallyResizable = true
    view.autoresizingMask = .width
    view.textContainer?.widthTracksTextView = true
    view.setAccessibilityLabel("Try autocomplete")
    view.engine = AutocompleteController.shared.makeEngine(source: view, display: GhostPanel()) { [weak view] text in
      view?.insertText(text, replacementRange: view?.selectedRange() ?? NSRange())
    }
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.documentView = view
    return scroll
  }

  func updateNSView(_ view: NSScrollView, context: Context) {}

  static func dismantleNSView(_ view: NSScrollView, coordinator: ()) {
    let field = view.documentView as? TryTextView
    field?.engine?.reset()
    // The engine holds the view it reads.
    field?.engine = nil
  }
}

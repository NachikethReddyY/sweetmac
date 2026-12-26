import SwiftUI

/// The panel's window. It never activates Sweetmac, and stays while you work in the app behind it.
@MainActor final class SkyPanel {
  static let width: CGFloat = 440
  private let sky: SkyHigh
  private let panel: Panel
  private var keys: Any?

  init(_ sky: SkyHigh) {
    self.sky = sky
    panel = Panel(
      contentRect: CGRect(x: 0, y: 0, width: Self.width, height: 160), styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    let host = FirstClickHostingView(rootView: SkyView(sky: sky, resize: { [weak self] in self?.resize($0) }))
    let size = host.fittingSize
    host.sizingOptions = []
    panel.contentView = host
    // To the side, so it covers less of the window it is about.
    let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    let frame = screen?.visibleFrame ?? .zero
    panel.setFrame(
      CGRect(x: frame.maxX - Self.width - 24, y: frame.maxY - size.height - 24, width: Self.width, height: size.height),
      display: true)
    keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      MainActor.assumeIsolated { self?.handle(event) == true ? nil : event }
    }
  }

  var isKey: Bool { panel.isKeyWindow }

  func show() { panel.makeKeyAndOrderFront(nil) }

  func close() {
    keys.map(NSEvent.removeMonitor)
    keys = nil
    panel.orderOut(nil)
    panel.contentView = nil
  }

  /// Grows downward, and moves up when there is no more room below.
  private func resize(_ size: CGSize) {
    guard size.height > 0, size.height != panel.frame.height else { return }
    var frame = panel.frame
    frame.origin.y = max(frame.maxY - size.height, (panel.screen?.visibleFrame.minY ?? frame.minY) + 8)
    frame.size.height = size.height
    panel.setFrame(frame, display: true)
    panel.invalidateShadow()
  }

  private func handle(_ event: NSEvent) -> Bool {
    guard event.window === panel else { return false }
    let field = panel.firstResponder as? NSTextView
    // The keys belong to an input method while it is composing.
    if field?.hasMarkedText() == true { return false }
    switch event.keyCode {
    case 53: if !event.isARepeat { sky.escape() }
    case 36, 76:
      guard field?.isEditable == true, event.modifierFlags.intersection([.shift, .option, .command]).isEmpty else { return false }
      if !event.isARepeat { sky.ask() }
    default: return false
    }
    return true
  }
}

struct SkyView: View {
  @ObservedObject var sky: SkyHigh
  var resize: (CGSize) -> Void = { _ in }
  @State private var tall: CGFloat = 0
  @FocusState private var typing: Bool

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
    VStack(alignment: .leading, spacing: 0) {
      header
      Divider()
      if !sky.consented {
        consent
      } else {
        if !sky.turns.isEmpty { conversation }
        notices
        if !sky.isBlocked { field }
      }
    }
    .frame(width: SkyPanel.width)
    .fixedSize(horizontal: false, vertical: true)
    .background(.regularMaterial, in: shape)
    .overlay(shape.strokeBorder(.primary.opacity(0.1)))
    .clipShape(shape)
    .onGeometryChange(for: CGSize.self) { $0.size } action: { resize($0) }
    .frame(maxHeight: .infinity, alignment: .top)
    // The panel has the keyboard without the app being active, so draw controls as usable.
    .environment(\.controlActiveState, .key)
  }

  private var header: some View {
    HStack(spacing: 9) {
      if let icon = sky.target?.icon {
        Image(nsImage: icon).resizable().frame(width: 22, height: 22).accessibilityHidden(true)
      } else {
        Image(systemName: "macwindow").foregroundStyle(.secondary).frame(width: 22)
      }
      Text(sky.target.map { "Ask about \($0.name)" } ?? "No window in front").fontWeight(.medium).lineLimit(1)
      Spacer()
      Button(sky.speaksAnswers ? "Mute" : "Speak Answers", systemImage: sky.speaksAnswers ? "speaker.wave.2.fill" : "speaker.slash.fill") {
        sky.speaksAnswers.toggle()
      }
      .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
      .frame(width: 24, height: 24).contentShape(Rectangle()).help(sky.speaksAnswers ? "Mute" : "Speak answers")
      Button("Close", systemImage: "xmark") { sky.close() }
        .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
        .frame(width: 24, height: 24).contentShape(Rectangle()).help("Close")
    }
    .padding(.leading, 14).padding(.trailing, 10).frame(height: 44)
    .background(DragArea())
  }

  // MARK: Before anything is read

  private var consent: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Before you ask").font(.headline).accessibilityAddTraits(.isHeader)
      Text(Self.promise).fixedSize(horizontal: false, vertical: true)
      Text("Apps on your blocked list, such as password managers, are never read.")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("Not Now") { sky.close() }
        Button("Allow") {
          sky.consented = true
          sky.aim(sky.target)
        }.buttonStyle(.borderedProminent)
      }.controlSize(.large).padding(.top, 4)
    }.padding(16)
  }

  static let promise =
    "When you send a question, a picture and the text of the front window go to Anthropic through your own Claude Code account. Nothing is read until you send one, and Sweetmac doesn’t save any of it."

  @ViewBuilder private var notices: some View {
    if sky.listening {
      notice("Listening… let go of the shortcut to ask.", symbol: "mic.fill") {}
    } else if let deaf = sky.deaf {
      notice(deaf, symbol: "mic.slash.fill") {}
    }
    if sky.isBlocked {
      notice("\(sky.target?.name ?? "This app") is on your blocked list, so Sky High doesn’t read it.", symbol: "hand.raised.fill") {
        Button("Blocked Apps…") { NotificationCenter.default.post(name: .openPage, object: SuitePage.skyhigh) }
      }
    } else if let problem = sky.problem {
      notice(problem.message, symbol: "exclamationmark.triangle.fill") {
        if problem == .notInstalled { Button("How to Install") { NSWorkspace.shared.open(SkyAgent.guide) } }
      }
    } else {
      ForEach(sky.missing) { permission in
        notice(
          permission == .screen
            ? "Without Screen Recording, Claude can’t see a picture of the window."
            : "Without Accessibility, Claude can’t read the window’s text directly.", symbol: permission.symbol
        ) { Button("Allow…") { permission.request { sky.checkPermissions() } } }
      }
    }
  }

  private func notice(_ text: String, symbol: String, @ViewBuilder action: () -> some View) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 9) {
      Image(systemName: symbol).foregroundStyle(.orange).frame(width: 18).accessibilityHidden(true)
      Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      action().controlSize(.small)
    }.padding(.horizontal, 14).padding(.vertical, 10)
  }

  // MARK: Conversation

  private var conversation: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          ForEach(sky.turns) { SkyTurnView(turn: $0).id($0.id) }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
      }
      .frame(height: min(max(tall, 60), 400))
      .defaultScrollAnchor(.bottom)
      .onChange(of: sky.turns.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .bottom) } }
    }
    .overlay(alignment: .bottom) { Divider() }
  }

  private var field: some View {
    HStack(alignment: .bottom, spacing: 10) {
      TextField(
        "Question", text: $sky.draft, prompt: Text(sky.turns.isEmpty ? "What does this error mean?" : "Ask a follow-up"),
        axis: .vertical
      )
      .textFieldStyle(.plain).font(.system(size: 15)).lineLimit(1...5).focused($typing).padding(.vertical, 4)
      if sky.isRunning || sky.speaking {
        Button("Stop", systemImage: "stop.circle.fill") { sky.hush() }.help("Stop  esc")
      } else {
        Button("Ask", systemImage: "arrow.up.circle.fill") { sky.ask() }.disabled(!sky.canAsk).help("Ask  ↩")
      }
    }
    .labelStyle(.iconOnly).buttonStyle(.plain)
    .symbolRenderingMode(.hierarchical).imageScale(.large).font(.system(size: 19)).foregroundStyle(.primary)
    .padding(.horizontal, 14).padding(.vertical, 10)
    .onAppear { typing = true }
  }
}

struct SkyTurnView: View {
  let turn: SkyTurn
  @State private var copied = false

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(turn.question).fontWeight(.semibold).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      if !turn.looked.isEmpty { Text(turn.looked).font(.caption).foregroundStyle(.secondary) }
      if !turn.answer.isEmpty {
        Text(Self.styled(turn.answer)).textSelection(.enabled).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
      }
      switch turn.state {
      case .looking: waiting("Looking at the window…")
      case .thinking: waiting("Thinking…")
      case .busy: waiting("Claude is busy. Trying again…")
      case .answering: EmptyView()
      case .stopped: Text("Stopped").font(.callout).foregroundStyle(.secondary)
      case .failed(let problem):
        SkyWarning(problem: problem)
      case .done: EmptyView()
      }
      if !turn.isRunning && !turn.answer.isEmpty {
        HStack(spacing: 14) {
          Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
            copied = Payload.text(turn.answer).write(to: .general)
          }.buttonStyle(.borderless)
          SendToMenu(.text(turn.answer)).menuStyle(.borderlessButton).fixedSize()
        }.font(.callout).foregroundStyle(.secondary)
      }
    }
  }

  private func waiting(_ text: String) -> some View {
    HStack(spacing: 8) {
      ProgressView().controlSize(.small)
      Text(text).foregroundStyle(.secondary)
    }
  }

  /// Bold, italics and code are shown. Links are left as plain words: a page Claude read could have
  /// talked it into making one that carries your screen's text away.
  static func styled(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
    guard var styled = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
    styled.link = nil
    styled.imageURL = nil
    return styled
  }
}

struct SkyWarning: View {
  let problem: SkyProblem

  var body: some View {
    Label {
      Text(problem.message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    } icon: {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
    }
  }
}

/// Moves the panel. Elsewhere a drag selects text.
private struct DragArea: NSViewRepresentable {
  final class Area: NSView {
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
  }
  func makeNSView(context: Context) -> NSView { Area() }
  func updateNSView(_ view: NSView, context: Context) {}
}

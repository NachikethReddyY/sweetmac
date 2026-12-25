import AppKit
import Observation
import SwiftUI

/// The small floating recorder at the bottom of the screen. It never takes
/// keyboard focus, so the app being dictated into stays in front.
@MainActor
final class DictationHUD {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private final class FirstClickView<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    /// Clear space around the pill for its shadow. Clicks pass through it.
    static let margin: CGFloat = 22

    private let controller: DictationController
    private var panel: Panel?
    private var screen: NSScreen?
    private var closed = false
    private var follow: Timer?

    init(controller: DictationController) {
        self.controller = controller
        // Built now, so the first press does not wait for it.
        panel = makePanel()
        observe()
    }

    private func observe() {
        guard !closed else { return }
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.observe() }
            }
        }
    }

    private func update() {
        let phase = controller.phase
        _ = controller.isConnectingMicrophone
        let wanted = phase != .idle && (phase != .recording || controller.isRevealed)
        let armed = controller.cancelArmed
        let placement = controller.settings.value.indicator
        guard wanted else {
            announced = nil
            panel?.orderOut(nil)
            follow?.invalidate()
            follow = nil
            return
        }
        let size = armed ? Self.confirmSize : Self.size(
            phase, handsFree: controller.handsFree, canRetry: controller.canRetry,
            connecting: controller.isConnectingMicrophone
        )
        let panel = panel ?? makePanel()
        self.panel = panel
        if !panel.isVisible { screen = Self.screenUnderMouse }
        announce(phase)
        self.size = size
        place(panel, placement)
        panel.orderFrontRegardless()
        // Keep the Skip button under the pointer while the user moves toward it.
        if placement == .followPointer && phase == .polishing {
            follow?.invalidate()
            follow = nil
        } else {
            startFollowing(placement)
        }
    }

    static let confirmSize = CGSize(width: 232, height: 34)
    private var size = CGSize.zero
    private var announced: String?

    /// The panel never takes focus, so VoiceOver is told what it says.
    private func announce(_ phase: DictationPhase) {
        let text: String? = switch phase {
        case .recording: "Dictation started"
        case .done: "Text inserted"
        case .message(let text): text
        case .recovery(_, let reason): reason
        case .dictionary(let notice): DictationHUDView.title(notice)
        case .idle, .transcribing, .polishing: nil
        }
        guard text != announced else { return }
        announced = text
        guard let text else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    private static var screenUnderMouse: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    /// Moves with the mouse while shown, to another display or beside it.
    private func startFollowing(_ placement: IndicatorPlacement) {
        follow?.invalidate()
        follow = nil
        guard placement != .fixed else { return }
        let interval = placement == .followPointer ? 1.0 / 60 : 0.15
        follow = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible else { return }
                if placement == .followDisplay {
                    let now = Self.screenUnderMouse
                    guard now != self.screen else { return }
                    self.screen = now
                }
                self.place(panel, placement)
            }
        }
    }

    private func place(_ panel: NSPanel, _ placement: IndicatorPlacement) {
        let margin = Self.margin
        var origin: CGPoint
        if placement == .followPointer, let frame = Self.screenUnderMouse?.visibleFrame {
            origin = Self.beside(NSEvent.mouseLocation, size: size, in: frame)
        } else if let frame = (screen ?? NSScreen.main)?.visibleFrame {
            origin = CGPoint(x: frame.midX - size.width / 2, y: frame.minY + 12)
        } else {
            return
        }
        let target = NSRect(
            x: origin.x - margin, y: origin.y - margin,
            width: size.width + margin * 2, height: size.height + margin * 2
        )
        if panel.frame != target { panel.setFrame(target, display: true) }
    }

    /// Just below the pointer, above it near the bottom, always on screen.
    static func beside(_ pointer: CGPoint, size: CGSize, in frame: CGRect) -> CGPoint {
        var y = pointer.y - size.height - 22
        if y < frame.minY + 4 { y = pointer.y + 22 }
        let x = min(max(pointer.x - size.width / 2, frame.minX + 4), frame.maxX - size.width - 4)
        return CGPoint(x: x, y: min(y, frame.maxY - size.height - 4))
    }

    /// The pill's size, without the margin.
    static func size(_ phase: DictationPhase, handsFree: Bool, canRetry: Bool, connecting: Bool = false) -> CGSize {
        switch phase {
        case .idle: .zero
        case .recording: CGSize(width: (handsFree ? 188 : 96) + (connecting ? 40 : 0), height: 34)
        case .transcribing: CGSize(width: 132, height: 34)
        case .polishing: CGSize(width: 174, height: 34)
        case .done: CGSize(width: 34, height: 34)
        case .message(let text): CGSize(width: messageWidth(text, canRetry: canRetry), height: 34)
        case .recovery: CGSize(width: 420, height: 164)
        case .dictionary(let notice):
            CGSize(width: messageWidth(DictationHUDView.title(notice), canRetry: true) + (isSuggestion(notice) ? 28 : 0), height: 34)
        }
    }

    private static func isSuggestion(_ notice: DictionaryNotice) -> Bool {
        if case .suggested = notice { true } else { false }
    }

    private static func messageWidth(_ text: String, canRetry: Bool) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        return min(520, ceil(width) + 52 + (canRetry ? 74 : 0))
    }

    private func makePanel() -> Panel {
        let panel = Panel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        // No pop-in or fade: it appears and goes the moment the key does.
        panel.animationBehavior = .none
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = FirstClickView(rootView: DictationHUDView(controller: controller))
        return panel
    }

    func close() {
        closed = true
        follow?.invalidate()
        panel?.orderOut(nil)
        panel = nil
    }
}

struct DictationHUDView: View {
    let controller: DictationController

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Red while recording speech, purple while recording an editing instruction.
    private var accent: Color { controller.isEditing ? .purple : .red }

    var body: some View {
        content
            .padding(DictationHUD.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var content: some View {
        switch controller.phase {
        case .recording, .transcribing, .polishing:
            if controller.cancelArmed { confirmCancel } else { normal }
        default:
            normal
        }
    }

    private var confirmCancel: some View {
        pill {
            Text("Press Esc again to discard")
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity)
            round("trash", "Discard the dictation", fill: .red) { controller.cancel() }
        }
    }

    @ViewBuilder
    private var normal: some View {
        switch controller.phase {
        case .idle:
            Color.clear
        case .recording:
            pill { recording }
        case .transcribing:
            pill { working("Transcribing") }
        case .polishing:
            pill {
                working("Polishing")
                if !controller.isEditing {
                    capsuleButton("Skip", action: controller.skipPolishing)
                        .accessibilityLabel("Skip polishing and insert text")
                }
            }
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.green)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(LiquidGlass(shape: Circle()))
                .accessibilityLabel("Text inserted")
        case .message(let text):
            pill {
                Image(systemName: controller.messageSymbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
                Text(text)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                if controller.canRetry {
                    Button("Retry") { controller.retry() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(.white.opacity(0.18), in: Capsule())
                        .help("Transcribe the recording anyway")
                }
            }
            .contentShape(Capsule())
            .onTapGesture { controller.dismiss() }
        case .recovery(let text, let reason):
            recovery(text: text, reason: reason)
        case .dictionary(let notice):
            dictionary(notice)
        }
    }

    static func title(_ notice: DictionaryNotice) -> String {
        func names(_ changes: [DictionaryChange]) -> String {
            changes.count == 1 ? "“\(changes[0].correction.corrected)”" : "\(changes.count) words"
        }
        return switch notice {
        case .added(let changes): "Added \(names(changes)) to dictionary"
        case .removed(let changes): "Removed \(names(changes))"
        case .suggested(let correction): "Add “\(correction.corrected)” to dictionary?"
        }
    }

    private func dictionary(_ notice: DictionaryNotice) -> some View {
        pill {
            Image(systemName: "character.book.closed")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.blue)
                .padding(.leading, 6)
            Text(Self.title(notice))
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            switch notice {
            case .added(let changes):
                capsuleButton("Undo") { controller.undoDictionary(changes) }
            case .removed(let changes):
                capsuleButton("Redo") { controller.redoDictionary(changes) }
            case .suggested(let correction):
                capsuleButton("Add") { controller.acceptSuggestion(correction) }
                round("xmark", "Not now", fill: .white.opacity(0.16)) { controller.dismiss() }
            }
        }
    }

    private func capsuleButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(.white.opacity(0.18), in: Capsule())
    }

    private func pill(@ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 8) { content() }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(LiquidGlass(shape: Capsule()))
    }

    @ViewBuilder
    private var recording: some View {
        if controller.handsFree {
            round("xmark", "Cancel dictation", fill: .white.opacity(0.16)) { controller.requestCancel() }
        } else {
            // A shape as well as a color says which kind of recording this is.
            Image(systemName: controller.isEditing ? "wand.and.stars" : "circle.fill")
                .font(.system(size: controller.isEditing ? 10 : 7, weight: .bold))
                .foregroundStyle(accent)
                .frame(width: 10)
                .padding(.leading, 5)
                .accessibilityLabel(controller.isEditing ? "Editing by voice" : "Recording")
        }
        if controller.isConnectingMicrophone {
            Text("Connecting…")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
                .frame(maxWidth: .infinity)
        } else {
            HStack(spacing: 2) {
                ForEach(Array(Self.centred(controller.levels).enumerated()), id: \.offset) { _, level in
                    Capsule()
                        .fill(.white.opacity(0.55 + Double(level) * 0.45))
                        .frame(width: 2.5, height: 3 + CGFloat(level) * 16)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement()
            .accessibilityLabel("Listening, style \(controller.styleName)")
        }
        if controller.handsFree {
            Text(Duration.seconds(Int(controller.elapsed)).formatted(.time(pattern: .minuteSecond)))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
            round("stop.fill", "Finish dictation", fill: accent) { controller.finish() }
        } else {
            Color.clear.frame(width: 6)
        }
    }

    /// The newest loudness in the middle and older ones spreading outwards, so
    /// the bars react to a voice at once instead of filling from one edge.
    static func centred(_ levels: [Float]) -> [Float] {
        let count = levels.count
        return (0..<count).map { index in
            let distance = abs(index * 2 - (count - 1)) / 2
            return levels[count - 1 - distance] * (1 - Float(distance) / Float(count))
        }
    }

    private func working(_ title: String) -> some View {
        HStack(spacing: 7) {
            TimelineView(.animation(minimumInterval: 0.08, paused: reduceMotion)) { timeline in
                let time = timeline.date.timeIntervalSinceReferenceDate
                HStack(spacing: 2.5) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(.white)
                            .frame(width: 4, height: 4)
                            .opacity(reduceMotion ? 0.7 : 0.3 + 0.7 * max(0, sin(time * 7 - Double(index) * 0.9)))
                    }
                }
            }
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.85))
        }
        .frame(maxWidth: .infinity)
    }

    private func recovery(text: String, reason: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(reason)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(2)
                Spacer()
                round("xmark", "Dismiss", fill: .white.opacity(0.16)) { controller.dismiss() }
            }
            ScrollView {
                Text(text)
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button {
                    controller.copy(text)
                    controller.dismiss()
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14)
                        .frame(height: 26)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(LiquidGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous)))
    }

    private func round(_ symbol: String, _ label: String, fill: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 24, height: 24)
                .background(fill, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

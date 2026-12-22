import AppKit
import SwiftUI

// MARK: - SwiftUI surface

/// Plain-text Markdown note editor with inline styling, formatting shortcuts and a
/// right-hand column of per-line calculation results.
///
/// `results[i]` is the result for logical line `i` (lines split on "\n"). The view is meant
/// to be recreated per note with `.id(note.id)`, so each note gets its own undo stack.
///
/// Shortcuts (only while the editor is first responder):
///   ⌘B bold · ⌘I italic · ⇧⌘X strikethrough · ⇧⌘C inline code · ⌥⌘C code block · ⌥⌘K link
///   ⌥⌘1/2/3 heading · ⌥⌘0 body text · ⇧⌘8 bullets · ⇧⌘7 numbers · ⇧⌘L checklist · ⇧⌘9 quote
///   ⌘↩ toggle checkbox · ⌘] / ⌘[ indent / outdent · Tab / ⇧Tab in lists · ↩ continues lists
/// The same actions are exposed as first-responder selectors (see `NoteEditorActions`) for menus.
struct NoteEditor: NSViewRepresentable {
    @Binding var text: String
    let results: [String?]
    let onSwipe: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NoteEditorHostView {
        let host = NoteEditorHostView()
        let textView = host.textView
        textView.string = text
        textView.results = results
        textView.delegate = context.coordinator
        textView.placeCaretAtEnd()
        host.onSwipe = { [weak coordinator = context.coordinator] delta in
            coordinator?.parent.onSwipe(delta)
        }
        return host
    }

    func updateNSView(_ host: NoteEditorHostView, context: Context) {
        context.coordinator.parent = self
        let textView = host.textView
        if !textView.hasMarkedText(), textView.string != text {
            context.coordinator.applyExternalText(text, to: textView)
        }
        textView.results = results
    }

    static func dismantleNSView(_ host: NoteEditorHostView, coordinator: Coordinator) {
        coordinator.undoManager.removeAllActions()
        host.textView.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteEditor
        /// One undo stack per editor instance, so undo never reaches into another note.
        let undoManager = UndoManager()
        private var isApplyingExternalText = false

        init(_ parent: NoteEditor) { self.parent = parent }

        func undoManager(for view: NSTextView) -> UndoManager? { undoManager }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingExternalText, let textView = notification.object as? NSTextView else { return }
            let value = textView.string
            if parent.text != value { parent.text = value }
        }

        /// Applies a change that came from outside (AI insert, sync…) as one undoable minimal edit,
        /// keeping the caret where it was and never echoing back into the binding.
        func applyExternalText(_ newText: String, to textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            let old = storage.string as NSString
            let new = newText as NSString
            let oldLength = old.length, newLength = new.length
            var prefix = 0
            while prefix < oldLength, prefix < newLength, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
            var suffix = 0
            while suffix < oldLength - prefix, suffix < newLength - prefix,
                  old.character(at: oldLength - 1 - suffix) == new.character(at: newLength - 1 - suffix) { suffix += 1 }
            let replaced = NSRange(location: prefix, length: oldLength - prefix - suffix)
            let insertion = new.substring(with: NSRange(location: prefix, length: newLength - prefix - suffix))
            let caret = textView.selectedRange()

            isApplyingExternalText = true
            defer { isApplyingExternalText = false }
            if textView.shouldChangeText(in: replaced, replacementString: insertion) {
                storage.replaceCharacters(in: replaced, with: insertion)
                textView.didChangeText()
            }
            let delta = (insertion as NSString).length - replaced.length
            var location = caret.location
            if location >= NSMaxRange(replaced) { location += delta } else if location > replaced.location { location = replaced.location + (insertion as NSString).length }
            textView.setSelectedRange(NSRange(location: min(max(0, location), storage.length), length: 0))
        }
    }
}

/// First-responder selectors for wiring menu items (target nil) to the focused note editor.
enum NoteEditorActions {
    static let bold = #selector(NoteEditorTextView.toggleMarkdownBold(_:))
    static let italic = #selector(NoteEditorTextView.toggleMarkdownItalic(_:))
    static let strikethrough = #selector(NoteEditorTextView.toggleMarkdownStrikethrough(_:))
    static let inlineCode = #selector(NoteEditorTextView.toggleMarkdownInlineCode(_:))
    static let codeBlock = #selector(NoteEditorTextView.toggleMarkdownCodeBlock(_:))
    static let link = #selector(NoteEditorTextView.insertMarkdownLink(_:))
    /// Sender's `tag` 1…6 picks the level; 0 returns to body text.
    static let heading = #selector(NoteEditorTextView.applyMarkdownHeading(_:))
    static let bulletList = #selector(NoteEditorTextView.toggleMarkdownBulletList(_:))
    static let numberedList = #selector(NoteEditorTextView.toggleMarkdownNumberedList(_:))
    static let checklist = #selector(NoteEditorTextView.toggleMarkdownChecklist(_:))
    static let quote = #selector(NoteEditorTextView.toggleMarkdownQuote(_:))
    static let toggleCheckbox = #selector(NoteEditorTextView.toggleMarkdownCheckbox(_:))
    static let indent = #selector(NoteEditorTextView.indentMarkdownLines(_:))
    static let outdent = #selector(NoteEditorTextView.outdentMarkdownLines(_:))
}

// MARK: - Host view (scrolling + swipe between notes)

final class NoteEditorHostView: NSView {
    let textView = NoteEditorTextView.make()
    var onSwipe: ((Int) -> Void)?

    private let scrollView = NoteEditorScrollView()
    private var swipeOffset: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.findBarPosition = .aboveContent
        scrollView.contentView.postsBoundsChangedNotifications = true

        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        scrollView.documentView = textView
        addSubview(scrollView)

        scrollView.onSwipeProgress = { [weak self] offset in self?.setSwipeOffset(offset, animated: false) }
        scrollView.onSwipeEnd = { [weak self] delta in
            guard let self else { return }
            if let delta { self.onSwipe?(delta) }
            self.setSwipeOffset(0, animated: true)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        placeScrollView()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        placeScrollView()
    }

    private func placeScrollView() {
        scrollView.frame = NSRect(x: swipeOffset, y: 0, width: bounds.width, height: bounds.height)
        let content = scrollView.contentSize
        if abs(textView.frame.width - content.width) > 0.5 {
            textView.setFrameSize(NSSize(width: content.width, height: max(textView.frame.height, content.height)))
        }
    }

    private func setSwipeOffset(_ offset: CGFloat, animated: Bool) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        swipeOffset = reduceMotion ? 0 : offset
        let target = NSRect(x: swipeOffset, y: 0, width: bounds.width, height: bounds.height)
        let alpha = reduceMotion ? 1 : max(0.55, 1 - abs(offset) / 260)
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                context.allowsImplicitAnimation = true
                scrollView.animator().frame = target
                scrollView.animator().alphaValue = alpha
            }
        } else {
            scrollView.frame = target
            scrollView.alphaValue = alpha
        }
    }
}

/// Turns a horizontal two-finger trackpad swipe into a single "previous / next note" step.
/// Vertical and mouse-wheel scrolling pass straight through.
private final class NoteEditorScrollView: NSScrollView {
    var onSwipeProgress: ((CGFloat) -> Void)?
    var onSwipeEnd: ((Int?) -> Void)?

    private enum Axis { case undecided, horizontal, vertical }
    private var axis = Axis.undecided
    private var travel: CGFloat = 0
    private var crossedThreshold = false
    private let threshold: CGFloat = 70

    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return super.scrollWheel(with: event) }

        // Swallow the momentum tail of a horizontal swipe; let vertical momentum through.
        if event.phase.isEmpty, !event.momentumPhase.isEmpty {
            if axis == .horizontal {
                if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) { axis = .undecided }
                return
            }
            return super.scrollWheel(with: event)
        }

        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            axis = .undecided
            travel = 0
            crossedThreshold = false
        }

        if axis == .undecided {
            let dx = abs(event.scrollingDeltaX), dy = abs(event.scrollingDeltaY)
            if dx + dy > 0.5 { axis = dx > dy * 1.6 ? .horizontal : .vertical }
        }

        guard axis == .horizontal else {
            super.scrollWheel(with: event)
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) { axis = .undecided }
            return
        }

        // Positive = fingers moving right, regardless of the natural-scrolling setting.
        let fingerDelta = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        travel += fingerDelta

        let crossed = abs(travel) >= threshold
        if crossed != crossedThreshold {
            crossedThreshold = crossed
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        onSwipeProgress?(rubberBand(travel))

        if event.phase.contains(.ended) {
            // Fingers left → next note (+1); fingers right → previous note (−1).
            onSwipeEnd?(crossed ? (travel < 0 ? 1 : -1) : nil)
            travel = 0
        } else if event.phase.contains(.cancelled) {
            onSwipeEnd?(nil)
            travel = 0
        }
    }

    private func rubberBand(_ value: CGFloat) -> CGFloat {
        let limit: CGFloat = 90
        let magnitude = limit * (1 - 1 / (abs(value) * 0.55 / limit + 1))
        return value < 0 ? -magnitude : magnitude
    }
}

// MARK: - Text view

final class NoteEditorTextView: NSTextView, NSTextStorageDelegate, NSLayoutManagerDelegate {
    /// One optional result per logical line.
    var results: [String?] = [] {
        didSet {
            guard results != oldValue else { return }
            resultsDidChange(from: oldValue)
        }
    }

    private static let inset = NSSize(width: 20, height: 10)
    private static let resultGap: CGFloat = 24
    private static let minimumResultWidth: CGFloat = 64

    private var lineStarts: [Int] = [0]
    private var calcLines = IndexSet()
    private var reservedResultWidth: CGFloat = 0
    private var hoveredResultLine: Int?
    private var copiedResultLine: Int?
    private var copiedResetWork: DispatchWorkItem?
    private var hoverTrackingArea: NSTrackingArea?
    private var resultElements: [Int: NoteEditorResultElement] = [:]
    private var didInitialFocus = false
    private let resultsOverlay = NoteEditorResultsOverlay()
    private var clipObserver: NSObjectProtocol?

    static func make() -> NoteEditorTextView {
        // Build an explicit TextKit 1 stack: line-fragment geometry drives result alignment.
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)

        let textView = NoteEditorTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), textContainer: container)
        storage.delegate = textView
        layoutManager.delegate = textView
        textView.configure()
        return textView
    }

    private func configure() {
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        drawsBackground = false
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        textContainerInset = Self.inset
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isContinuousSpellCheckingEnabled = true
        smartInsertDeleteEnabled = false
        insertionPointColor = .systemRed
        typingAttributes = NoteEditorStyle.baseAttributes
        linkTextAttributes = [.foregroundColor: NSColor.systemRed, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
        setAccessibilityLabel("Note")
        setAccessibilityHelp("Markdown note. Calculation results appear at the end of each line.")
        resultsOverlay.owner = self
        addSubview(resultsOverlay)
        updateContainerWidth()
    }

    func placeCaretAtEnd() {
        setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let clipObserver { NotificationCenter.default.removeObserver(clipObserver) }
        clipObserver = nil
        guard let clip = superview as? NSClipView else { return }
        clip.postsBoundsChangedNotifications = true
        clipObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshResults() }
        }
        refreshResults()
    }

    deinit {
        if let clipObserver { NotificationCenter.default.removeObserver(clipObserver) }
    }

    /// Keeps the results overlay covering just the visible region and redraws it.
    private func refreshResults() {
        guard window != nil, !bounds.isEmpty else { return }
        let visible = visibleRect.intersection(bounds)
        guard !visible.isNull, !visible.isInfinite, !visible.isEmpty else { return }
        if resultsOverlay.frame != visible { resultsOverlay.frame = visible }
        resultsOverlay.needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !didInitialFocus else { return }
        didInitialFocus = true
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            // Take focus when the previous editor was just replaced, not from a search field etc.
            let responder = window.firstResponder
            if responder == nil || responder === window || !(responder is NSTextView) {
                window.makeFirstResponder(self)
                self.scrollRangeToVisible(self.selectedRange())
            }
        }
    }

    // MARK: Sizing

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { updateContainerWidth() }
        refreshResults()
    }

    private var effectiveResultColumnWidth: CGFloat {
        guard reservedResultWidth > 0 else { return 0 }
        return min(reservedResultWidth, max(Self.minimumResultWidth, bounds.width * 0.4))
    }

    private func updateContainerWidth() {
        guard let textContainer else { return }
        let column = effectiveResultColumnWidth
        let gap = column > 0 ? Self.resultGap : 0
        let width = max(80, bounds.width - Self.inset.width * 2 - column - gap)
        if abs(textContainer.size.width - width) > 0.5 {
            textContainer.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
    }

    // MARK: Text storage → styling

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        rebuildLineStarts(textStorage.string as NSString)
        let length = textStorage.length
        let range = length > 60_000
            ? (textStorage.string as NSString).paragraphRange(for: NSRange(location: min(editedRange.location, length), length: min(editedRange.length, length - min(editedRange.location, length))))
            : NSRange(location: 0, length: length)
        NoteEditorStyle.apply(to: textStorage, in: range, lineStarts: lineStarts, calcLines: calcLines)
    }

    override func didChangeText() {
        super.didChangeText()
        typingAttributes = NoteEditorStyle.baseAttributes
        hoveredResultLine = nil
        refreshResults()
        resultElements.removeAll()
    }

    private func rebuildLineStarts(_ text: NSString) {
        var starts = [0]
        let length = text.length
        guard length > 0 else { lineStarts = starts; return }
        let buffer = UnsafeMutablePointer<unichar>.allocate(capacity: length)
        defer { buffer.deallocate() }
        text.getCharacters(buffer, range: NSRange(location: 0, length: length))
        for index in 0..<length where buffer[index] == 10 { starts.append(index + 1) }
        lineStarts = starts
    }

    private func resultsDidChange(from oldValue: [String?]) {
        var lines = IndexSet()
        for (index, value) in results.enumerated() where value?.isEmpty == false { lines.insert(index) }

        // Reserve the column once and only grow it, so text never reflows while typing.
        let widest = results.compactMap { $0 }.map { NoteEditorStyle.resultWidth($0) }.max() ?? 0
        if !lines.isEmpty {
            let wanted = max(Self.minimumResultWidth, ceil(widest / 8) * 8)
            if wanted > reservedResultWidth {
                reservedResultWidth = wanted
                updateContainerWidth()
            }
        }

        if lines != calcLines, let storage = textStorage {
            calcLines = lines
            storage.beginEditing()
            NoteEditorStyle.apply(to: storage, in: NSRange(location: 0, length: storage.length), lineStarts: lineStarts, calcLines: calcLines)
            storage.endEditing()
        }
        if let copied = copiedResultLine, copied >= results.count || results[copied] == nil { copiedResultLine = nil }
        resultElements.removeAll()
        refreshResults()
    }

    // MARK: Result geometry

    private func lineRange(_ line: Int, in text: NSString) -> NSRange? {
        guard line >= 0, line < lineStarts.count else { return nil }
        let start = lineStarts[line]
        let end = line + 1 < lineStarts.count ? lineStarts[line + 1] - 1 : text.length
        guard start <= end, end <= text.length else { return nil }
        return NSRange(location: start, length: end - start)
    }

    private func lineIndex(forCharacter location: Int) -> Int {
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= location { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// Baseline-anchored rect for a line's result, aligned to its last wrapped fragment.
    private func resultRect(forLine line: Int, value: String) -> NSRect? {
        guard let layoutManager else { return nil }
        let text = string as NSString
        guard let range = lineRange(line, in: text) else { return nil }

        var fragment: NSRect
        var baseline: CGFloat
        if range.location >= text.length {
            fragment = layoutManager.extraLineFragmentRect
            guard fragment.height > 0 else { return nil }
            baseline = NoteEditorStyle.bodyFont.ascender + (fragment.height - NoteEditorStyle.lineHeight) / 2
        } else {
            let character = range.length > 0 ? NSMaxRange(range) - 1 : range.location
            let glyph = layoutManager.glyphIndexForCharacter(at: character)
            layoutManager.ensureLayout(forGlyphRange: NSRange(location: glyph, length: 1))
            fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            baseline = layoutManager.location(forGlyphAt: glyph).y
            if baseline <= 0 { baseline = NoteEditorStyle.bodyFont.ascender }
        }
        let origin = textContainerOrigin
        let font = NoteEditorStyle.resultFont
        let width = min(NoteEditorStyle.resultWidth(value), effectiveResultColumnWidth)
        let right = bounds.width - Self.inset.width
        let top = origin.y + fragment.minY + baseline - font.ascender
        return NSRect(x: right - width, y: top, width: width, height: ceil(font.ascender - font.descender))
    }

    private func visibleLines() -> ClosedRange<Int>? {
        guard let layoutManager, let textContainer, !lineStarts.isEmpty else { return nil }
        var rect = visibleRect
        rect.origin.x -= textContainerOrigin.x
        rect.origin.y -= textContainerOrigin.y
        let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: rect, in: textContainer)
        let chars = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let first = lineIndex(forCharacter: chars.location)
        let last = lineIndex(forCharacter: NSMaxRange(chars))
        return first...max(first, min(last + 1, lineStarts.count - 1))
    }

    private func resultLine(at point: NSPoint) -> Int? {
        guard let lines = visibleLines() else { return nil }
        for line in lines where line < results.count {
            guard let value = results[line], !value.isEmpty,
                  let rect = resultRect(forLine: line, value: value) else { continue }
            if rect.insetBy(dx: -6, dy: -3).contains(point) { return line }
        }
        return nil
    }

    // Hide syntax at glyph generation time, preserving source offsets, undo and export.
    func layoutManager(_ manager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes: UnsafePointer<Int>, font: NSFont, forGlyphRange range: NSRange) -> Int {
        guard let storage = manager.textStorage else { return 0 }
        var updated = Array(UnsafeBufferPointer(start: properties, count: range.length))
        var attributes = NSRange()
        var hidden = false
        for i in updated.indices {
            let character = characterIndexes[i]
            guard character < storage.length else { continue }
            if !NSLocationInRange(character, attributes) {
                hidden = storage.attribute(NoteEditorStyle.hidden, at: character, effectiveRange: &attributes) != nil
            }
            if hidden { updated[i] = .controlCharacter }
        }
        manager.setGlyphs(glyphs, properties: updated, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }

    func layoutManager(_ manager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt index: Int) -> NSLayoutManager.ControlCharacterAction {
        guard let storage = manager.textStorage, index < storage.length,
              storage.attribute(NoteEditorStyle.hidden, at: index, effectiveRange: nil) != nil else { return action }
        return .zeroAdvancement
    }

    private func markerRect(at start: Int) -> NSRect? {
        guard let layoutManager, let storage = textStorage, start < storage.length,
              let paragraph = storage.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle else { return nil }
        let glyph = layoutManager.glyphIndexForCharacter(at: start)
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return NSRect(x: textContainerOrigin.x + max(0, paragraph.firstLineHeadIndent - 21),
                      y: textContainerOrigin.y + round(fragment.midY - 7), width: 14, height: 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let storage = textStorage, let lines = visibleLines() else { return }
        for line in lines {
            let start = lineStarts[line]
            guard start < storage.length,
                  let marker = storage.attribute(NoteEditorStyle.decoration, at: start, effectiveRange: nil) as? String,
                  let rect = markerRect(at: start) else { continue }
            NSColor.secondaryLabelColor.set()
            switch marker {
            case "rule":
                continue // The overlay spans the editor and the results gutter.
            case "bullet":
                NSBezierPath(ovalIn: rect.insetBy(dx: 4.5, dy: 4.5)).fill()
            case "quote":
                let end = (lineRange(line, in: storage.string as NSString).map { NSMaxRange($0) } ?? start) - 1
                let bottom = markerRect(at: max(start, end))?.maxY ?? rect.maxY
                NSColor.tertiaryLabelColor.setFill()
                NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.minY - 2, width: 3, height: bottom - rect.minY + 4), xRadius: 1.5, yRadius: 1.5).fill()
            case "checked", "unchecked":
                let box = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
                if marker == "checked" {
                    NSColor.systemRed.setFill()
                    box.fill()
                    NSColor.white.setStroke()
                    let tick = NSBezierPath()
                    tick.move(to: NSPoint(x: rect.minX + 3, y: rect.midY))
                    tick.line(to: NSPoint(x: rect.minX + 6, y: rect.midY + 3))
                    tick.line(to: NSPoint(x: rect.maxX - 3, y: rect.minY + 4))
                    tick.lineWidth = 1.6
                    tick.stroke()
                } else { box.stroke() }
            default:
                guard let font = storage.attribute(.font, at: start, effectiveRange: nil) as? NSFont else { continue }
                let hint = NSAttributedString(string: marker, attributes: [.foregroundColor: NSColor.tertiaryLabelColor, .font: font])
                hint.draw(at: NSPoint(x: rect.minX, y: round(rect.midY - hint.size().height / 2)))
            }
        }
    }

    // MARK: Drawing

    /// Draws results into the overlay, whose origin sits at `overlay.frame.origin` in text-view space.
    fileprivate func drawResults(in dirtyRect: NSRect, overlay: NSView) {
        guard let lines = visibleLines(), let storage = textStorage else { return }
        let shift = overlay.frame.origin
        for line in lines {
            let start = lineStarts[line]
            guard start < storage.length,
                  storage.attribute(NoteEditorStyle.decoration, at: start, effectiveRange: nil) as? String == "rule",
                  let rect = markerRect(at: start) else { continue }
            NSColor.separatorColor.setFill()
            NSRect(x: Self.inset.width, y: rect.midY - shift.y,
                   width: max(0, overlay.bounds.width - 2 * Self.inset.width), height: 1).fill()
        }
        for line in lines where line < results.count {
            guard let value = results[line], !value.isEmpty,
                  let textRect = resultRect(forLine: line, value: value) else { continue }
            let rect = textRect.offsetBy(dx: -shift.x, dy: -shift.y)
            guard rect.insetBy(dx: -8, dy: -4).intersects(dirtyRect) else { continue }

            if hoveredResultLine == line || copiedResultLine == line {
                let pill = NSBezierPath(roundedRect: rect.insetBy(dx: -6, dy: -2), xRadius: 5, yRadius: 5)
                (copiedResultLine == line ? NoteEditorStyle.resultColor.withAlphaComponent(0.16) : NSColor.quaternaryLabelColor).setFill()
                pill.fill()
            }
            let shown = copiedResultLine == line ? "Copied" : value
            NSAttributedString(string: shown, attributes: NoteEditorStyle.resultAttributes(copied: copiedResultLine == line))
                .draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if hoverTrackingArea == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
            addTrackingArea(area)
            hoverTrackingArea = area
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let line = resultLine(at: convert(event.locationInWindow, from: nil))
        if line != hoveredResultLine {
            hoveredResultLine = line
            refreshResults()
        }
        if line != nil {
            NSCursor.pointingHand.set()
        } else {
            super.mouseMoved(with: event)
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if hoveredResultLine != nil {
            hoveredResultLine = nil
            refreshResults()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let line = resultLine(at: point) {
            copyResult(line)
            return
        }
        if event.clickCount == 1, !event.modifierFlags.contains(.shift), toggleCheckbox(at: point) { return }
        super.mouseDown(with: event)
    }

    private func copyResult(_ line: Int) {
        guard line < results.count, let value = results[line] else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        copiedResultLine = line
        refreshResults()
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: "Copied \(value)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        copiedResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.copiedResultLine = nil
            self?.refreshResults()
        }
        copiedResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func toggleCheckbox(at point: NSPoint) -> Bool {
        guard let layoutManager, let textContainer else { return false }
        let text = string as NSString
        guard text.length > 0 else { return false }
        let containerPoint = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let index = layoutManager.characterIndex(for: containerPoint, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        let line = text.lineRange(for: NSRange(location: min(index, text.length - 1), length: 0))
        let parsed = NoteMarkdownLine(text.substring(with: line))
        guard let box = parsed.checkboxRange else { return false }
        let boxRange = NSRange(location: line.location + box.location, length: box.length)
        guard textStorage?.attribute(NoteEditorStyle.decoration, at: line.location, effectiveRange: nil) != nil,
              let rect = markerRect(at: line.location), rect.insetBy(dx: -4, dy: -4).contains(point) else { return false }
        let mark = parsed.isChecked ? " " : "x"
        replace(NSRange(location: boxRange.location + 1, length: 1), with: mark, selecting: nil, action: "Toggle Checkbox")
        return true
    }

    // MARK: Keyboard

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, isEditable else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let code = event.keyCode

        switch flags {
        case [.command]:
            switch key {
            case "f":
                let item = NSMenuItem()
                item.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
                performTextFinderAction(item)
                return true
            case "b": toggleMarkdownBold(nil); return true
            case "i": toggleMarkdownItalic(nil); return true
            case "]": indentMarkdownLines(nil); return true
            case "[": outdentMarkdownLines(nil); return true
            default: break
            }
            if code == 36 || code == 76 { toggleMarkdownCheckbox(nil); return true }
        case [.command, .shift]:
            if key == "x" { toggleMarkdownStrikethrough(nil); return true }
            if key == "c" { toggleMarkdownInlineCode(nil); return true }
            if key == "l" { toggleMarkdownChecklist(nil); return true }
            switch code {
            case 28: toggleMarkdownBulletList(nil); return true   // 8
            case 26: toggleMarkdownNumberedList(nil); return true // 7
            case 25: toggleMarkdownQuote(nil); return true        // 9
            default: break
            }
        case [.command, .option]:
            if key == "k" || code == 40 { insertMarkdownLink(nil); return true }
            if key == "c" || code == 8 { toggleMarkdownCodeBlock(nil); return true }
            let levels: [UInt16: Int] = [29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6]
            if let level = levels[code] { setHeading(level); return true }
        default:
            break
        }
        return super.performKeyEquivalent(with: event)
    }

    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        if !hasMarkedText(), selection.length == 0, selection.location > 0, let storage = textStorage {
            let text = storage.string as NSString
            let range = lineContentRange(containing: selection.location, in: text)
            let parsed = NoteMarkdownLine(text.substring(with: range))
            if parsed.kind != .body, selection.location == range.location + parsed.prefixLength,
               storage.attribute(NoteEditorStyle.hidden, at: range.location, effectiveRange: nil) != nil {
                replace(NSRange(location: range.location, length: parsed.prefixLength), with: "",
                        selecting: NSRange(location: range.location, length: 0), action: "Remove Formatting")
                return
            }
        }
        super.deleteBackward(sender)
    }

    override func insertNewline(_ sender: Any?) {
        guard !hasMarkedText() else { return super.insertNewline(sender) }
        let text = string as NSString
        let selection = selectedRange()
        let line = lineContentRange(containing: selection.location, in: text)
        let parsed = NoteMarkdownLine(text.substring(with: line))
        guard parsed.kind.continues, selection.location >= line.location + parsed.prefixLength else {
            return super.insertNewline(sender)
        }
        if parsed.content.trimmingCharacters(in: .whitespaces).isEmpty {
            // Return on an empty item ends the list.
            replace(NSRange(location: line.location, length: line.length), with: "", selecting: NSRange(location: line.location, length: 0), action: "Typing")
            return
        }
        insertText("\n" + parsed.continuationPrefix, replacementRange: selection)
    }

    override func insertTab(_ sender: Any?) {
        let text = string as NSString
        let line = lineContentRange(containing: selectedRange().location, in: text)
        if NoteMarkdownLine(text.substring(with: line)).kind.isList { indentMarkdownLines(sender) } else { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        let text = string as NSString
        let line = lineContentRange(containing: selectedRange().location, in: text)
        if NoteMarkdownLine(text.substring(with: line)).kind.isList { outdentMarkdownLines(sender) } else { super.insertBacktab(sender) }
    }

    // MARK: Formatting actions

    @objc func toggleMarkdownBold(_ sender: Any?) { toggleWrap("**", action: "Bold") }
    @objc func toggleMarkdownItalic(_ sender: Any?) { toggleWrap("*", action: "Italic") }
    @objc func toggleMarkdownStrikethrough(_ sender: Any?) { toggleWrap("~~", action: "Strikethrough") }
    @objc func toggleMarkdownInlineCode(_ sender: Any?) { toggleWrap("`", action: "Code") }
    @objc func toggleMarkdownBulletList(_ sender: Any?) { applyBlock(.bullet, action: "Bulleted List") }
    @objc func toggleMarkdownNumberedList(_ sender: Any?) { applyBlock(.numbered, action: "Numbered List") }
    @objc func toggleMarkdownChecklist(_ sender: Any?) { applyBlock(.checklist, action: "Checklist") }
    @objc func toggleMarkdownQuote(_ sender: Any?) { applyBlock(.quote, action: "Quote") }

    @objc func applyMarkdownHeading(_ sender: Any?) {
        setHeading((sender as? NSMenuItem)?.tag ?? (sender as? NSControl)?.tag ?? 1)
    }

    private func setHeading(_ level: Int) {
        if level <= 0 { applyBlock(.body, action: "Body") } else { applyBlock(.heading(min(level, 6)), action: "Heading") }
    }

    @objc func toggleMarkdownCheckbox(_ sender: Any?) {
        let text = string as NSString
        let lines = text.lineRange(for: selectedRange())
        let block = text.substring(with: lines)
        let parsedLines = block.components(separatedBy: "\n").map(NoteMarkdownLine.init)
        guard parsedLines.contains(where: { $0.checkboxRange != nil }) else { return toggleMarkdownChecklist(sender) }
        let checkAll = parsedLines.contains { $0.checkboxRange != nil && !$0.isChecked }
        let rewritten = parsedLines.map { line -> String in
            guard let box = line.checkboxRange else { return line.raw }
            return (line.raw as NSString).replacingCharacters(in: NSRange(location: box.location + 1, length: 1), with: checkAll ? "x" : " ")
        }.joined(separator: "\n")
        let caret = selectedRange()
        replace(lines, with: rewritten, selecting: caret, action: "Toggle Checkbox")
    }

    @objc func indentMarkdownLines(_ sender: Any?) {
        transformLines(action: "Indent") { "\t" + $0 }
    }

    @objc func outdentMarkdownLines(_ sender: Any?) {
        transformLines(action: "Outdent") { line in
            if line.hasPrefix("\t") { return String(line.dropFirst()) }
            let spaces = line.prefix(4).prefix { $0 == " " }.count
            return String(line.dropFirst(spaces))
        }
    }

    @objc func insertMarkdownLink(_ sender: Any?) {
        let selection = selectedRange()
        let text = string as NSString
        let label = text.substring(with: selection)
        let pasted = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = pasted.flatMap { URL(string: $0) }.flatMap { $0.scheme?.hasPrefix("http") == true ? $0.absoluteString : nil }
        func insert(_ target: String) {
            let title = label.isEmpty ? "link" : label
            let inserted = "[\(title)](\(target))"
            let select = label.isEmpty
                ? NSRange(location: selection.location + 1, length: title.utf16.count)
                : NSRange(location: selection.location + inserted.utf16.count, length: 0)
            replace(selection, with: inserted, selecting: select, action: "Link")
        }
        if let url { return insert(url) }
        // The destination is invisible in the rendered note, so give it an editable field.
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Insert Link"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "https://example.com"
        field.setAccessibilityLabel("Link destination")
        alert.accessoryView = field
        alert.addButton(withTitle: "Insert")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard response == .alertFirstButtonReturn, !raw.isEmpty, self.string == text as String else { return }
            let address = raw.contains("://") ? raw : "https://" + raw
            guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), url.host != nil else { NSSound.beep(); return }
            insert(url.absoluteString)
        }
    }

    @objc func toggleMarkdownCodeBlock(_ sender: Any?) {
        let text = string as NSString
        let lines = text.lineRange(for: selectedRange())
        var block = text.substring(with: lines)
        let hadNewline = block.hasSuffix("\n")
        if hadNewline { block.removeLast() }
        let parts = block.components(separatedBy: "\n")
        if parts.count >= 2, parts.first?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true,
           parts.last?.trimmingCharacters(in: .whitespaces) == "```" {
            let inner = parts.dropFirst().dropLast().joined(separator: "\n") + (hadNewline ? "\n" : "")
            replace(lines, with: inner, selecting: NSRange(location: lines.location, length: 0), action: "Code Block")
            return
        }
        let wrapped = "```\n" + block + "\n```" + (hadNewline ? "\n" : "")
        let caret = NSRange(location: lines.location + 4 + (block as NSString).length, length: 0)
        replace(lines, with: wrapped, selecting: caret, action: "Code Block")
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        let editingActions: Set<Selector> = [
            NoteEditorActions.bold, NoteEditorActions.italic, NoteEditorActions.strikethrough, NoteEditorActions.inlineCode,
            NoteEditorActions.codeBlock, NoteEditorActions.link, NoteEditorActions.heading, NoteEditorActions.bulletList,
            NoteEditorActions.numberedList, NoteEditorActions.checklist, NoteEditorActions.quote,
            NoteEditorActions.toggleCheckbox, NoteEditorActions.indent, NoteEditorActions.outdent,
        ]
        if let action = item.action, editingActions.contains(action) { return isEditable }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: Editing helpers

    private func lineContentRange(containing location: Int, in text: NSString) -> NSRange {
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: min(location, text.length), length: 0))
        return NSRange(location: start, length: contentsEnd - start)
    }

    /// Undoable replacement that goes through the normal text-change pipeline.
    private func replace(_ range: NSRange, with replacement: String, selecting selection: NSRange?, action: String) {
        guard isEditable, let storage = textStorage, shouldChangeText(in: range, replacementString: replacement) else { return }
        storage.replaceCharacters(in: range, with: replacement)
        didChangeText()
        undoManager?.setActionName(action)
        if let selection {
            let length = storage.length
            let location = min(max(0, selection.location), length)
            setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
        }
        scrollRangeToVisible(selectedRange())
    }

    private func toggleWrap(_ marker: String, action: String) {
        let text = string as NSString
        let m = (marker as NSString).length
        var selection = selectedRange()

        if selection.length == 0 {
            let word = selectionRange(forProposedRange: selection, granularity: .selectByWord)
            let candidate = word.length > 0 ? text.substring(with: word) : ""
            if candidate.rangeOfCharacter(from: .alphanumerics) != nil { selection = word }
        }

        func matches(_ location: Int) -> Bool {
            guard location >= 0, location + m <= text.length else { return false }
            guard text.substring(with: NSRange(location: location, length: m)) == marker else { return false }
            // "*" must not be half of a "**" pair.
            if m == 1 {
                let before = location > 0 ? text.substring(with: NSRange(location: location - 1, length: 1)) : ""
                let after = location + 1 < text.length ? text.substring(with: NSRange(location: location + 1, length: 1)) : ""
                if before == marker || after == marker {
                    // Allow ***bold italic*** by checking for a triple run.
                    let run = (location >= 2 ? text.substring(with: NSRange(location: location - 2, length: 2)) : "") + marker
                    return run == String(repeating: marker, count: 3)
                }
            }
            return true
        }

        // Markers just outside the selection → unwrap.
        if matches(selection.location - m), matches(NSMaxRange(selection)) {
            let inner = text.substring(with: selection)
            replace(NSRange(location: selection.location - m, length: selection.length + 2 * m), with: inner,
                    selecting: NSRange(location: selection.location - m, length: selection.length), action: action)
            return
        }
        // Markers inside the selection edges → unwrap.
        let selected = text.substring(with: selection)
        if selection.length >= 2 * m, selected.hasPrefix(marker), selected.hasSuffix(marker) {
            let inner = (selected as NSString).substring(with: NSRange(location: m, length: selection.length - 2 * m))
            replace(selection, with: inner, selecting: NSRange(location: selection.location, length: (inner as NSString).length), action: action)
            return
        }
        let wrapped = marker + selected + marker
        let caret = selection.length == 0
            ? NSRange(location: selection.location + m, length: 0)
            : NSRange(location: selection.location + m, length: selection.length)
        replace(selection, with: wrapped, selecting: caret, action: action)
    }

    private func applyBlock(_ kind: NoteMarkdownLine.Kind, action: String) {
        let text = string as NSString
        let selection = selectedRange()
        let lines = text.lineRange(for: selection)
        var block = text.substring(with: lines)
        let hadNewline = block.hasSuffix("\n") && lines.length > 0
        if hadNewline { block.removeLast() }
        let parsed = block.components(separatedBy: "\n").map(NoteMarkdownLine.init)
        let nonEmpty = parsed.filter { !$0.raw.trimmingCharacters(in: .whitespaces).isEmpty }
        let alreadyKind = !nonEmpty.isEmpty && nonEmpty.allSatisfy { $0.kind.sameFamily(as: kind) }
        let removing = alreadyKind || kind == .body

        var number = 0
        let rewritten = parsed.map { line -> String in
            if line.raw.trimmingCharacters(in: .whitespaces).isEmpty, parsed.count > 1 { return line.raw }
            if removing { return line.indent + line.content }
            number += 1
            return line.indent + kind.prefix(number: number) + line.content
        }

        let joined = rewritten.joined(separator: "\n")
        if parsed.count == 1, selection.length == 0 {
            let old = parsed[0], newPrefix = (rewritten[0] as NSString).length - (old.content as NSString).length
            let offsetInContent = max(0, selection.location - lines.location - old.prefixLength)
            replace(NSRange(location: lines.location, length: (block as NSString).length), with: joined,
                    selecting: NSRange(location: lines.location + newPrefix + offsetInContent, length: 0), action: action)
        } else {
            replace(NSRange(location: lines.location, length: (block as NSString).length), with: joined,
                    selecting: NSRange(location: lines.location, length: (joined as NSString).length), action: action)
        }
    }

    private func transformLines(action: String, _ transform: (String) -> String) {
        let text = string as NSString
        let selection = selectedRange()
        let lines = text.lineRange(for: selection)
        var block = text.substring(with: lines)
        if block.hasSuffix("\n") { block.removeLast() }
        let parts = block.components(separatedBy: "\n")
        let rewritten = parts.map(transform).joined(separator: "\n")
        guard rewritten != block else { return }
        let delta = (rewritten as NSString).length - (block as NSString).length
        let target = parts.count == 1 && selection.length == 0
            ? NSRange(location: max(lines.location, selection.location + delta), length: 0)
            : NSRange(location: lines.location, length: (rewritten as NSString).length)
        replace(NSRange(location: lines.location, length: (block as NSString).length), with: rewritten, selecting: target, action: action)
    }

    // MARK: Accessibility

    override func accessibilityChildren() -> [Any]? {
        var children = super.accessibilityChildren() ?? []
        for (line, value) in results.enumerated() {
            guard let value, !value.isEmpty, let rect = resultRect(forLine: line, value: value) else { continue }
            let element = resultElements[line] ?? {
                let element = NoteEditorResultElement()
                element.setAccessibilityRole(.button)
                element.setAccessibilityParent(self)
                resultElements[line] = element
                return element
            }()
            element.setAccessibilityLabel("Line \(line + 1) result, \(value)")
            element.setAccessibilityHelp("Copies the result")
            element.setAccessibilityFrameInParentSpace(rect)
            element.onPress = { [weak self] in self?.copyResult(line) }
            children.append(element)
        }
        return children
    }
}

/// Transparent, click-through layer that paints the results column for the visible region.
private final class NoteEditorResultsOverlay: NSView {
    weak var owner: NoteEditorTextView?
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { owner?.drawResults(in: dirtyRect, overlay: self) }
}

private final class NoteEditorResultElement: NSAccessibilityElement {
    var onPress: (() -> Void)?
    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}

// MARK: - Markdown line model

private struct NoteMarkdownLine {
    enum Kind: Equatable {
        case body, heading(Int), bullet, numbered, checklist, quote

        var continues: Bool { self == .bullet || self == .numbered || self == .checklist || self == .quote }
        var isList: Bool { self == .bullet || self == .numbered || self == .checklist }

        func sameFamily(as other: Kind) -> Bool {
            switch (self, other) {
            case (.heading(let a), .heading(let b)): return a == b
            default: return self == other
            }
        }

        func prefix(number: Int) -> String {
            switch self {
            case .body: return ""
            case .heading(let level): return String(repeating: "#", count: level) + " "
            case .bullet: return "- "
            case .numbered: return "\(number). "
            case .checklist: return "- [ ] "
            case .quote: return "> "
            }
        }
    }

    let raw: String
    let indent: String
    let kind: Kind
    let marker: String
    let content: String
    let prefixLength: Int
    /// Range of "[ ]" relative to the line start.
    let checkboxRange: NSRange?
    let isChecked: Bool

    private static let pattern = try! NSRegularExpression(
        pattern: #"^([ \t]*)(?:(#{1,6})[ \t]+|([-*+])[ \t]+(\[[ xX]\])[ \t]+|([-*+])[ \t]+|(\d{1,9})([.)])[ \t]+|(>)[ \t]?)"#)

    init(_ raw: String) {
        self.raw = raw
        let ns = raw as NSString
        guard let match = Self.pattern.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) else {
            let leading = String(raw.prefix { $0 == " " || $0 == "\t" })
            indent = leading; kind = .body; marker = ""; content = String(raw.dropFirst(leading.count))
            prefixLength = leading.utf16.count; checkboxRange = nil; isChecked = false
            return
        }
        func group(_ index: Int) -> String? {
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : ns.substring(with: range)
        }
        indent = group(1) ?? ""
        prefixLength = match.range.length
        content = ns.substring(from: match.range.length)
        if let hashes = group(2) {
            kind = .heading(hashes.count); marker = hashes; checkboxRange = nil; isChecked = false
        } else if let bullet = group(3), let box = group(4) {
            kind = .checklist; marker = bullet; checkboxRange = match.range(at: 4); isChecked = box.lowercased() == "[x]"
        } else if let bullet = group(5) {
            kind = .bullet; marker = bullet; checkboxRange = nil; isChecked = false
        } else if let digits = group(6) {
            kind = .numbered; marker = digits + (group(7) ?? "."); checkboxRange = nil; isChecked = false
        } else {
            kind = .quote; marker = ">"; checkboxRange = nil; isChecked = false
        }
    }

    var continuationPrefix: String {
        switch kind {
        case .bullet: return indent + marker + " "
        case .numbered:
            let digits = marker.dropLast()
            let delimiter = marker.last.map(String.init) ?? "."
            return indent + "\((Int(digits) ?? 0) + 1)" + delimiter + " "
        case .checklist: return indent + marker + " [ ] "
        case .quote: return indent + "> "
        default: return ""
        }
    }
}

// MARK: - Styling

private enum NoteEditorStyle {
    static let bodySize: CGFloat = 14
    static let bodyFont = NSFont.monospacedDigitSystemFont(ofSize: bodySize, weight: .regular)
    static let boldFont = NSFont.monospacedDigitSystemFont(ofSize: bodySize, weight: .semibold)
    static let codeFont = NSFont.monospacedSystemFont(ofSize: bodySize - 1, weight: .regular)
    static let resultFont = NSFont.monospacedDigitSystemFont(ofSize: bodySize, weight: .medium)
    static let lineHeight: CGFloat = ceil((bodyFont.ascender - bodyFont.descender + bodyFont.leading) * 1.2)

    static let hidden = NSAttributedString.Key("SweetmacHiddenSyntax")
    static let decoration = NSAttributedString.Key("SweetmacDecoration")
    private static func hide(_ storage: NSTextStorage, _ range: NSRange) {
        guard range.length > 0 else { return }
        storage.addAttributes([hidden: true, .foregroundColor: NSColor.clear], range: range)
    }
    static let variableColor = dynamic(light: NSColor(srgbRed: 0.12, green: 0.42, blue: 0.80, alpha: 1),
                                       dark: NSColor(srgbRed: 0.55, green: 0.77, blue: 1.0, alpha: 1))
    static let resultColor = dynamic(light: NSColor(srgbRed: 0.13, green: 0.53, blue: 0.22, alpha: 1),
                                     dark: NSColor(srgbRed: 0.66, green: 0.87, blue: 0.43, alpha: 1))
    static let codeBackground = dynamic(light: NSColor(white: 0, alpha: 0.055), dark: NSColor(white: 1, alpha: 0.09))
    static let codeText = dynamic(light: NSColor(srgbRed: 0.72, green: 0.20, blue: 0.36, alpha: 1),
                                  dark: NSColor(srgbRed: 1.0, green: 0.55, blue: 0.62, alpha: 1))

    static let baseParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.2
        style.paragraphSpacing = 3
        style.defaultTabInterval = 24
        style.tabStops = []
        return style
    }()

    static let baseAttributes: [NSAttributedString.Key: Any] = [
        .font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: baseParagraph,
    ]

    static func resultAttributes(copied: Bool) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .right
        paragraph.lineBreakMode = .byTruncatingMiddle
        return [.font: resultFont, .foregroundColor: copied ? NSColor.secondaryLabelColor : resultColor, .paragraphStyle: paragraph]
    }

    static func resultWidth(_ value: String) -> CGFloat {
        ceil((value as NSString).size(withAttributes: [.font: resultFont]).width)
    }

    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil ? dark : light
        }
    }

    private static func headingFont(_ level: Int) -> NSFont {
        let sizes: [CGFloat] = [24, 20, 17, 15, 14, 14]
        return NSFont.systemFont(ofSize: sizes[max(0, min(level - 1, 5))], weight: level <= 2 ? .bold : .semibold)
    }

    // Inline patterns.
    private static let codeSpan = try! NSRegularExpression(pattern: #"(`+)([^`\n]+?)\1"#)
    private static let link = try! NSRegularExpression(pattern: #"\[([^\]\n]+)\]\(([^)\s]+)\)"#)
    private static let bareURL = try! NSRegularExpression(pattern: #"\bhttps?://[^\s<>()\[\]]+[^\s<>()\[\].,;:!?'"]"#)
    private static let bold = try! NSRegularExpression(pattern: #"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    private static let italicStar = try! NSRegularExpression(pattern: #"(?<![*\w])\*(?=[^\s*])(.+?)(?<=[^\s*])\*(?![*\w])"#)
    private static let italicUnderscore = try! NSRegularExpression(pattern: #"(?<![_\w])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![_\w])"#)
    private static let strike = try! NSRegularExpression(pattern: #"~~(?=\S)(.+?)(?<=\S)~~"#)
    private static let rule = try! NSRegularExpression(pattern: #"^[ \t]*([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)
    private static let assignment = try! NSRegularExpression(pattern: #"^[ \t]*([A-Za-z_][A-Za-z0-9_]*(?:[ \t]+[A-Za-z_][A-Za-z0-9_]*)*)[ \t]*=(?!=)"#)
    private static let operators = try! NSRegularExpression(pattern: #"[+\-*/×÷^=%]"#)

    /// Restyles whole lines intersecting `range`. Only touches attributes, never characters.
    static func apply(to storage: NSTextStorage, in range: NSRange, lineStarts: [Int], calcLines: IndexSet) {
        let text = storage.string as NSString
        let length = text.length
        let target = text.paragraphRange(for: NSRange(location: min(range.location, length), length: min(range.length, length - min(range.location, length))))
        guard target.length > 0 else { return }
        storage.setAttributes(baseAttributes, range: target)

        // Fence state and variables need context from the whole note.
        var inFence = false
        var fenceLines = IndexSet()
        var variables = Set<String>()
        var scanIndex = 0
        text.enumerateSubstrings(in: NSRange(location: 0, length: length), options: [.byLines, .substringNotRequired]) { _, lineRange, _, _ in
            let line = text.substring(with: lineRange)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fenceLines.insert(scanIndex)
                inFence.toggle()
            } else if inFence {
                fenceLines.insert(scanIndex)
            } else if calcLines.contains(scanIndex),
                      let match = assignment.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
                variables.insert((line as NSString).substring(with: match.range(at: 1)))
            }
            scanIndex += 1
        }
        let variablePattern: NSRegularExpression? = variables.isEmpty ? nil : {
            let names = variables.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:))
            return try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])(?:"# + names.joined(separator: "|") + #")(?![A-Za-z0-9_])"#)
        }()

        var index = lineIndex(for: target.location, in: lineStarts)
        text.enumerateSubstrings(in: target, options: [.byLines, .substringNotRequired]) { _, lineRange, enclosingRange, _ in
            defer { index += 1 }
            if fenceLines.contains(index) {
                styleCode(storage, text: text, lineRange: lineRange)
                return
            }
            styleLine(storage, text: text, lineRange: lineRange, enclosingRange: enclosingRange,
                      isCalc: calcLines.contains(index), variables: variablePattern)
        }
    }

    private static func lineIndex(for location: Int, in starts: [Int]) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= location { low = mid } else { high = mid - 1 }
        }
        return max(0, low)
    }

    private static func styleCode(_ storage: NSTextStorage, text: NSString, lineRange: NSRange) {
        guard lineRange.length > 0 else { return }
        let trimmed = text.substring(with: lineRange).trimmingCharacters(in: .whitespaces)
        let isFence = trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")
        storage.addAttributes([.font: codeFont, .backgroundColor: codeBackground], range: lineRange)
        if isFence { hide(storage, lineRange) }
    }

    private static func styleLine(_ storage: NSTextStorage, text: NSString, lineRange: NSRange, enclosingRange: NSRange,
                                  isCalc: Bool, variables: NSRegularExpression?) {
        let line = text.substring(with: lineRange)
        let parsed = NoteMarkdownLine(line)
        let base = lineRange.location
        func decorate(_ name: String) {
            storage.addAttribute(decoration, value: name, range: NSRange(location: base, length: 1))
        }
        if rule.firstMatch(in: text as String, range: lineRange) != nil {
            hide(storage, lineRange)
            decorate("rule")
            return
        }

        let contentStart = parsed.prefixLength
        let prefix = NSRange(location: base, length: contentStart)
        let paragraph = baseParagraph.mutableCopy() as! NSMutableParagraphStyle
        switch parsed.kind {
        case .heading(let level):
            paragraph.paragraphSpacingBefore = base == 0 ? 0 : (level <= 2 ? 8 : 4)
            paragraph.paragraphSpacing = 4
            storage.addAttributes([.font: headingFont(level), .paragraphStyle: paragraph], range: enclosingRange)
            hide(storage, prefix)
            if parsed.content.isEmpty { decorate("Heading \(level)") }
        case .bullet, .numbered, .checklist, .quote:
            let indent = (parsed.indent as NSString).size(withAttributes: baseAttributes).width
            let numbered = parsed.kind == .numbered
            if numbered {
                paragraph.headIndent = ceil((text.substring(with: prefix) as NSString).size(withAttributes: baseAttributes).width)
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: prefix)
            } else {
                hide(storage, prefix)
                paragraph.firstLineHeadIndent = ceil(indent) + 21
                paragraph.headIndent = paragraph.firstLineHeadIndent
                switch parsed.kind {
                case .checklist:
                    decorate(parsed.isChecked ? "checked" : "unchecked")
                    if parsed.isChecked, lineRange.length > contentStart {
                        storage.addAttributes([.foregroundColor: NSColor.secondaryLabelColor,
                                               .strikethroughStyle: NSUnderlineStyle.single.rawValue],
                                              range: NSRange(location: base + contentStart, length: lineRange.length - contentStart))
                    }
                case .quote:
                    decorate("quote")
                    storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: lineRange)
                default: decorate("bullet")
                }
            }
            storage.addAttribute(.paragraphStyle, value: paragraph, range: enclosingRange)
        case .body:
            break
        }

        guard lineRange.length > contentStart else { return }
        let content = NSRange(location: base + contentStart, length: lineRange.length - contentStart)
        let source = text as String

        // Inline code wins over everything inside it.
        var protected = IndexSet()
        for match in codeSpan.matches(in: source, range: content) {
            let fence = match.range(at: 1).length
            storage.addAttributes([.font: codeFont, .foregroundColor: codeText, .backgroundColor: codeBackground], range: match.range)
            hide(storage, NSRange(location: match.range.location, length: fence))
            hide(storage, NSRange(location: NSMaxRange(match.range) - fence, length: fence))
            protected.insert(integersIn: match.range.location..<NSMaxRange(match.range))
        }
        func isFree(_ range: NSRange) -> Bool { !protected.intersects(integersIn: range.location..<NSMaxRange(range)) }

        for match in link.matches(in: source, range: content) where isFree(match.range) {
            let destination = text.substring(with: match.range(at: 2))
            let label = match.range(at: 1)
            hide(storage, NSRange(location: match.range.location, length: 1))
            hide(storage, NSRange(location: NSMaxRange(label), length: NSMaxRange(match.range) - NSMaxRange(label)))
            storage.addAttribute(.foregroundColor, value: NSColor.systemRed, range: match.range(at: 1))
            if let url = URL(string: destination) { storage.addAttribute(.link, value: url, range: match.range(at: 1)) }
            protected.insert(integersIn: match.range.location..<NSMaxRange(match.range))
        }
        for match in bareURL.matches(in: source, range: content) where isFree(match.range) {
            if let url = URL(string: text.substring(with: match.range)) { storage.addAttribute(.link, value: url, range: match.range) }
        }

        for match in bold.matches(in: source, range: content) where isFree(match.range) {
            storage.enumerateAttribute(.font, in: match.range) { value, range, _ in
                let font = value as? NSFont ?? bodyFont
                let converted = font.pointSize > bodySize ? font : NSFontManager.shared.convert(boldFont, toSize: font.pointSize)
                storage.addAttribute(.font, value: converted, range: range)
            }
            hideMarkers(storage, match: match, markerLength: 2)
        }
        for pattern in [italicStar, italicUnderscore] {
            for match in pattern.matches(in: source, range: content) where isFree(match.range) {
                storage.enumerateAttribute(.font, in: match.range) { value, range, _ in
                    let font = value as? NSFont ?? bodyFont
                    storage.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask), range: range)
                }
                hideMarkers(storage, match: match, markerLength: 1)
            }
        }
        for match in strike.matches(in: source, range: content) where isFree(match.range) {
            storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                   .foregroundColor: NSColor.secondaryLabelColor], range: match.range)
            hideMarkers(storage, match: match, markerLength: 2)
        }

        // Calculation lines: variables tinted, operators softened, numbers stay primary.
        if isCalc, case .body = parsed.kind {
            for match in operators.matches(in: source, range: content) where isFree(match.range) {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: match.range)
            }
            if let variables {
                for match in variables.matches(in: source, range: content) where isFree(match.range) {
                    storage.addAttribute(.foregroundColor, value: variableColor, range: match.range)
                }
            }
        }
    }

    private static func hideMarkers(_ storage: NSTextStorage, match: NSTextCheckingResult, markerLength: Int) {
        let range = match.range
        guard range.length >= markerLength * 2 else { return }
        hide(storage, NSRange(location: range.location, length: markerLength))
        hide(storage, NSRange(location: NSMaxRange(range) - markerLength, length: markerLength))
    }
}

extension NoteEditorTextView {
    func exportContent(answers: [String?]) -> NSAttributedString {
        guard let storage = textStorage else { return NSAttributedString() }
        let result = NSMutableAttributedString()
        let markers = ["checked": "☑ ", "unchecked": "☐ ", "bullet": "• ", "quote": "│ ", "rule": "────────────"]
        for (index, start) in lineStarts.enumerated() {
            let end = index + 1 < lineStarts.count ? lineStarts[index + 1] - 1 : storage.length
            if index > 0 { result.append(NSAttributedString(string: "\n")) }
            storage.enumerateAttributes(in: NSRange(location: start, length: end - start)) { attrs, range, _ in
                if let key = attrs[NoteEditorStyle.decoration] as? String, let marker = markers[key] {
                    result.append(NSAttributedString(string: marker, attributes: [.font: NoteEditorStyle.bodyFont]))
                }
                guard attrs[NoteEditorStyle.hidden] == nil else { return }
                var style = attrs
                style[.foregroundColor] = NSColor.black
                style.removeValue(forKey: .backgroundColor)
                style.removeValue(forKey: .strikethroughColor)
                result.append(NSAttributedString(string: (storage.string as NSString).substring(with: range), attributes: style))
            }
            if answers.indices.contains(index), let value = answers[index] {
                result.append(NSAttributedString(string: "    " + value, attributes: [.font: NoteEditorStyle.boldFont, .foregroundColor: NSColor.systemGreen]))
            }
        }
        return result
    }
}

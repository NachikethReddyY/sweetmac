import AppKit
import SwiftUI
import Vision

/// The pixel under the pointer. Separate from the session so moving the mouse redraws only its readout.
@MainActor
final class ShotPointer: ObservableObject {
  @Published var point: CGPoint?
  @Published var hex: String?
}

// MARK: - Session

@MainActor
final class ShotSession: ObservableObject {
  let source: CGImage?
  /// Backing scale of the capture: 2 for a Retina screenshot.
  let pixelsPerPoint: CGFloat

  @Published private(set) var history: ShotHistory
  /// Uncommitted state while a drag is in progress.
  @Published var draft: ShotDocument?
  @Published var pendingCrop: CGRect?
  @Published var selection: ShotMark.ID?
  @Published private(set) var tool = ShotTool.arrow
  @Published private var styles: [String: ShotStyle] = [:]
  private let defaults: UserDefaults?
  private static let stylesKey = "shotEditorStyles"
  /// The text mark being typed. It is hidden from the canvas while its field is on screen.
  @Published var editing: ShotMark?

  /// Set by the canvas: commits the open text field, if any.
  var endTextEditing: () -> Void = {}
  private var toolBeforeCrop = ShotTool.arrow
  @Published private(set) var showsBackgrounds = false
  /// Width over height that the crop is held to, if any.
  @Published private(set) var cropRatio: CGFloat?
  /// Lines of text found in the capture, for highlights to snap to.
  var textLines: [CGRect] = []
  private var textSearch: Task<Void, Never>?
  /// Zoom in view points per source pixel. Nil fits the window.
  @Published var zoom: CGFloat?
  @Published var center = CGPoint.zero
  /// The current zoom, as a share of actual size.
  @Published var percent = 100
  /// A short confirmation shown under the canvas.
  @Published var notice: String?
  let pointer = ShotPointer()
  /// Set by the canvas.
  var zoomCanvas: (CGFloat?) -> Void = { _ in }
  var closeWindow: () -> Void = {}
  /// Copies the picture and closes. Set by the editor.
  var finish: () -> Void = {}
  var copyText: (String) -> Void = { text in
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
  /// The document as last copied, saved or dragged out.
  private var exported: ShotDocument?
  private var discardArmed = false

  /// `defaults` remembers each tool's options. Nil keeps them for this session only.
  init(image: NSImage, defaults: UserDefaults? = nil) {
    let source = ShotRenderer.bitmap(from: image)
    self.source = source
    let width = CGFloat(source?.width ?? 1)
    let height = CGFloat(source?.height ?? 1)
    pixelsPerPoint = image.size.width > 0 ? max(width / image.size.width, 0.1) : 1
    history = ShotHistory(
      ShotDocument(crop: CGRect(x: 0, y: 0, width: width, height: height)))
    self.defaults = defaults
    if let data = defaults?.data(forKey: Self.stylesKey),
      let saved = try? JSONDecoder().decode([String: ShotStyle].self, from: data)
    {
      styles = saved
    }
    exported = history.present
  }

  var bounds: CGRect {
    CGRect(x: 0, y: 0, width: source?.width ?? 1, height: source?.height ?? 1)
  }
  var document: ShotDocument { draft ?? history.present }
  /// Crop mode reveals the whole capture so an earlier crop can be widened again.
  var content: CGRect { pendingCrop == nil ? document.crop : bounds }
  /// Everything on the canvas, in source pixels. A background extends past the capture.
  var visible: CGRect {
    guard let layout = backdropLayout else { return content }
    return CGRect(
      x: content.minX - layout.card.minX, y: content.minY - layout.card.minY,
      width: layout.size.width, height: layout.size.height)
  }
  /// Nil without a background, and while cropping.
  var backdropLayout: ShotBackdropLayout? {
    guard pendingCrop == nil, document.backdrop.background != nil else { return nil }
    return ShotBackdropLayout(
      content: document.crop.size, backdrop: document.backdrop, unit: strokeUnit)
  }
  /// Pixels per unit of stroke. Large captures are shown scaled down, so their marks grow to match.
  var strokeUnit: CGFloat { max(pixelsPerPoint, max(bounds.width, bounds.height) / 1000) }
  /// Export size before resizing.
  var fullSize: CGSize { backdropLayout?.size ?? (pendingCrop ?? document.crop).integral.size }
  var outputSize: CGSize { ShotRenderer.scaled(fullSize, by: document.scale) }
  /// The kind of mark the style controls apply to.
  var styledKind: ShotMark.Kind? {
    editing?.kind ?? selectedMark?.kind ?? ShotMark.Kind(rawValue: tool.rawValue)
  }
  private var styledTool: ShotTool {
    styledKind.flatMap { ShotTool(rawValue: $0.rawValue) } ?? tool
  }
  /// What the options bar shows: the edited or selected mark's options, else the tool's.
  var style: ShotStyle {
    var style = styles[styledTool.rawValue] ?? .standard(for: styledTool)
    guard let mark = editing ?? selectedMark else { return style }
    style.color = mark.color
    style.size = mark.sizeChoice(strokeUnit) ?? style.size
    style.arrow = mark.arrow
    style.oval = mark.oval
    style.filled = mark.filled
    style.hide = mark.hide
    style.magnification = mark.magnification
    style.dim = mark.dim
    style.inPoints = mark.measureScale > 1
    style.textOnly = mark.kind == .pixelate ? !mark.lines.isEmpty : style.textOnly
    return style
  }
  var currentColor: ShotColor { style.color }
  var size: ShotSize { (styles[styledTool.rawValue] ?? .standard(for: styledTool)).size }
  var selectedMark: ShotMark? { document.marks.first { $0.id == selection } }

  func setTool(_ next: ShotTool) {
    guard next != tool else { return }
    endTextEditing()
    commitCrop()
    if next == .crop {
      toolBeforeCrop = tool
      pendingCrop = document.crop
    }
    selection = nil
    draft = nil
    notice = nil
    tool = next
    if next == .highlight || next == .pixelate { findText() }
  }

  /// Changes an option of the current tool and of the mark being edited or selected.
  func setStyle(_ change: (inout ShotStyle) -> Void) {
    var next = style
    change(&next)
    let before = style
    var saved = styles[styledTool.rawValue] ?? .standard(for: styledTool)
    change(&saved)
    styles[styledTool.rawValue] = saved
    if let data = try? JSONEncoder().encode(styles) { defaults?.set(data, forKey: Self.stylesKey) }
    if next.textOnly { findText() }
    let apply = { (mark: inout ShotMark) in
      if mark.kind.hasColor { mark.color = next.color }
      if mark.kind.hasSize, next.size != before.size {
        mark.width = next.size.rawValue * self.strokeUnit
      }
      mark.arrow = next.arrow
      mark.oval = next.oval
      mark.filled = next.filled
      mark.hide = next.hide
      mark.magnification = next.magnification
      mark.dim = next.dim
      mark.measureScale = next.inPoints ? self.pixelsPerPoint : 1
      if mark.kind == .pixelate, next.textOnly != before.textOnly {
        mark.lines = next.textOnly ? ShotGeometry.textLines(self.textLines, in: mark.frame) : []
      }
    }
    if editing != nil {
      apply(&editing!)
    }
    updateSelected(apply)
  }

  func setColor(_ next: ShotColor) { setStyle { $0.color = next } }
  func setSize(_ next: ShotSize) { setStyle { $0.size = next } }
  var strokeWidth: CGFloat { size.rawValue * strokeUnit }

  private func updateSelected(_ change: (inout ShotMark) -> Void) {
    var next = history.present
    guard let index = next.marks.firstIndex(where: { $0.id == selection }) else { return }
    change(&next.marks[index])
    history.commit(next)
  }

  func commit(_ document: ShotDocument) {
    draft = nil
    history.commit(document)
  }

  func commitDraft() {
    if let draft { commit(draft) }
  }

  func finishText(_ text: String, cancelled: Bool = false) {
    guard var mark = editing else { return }
    editing = nil
    guard !cancelled else { return }
    mark.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var next = history.present
    if let index = next.marks.firstIndex(where: { $0.id == mark.id }) {
      if mark.text.isEmpty { next.marks.remove(at: index) } else { next.marks[index] = mark }
    } else if !mark.text.isEmpty {
      next.marks.append(mark)
    }
    commit(next)
  }

  /// A new mark for the current tool.
  func newMark(at point: CGPoint) -> ShotMark? {
    guard let kind = ShotMark.Kind(rawValue: tool.rawValue) else { return nil }
    let style = styles[tool.rawValue] ?? .standard(for: tool)
    var mark = ShotMark(
      kind: kind, start: point, end: point, color: style.color,
      width: style.size.rawValue * strokeUnit)
    // Spotlight corners don't follow the stroke size.
    if !kind.hasSize { mark.width = ShotSize.medium.rawValue * strokeUnit }
    mark.number = history.present.marks.filter { $0.kind == .step }.count + 1
    mark.arrow = style.arrow
    mark.oval = style.oval
    mark.filled = style.filled
    mark.hide = style.hide
    mark.magnification = style.magnification
    mark.dim = style.dim
    mark.measureScale = style.inPoints ? pixelsPerPoint : 1
    if kind == .pen { mark.points = [point] }
    return mark
  }

  /// Snaps a highlight or text-only cover to the text under it, and places a new magnifier's lens.
  func fitted(_ mark: ShotMark) -> ShotMark {
    var mark = mark
    switch mark.kind {
    case .highlight:
      mark.lines = ShotGeometry.textLines(textLines, in: mark.frame)
      mark.isOnDark = isDark(mark.frame)
    case .pixelate where styles[ShotTool.pixelate.rawValue]?.textOnly == true:
      mark.lines = ShotGeometry.textLines(textLines, in: mark.frame)
    case .magnify where mark.lens == .zero:
      // Toward the middle of the picture, clear of the spot itself.
      let reach = mark.length * (1 + mark.magnification) * 0.8
      mark.lens = CGSize(
        width: mark.start.x < content.midX ? reach : -reach,
        height: mark.start.y < content.midY ? reach * 0.6 : -reach * 0.6)
    default: break
    }
    return mark
  }

  private func isDark(_ rect: CGRect) -> Bool {
    guard let area = ShotGeometry.cropRect(rect, in: bounds),
      let cropped = source?.cropping(to: area),
      let context = CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { return false }
    context.interpolationQuality = .medium
    context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return (context.data?.load(as: UInt8.self) ?? 255) < 90
  }

  private func findText() {
    guard textSearch == nil, let source else { return }
    textSearch = Task { [weak self] in
      let lines = await Task.detached(priority: .userInitiated) { () -> [CGRect] in
        let request = VNRecognizeTextRequest()
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: source).perform([request])
        let width = CGFloat(source.width)
        let height = CGFloat(source.height)
        return (request.results ?? []).map { line in
          let box = line.boundingBox
          return CGRect(
            x: box.minX * width, y: (1 - box.maxY) * height, width: box.width * width,
            height: box.height * height)
        }
      }.value
      self?.textLines = lines
    }
  }

  // MARK: Background and size

  func toggleBackgrounds() {
    endTextEditing()
    applyCrop()
    showsBackgrounds.toggle()
  }

  func setBackground(_ id: String?) {
    var next = document.backdrop
    next.background = id
    setBackdrop(next)
  }

  /// `live` previews a value while its slider moves, without adding an undo step.
  func setBackdrop(_ backdrop: ShotBackdrop, live: Bool = false) {
    endTextEditing()
    applyCrop()
    var next = history.present
    next.backdrop = backdrop
    if live { draft = next } else { commit(next) }
  }

  func setScale(_ scale: CGFloat) {
    guard scale.isFinite else { return }
    var next = history.present
    next.scale = min(max(scale, 0.05), 2)
    commit(next)
  }

  func setCropRatio(_ ratio: CGFloat?) {
    cropRatio = ratio
    if let ratio, let crop = pendingCrop { pendingCrop = ShotGeometry.fit(ratio, in: crop) }
  }

  /// Types an exact crop size, keeping the top left corner where it fits.
  func setCropSize(width: CGFloat? = nil, height: CGFloat? = nil) {
    guard let crop = pendingCrop else { return }
    var size = CGSize(width: width ?? crop.width, height: height ?? crop.height)
    if let cropRatio {
      if width != nil { size.height = size.width / cropRatio } else { size.width = size.height * cropRatio }
      let fit = min(1, bounds.width / max(size.width, 1), bounds.height / max(size.height, 1))
      size = CGSize(width: size.width * fit, height: size.height * fit)
    }
    size.width = min(max(size.width.rounded(), 1), bounds.width)
    size.height = min(max(size.height.rounded(), 1), bounds.height)
    pendingCrop = ShotGeometry.move(CGRect(origin: crop.origin, size: size), by: .zero, in: bounds)
  }

  func resetCrop() {
    cropRatio = nil
    pendingCrop = bounds
  }

  func deleteSelection() {
    var next = history.present
    next.marks.removeAll { $0.id == selection }
    next.renumber()
    selection = nil
    commit(next)
  }

  private func commitCrop() {
    guard let pendingCrop else { return }
    self.pendingCrop = nil
    cropRatio = nil
    var next = history.present
    next.crop = ShotGeometry.cropRect(pendingCrop, in: bounds) ?? next.crop
    commit(next)
  }

  func applyCrop() {
    guard tool == .crop else { return }
    commitCrop()
    tool = toolBeforeCrop
  }

  func cancelCrop() {
    pendingCrop = nil
    cropRatio = nil
    applyCrop()
  }

  func undo() { step { $0.undo() } }
  func redo() { step { $0.redo() } }

  private func step(_ change: (inout ShotHistory) -> Void) {
    draft = nil
    selection = nil
    change(&history)
    if tool == .crop { pendingCrop = history.present.crop }
  }

  /// Adds a copy of the selected mark, offset so it can be seen.
  func duplicateSelection() {
    guard let mark = selectedMark else { return }
    var copy = mark.moved(by: CGSize(width: 12 * strokeUnit, height: 12 * strokeUnit))
    copy.id = UUID()
    var next = history.present
    next.marks.append(copy)
    next.renumber()
    commit(next)
    selection = copy.id
  }

  func nudge(by delta: CGSize) {
    updateSelected { $0 = $0.moved(by: delta) }
  }

  /// Puts a measurement of the matching run under the pointer on the picture.
  func measure(at point: CGPoint, horizontal: Bool) {
    guard let mark = measurement(at: point, horizontal: horizontal) else { return }
    var next = history.present
    next.marks.append(mark)
    commit(next)
  }

  func measurement(at point: CGPoint, horizontal: Bool) -> ShotMark? {
    guard let source, let span = ShotPixels.span(at: point, horizontal: horizontal, in: source),
      var mark = newMark(at: point), mark.kind == .ruler
    else { return nil }
    mark.start = CGPoint(
      x: horizontal ? span.lowerBound : point.x, y: horizontal ? point.y : span.lowerBound)
    mark.end = CGPoint(
      x: horizontal ? span.upperBound : point.x, y: horizontal ? point.y : span.upperBound)
    return mark
  }

  func copyColor() {
    guard let hex = pointer.hex else { return }
    copyText(hex)
    notice = "Copied \(hex)"
  }

  /// Copies the text or QR code in an area of the capture, or in everything kept.
  @discardableResult func readText(in area: CGRect? = nil) -> Task<Void, Never>? {
    guard let source, let rect = ShotGeometry.cropRect(area ?? document.crop, in: bounds) else {
      return nil
    }
    // Covered areas stay covered: read the picture as it will be exported.
    var flat = history.present
    flat.backdrop = ShotBackdrop()
    flat.scale = 1
    flat.crop = rect
    guard let pixels = ShotRenderer.render(source, document: flat) else { return nil }
    notice = "Reading…"
    return Task { [weak self] in
      let text = await Task.detached(priority: .userInitiated) {
        (try? ShotRecognition.read(pixels)) ?? ""
      }.value
      guard let self else { return }
      if text.isEmpty {
        notice = "No text or QR code found"
      } else {
        copyText(text)
        notice = "Copied \(text.count) characters"
      }
    }
  }

  /// Covers text that looks like an address, number or key with black boxes, as one undo step.
  @discardableResult func hideSensitive() -> Task<Void, Never>? {
    guard let source else { return nil }
    notice = "Looking for private text…"
    return Task { [weak self] in
      let areas = await Task.detached(priority: .userInitiated) {
        (try? ShotRecognition.sensitiveAreas(source)) ?? []
      }.value
      guard let self else { return }
      var next = history.present
      next.marks += areas.map {
        ShotMark(kind: .redact, start: $0.origin, end: CGPoint(x: $0.maxX, y: $0.maxY))
      }
      commit(next)
      notice =
        areas.isEmpty
        ? "Nothing private found. Check by eye."
        : "Covered \(areas.count) \(areas.count == 1 ? "item" : "items"). Check for anything missed."
    }
  }

  var hasUnexportedEdits: Bool { history.present != exported }
  func markExported() { exported = history.present }

  /// Escape past everything else. Edits that exist nowhere else need a second press.
  func requestClose() {
    if hasUnexportedEdits, !discardArmed {
      discardArmed = true
      notice = "Press Esc again to discard your edits, or ⌘C to copy them"
    } else {
      closeWindow()
    }
  }

  /// Commits anything in progress and flattens to an image at the capture's own resolution.
  func export() -> NSImage? {
    endTextEditing()
    applyCrop()
    draft = nil
    guard let source, let output = ShotRenderer.render(source, document: history.present, unit: strokeUnit)
    else {
      return nil
    }
    let rep = NSBitmapImageRep(cgImage: output)
    rep.size = CGSize(
      width: CGFloat(output.width) / pixelsPerPoint, height: CGFloat(output.height) / pixelsPerPoint
    )
    let image = NSImage(size: rep.size)
    image.addRepresentation(rep)
    return image
  }
}

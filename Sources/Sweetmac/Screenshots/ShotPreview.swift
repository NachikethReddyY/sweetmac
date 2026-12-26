import SwiftUI

struct ShotRecordingPreview: View {
  let file: ShotFile
  let id: UUID
  let open: () -> Void
  let close: () -> Void
  @State private var thumbnail: CGImage?

  var body: some View {
    VStack(spacing: 0) {
      Color.black
        .overlay {
          if let thumbnail {
            Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
          } else {
            Image(systemName: "film").font(.title).foregroundStyle(.white.opacity(0.75))
          }
        }
        .frame(width: 244, height: 136)
        .overlay {
          FileDrag(urls: [file.url], id: id, dragType: nil, select: {}, copy: open,
            picture: {
              if let thumbnail { return NSImage(cgImage: thumbnail, size: NSSize(width: 122, height: 68)) }
              return NSWorkspace.shared.icon(forFile: file.url.path)
            }, keepsWindow: true)
        }
        .help("Drag the original movie, or double-click to open Studio")
      HStack(spacing: 9) {
        Label("Drag original", systemImage: "hand.draw").foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Button(action: open) { Text("Edit") }.help("Open Studio")
        Button(action: close) { Image(systemName: "xmark") }.help("Dismiss").accessibilityLabel("Dismiss")
      }
      .font(.callout)
      .buttonStyle(.borderless)
      .padding(.horizontal, 12).padding(.vertical, 10)
    }
    .frame(width: 244)
    .background(.regularMaterial)
    .clipShape(RoundedRectangle(cornerRadius: 14))
    .task(id: file.id) { thumbnail = await file.thumbnail(size: 490) }
  }
}

struct PinnedShot: View {
  let image: NSImage
  @State private var opacity = 1.0
  var body: some View {
    Image(nsImage: image).resizable().scaledToFit().opacity(opacity)
      .contextMenu {
        Button("Copy") { ScreenshotController.shared.copy(image) }
        Button("Edit") { ScreenshotController.shared.openEditor(image) }
        Button("Copy Text or QR Code") { ScreenshotController.shared.readImage(image) }
        Button("Save PNG…") { ScreenshotController.shared.save(image) }
        SendToMenu(kind: .picture) { (try? ScreenshotController.png(image)).map(Payload.image) }
        Picker("Opacity", selection: $opacity) {
          ForEach([1.0,0.75,0.5,0.25],id: \.self) { Text($0,format:.percent) }
        }
      }
  }
}

struct ShotPreview: View {
  static let width: CGFloat = 264
  let image: NSImage
  let controller: ScreenshotController
  let id: UUID
  let job: ShotJob?
  private let picture: NSImage
  private let height: CGFloat
  @State private var hover: Bool
  @AppStorage("shotCard") private var layout = ShotCardLayout.standard
  @Environment(\.accessibilityReduceMotion) private var reduce

  init(
    image: NSImage, controller: ScreenshotController, id: UUID = UUID(), job: ShotJob? = nil,
    hover: Bool = false
  ) {
    self.image = image
    self.controller = controller
    self.id = id
    self.job = job
    picture = Self.thumbnail(image)
    let ratio = image.size.height / max(1, image.size.width)
    height = min(200, max(150, (Self.width * ratio).rounded()))
    _hover = State(initialValue: hover)
  }

  /// Blurring a full display capture on every hover would be slow.
  private static func thumbnail(_ image: NSImage) -> NSImage {
    let longest = max(image.size.width, image.size.height)
    guard longest > 0, let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    else { return image }
    let scale = min(1, 800 / CGFloat(max(pixels.width, pixels.height)))
    let size = CGSize(
      width: max(1, CGFloat(pixels.width) * scale), height: max(1, CGFloat(pixels.height) * scale))
    guard scale < 1,
      let context = CGContext(
        data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return image }
    context.interpolationQuality = .high
    context.draw(pixels, in: CGRect(x: 0, y: 0, width: Int(size.width), height: Int(size.height)))
    return context.makeImage().map { NSImage(cgImage: $0, size: size) } ?? image
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    ZStack {
      // Fills the space beside very wide or tall captures.
      Image(nsImage: picture).resizable().scaledToFill()
        .frame(width: Self.width, height: height).blur(radius: 24, opaque: true)
      Image(nsImage: picture).resizable().scaledToFit()
        .frame(width: Self.width, height: height).blur(radius: hover ? 12 : 0)
      Color.black.opacity(hover ? 0.34 : 0)
      if hover {
        ShotCardSlots { slot in control(slot) }
      }
      if let job {
        ShotCardStatus(job: job, hover: hover).padding(.bottom, 10)
          .frame(maxHeight: .infinity, alignment: .bottom)
      }
    }.frame(width: Self.width, height: height).clipShape(shape)
      .overlay(shape.strokeBorder(.white.opacity(0.35)))
      .overlay(shape.inset(by: -0.5).stroke(.black.opacity(0.18), lineWidth: 0.5))
      .contentShape(shape)
      .onTapGesture { perform(.edit) }
      // Without its own preview the drag shows the whole card, buttons and all.
      .onDrag { provider() } preview: {
        Image(nsImage: picture).resizable().scaledToFit().frame(maxWidth: 160, maxHeight: 120)
      }
      .onHover { hover = $0 }
      .animation(reduce ? nil : .easeOut(duration: 0.15), value: hover)
      .accessibilityElement(children: .contain).accessibilityLabel("Screenshot preview")
      .accessibilityAction(named: "Copy") { perform(.copy) }
      .accessibilityAction(named: "Save") { perform(.save) }
      .accessibilityAction(named: "Edit") { perform(.edit) }
      .accessibilityAction(named: "Close") { perform(.close) }
      .contextMenu {
        ForEach([ShotCardAction.copy, .save, .edit, .pin, .text]) { action in
          Button(action.title, systemImage: action.symbol) { perform(action) }
        }
        Button("Save Original PNG…") { controller.save(image) }
        SendToMenu(kind: job == nil ? .picture : .pictureFile) {
          // The archived capture outlives the optimized copy, which goes when Sweetmac quits.
          job.map { .files([$0.source]) } ?? (try? ScreenshotController.png(image)).map(Payload.image)
        }
        Divider()
        if job != nil {
          Button("Show in Finder", systemImage: "folder") { perform(.finder) }
          Button("Move to Trash", systemImage: "trash") { perform(.trash) }
        }
        Button("Customize Buttons…", systemImage: "slider.horizontal.3") {
          controller.showSettings()
        }
        Button("Close", systemImage: "xmark") { perform(.close) }
      }
  }

  @ViewBuilder private func control(_ slot: ShotCardLayout.Slot) -> some View {
    let action = layout[slot]
    let label = ShotCardLabel(action: action, pill: slot.isPill)
    let style = ShotCardButtonStyle(pill: slot.isPill)
    switch action {
    case .none: EmptyView()
    case .share:
      Group {
        if let job {
          ShareLink(item: job.current) { label }
        } else {
          ShareLink(
            item: Image(nsImage: image),
            preview: SharePreview("Screenshot", image: Image(nsImage: picture))
          ) { label }
        }
      }.buttonStyle(style).help("Share").accessibilityLabel("Share")
    default:
      // Files opened without a saved capture have nothing to reveal or trash.
      if job != nil || (action != .finder && action != .trash) {
        Button { perform(action) } label: { label }
          .buttonStyle(style).help(action.title).accessibilityLabel(action.title)
      }
    }
  }

  private func perform(_ action: ShotCardAction) {
    switch action {
    case .copy: if controller.copy(image) { controller.dismiss(id) }
    case .save:
      if let job {
        controller.save(job) { controller.dismiss(id) }
      } else {
        controller.saveNow(image)
      }
    case .edit:
      controller.openEditor(image)
      controller.dismiss(id)
    case .pin:
      controller.pin(image)
      controller.dismiss(id)
    case .text: controller.readImage(image)
    case .finder: if let job { NSWorkspace.shared.activateFileViewerSelecting([job.source]) }
    case .trash:
      guard let job else { return }
      CaptureArchive.shared.trash(CaptureArchive.shared.files.filter { $0.url == job.source })
      ShotOptimizer.shared.remove(job)
      controller.dismiss(id)
    case .close: controller.dismiss(id)
    case .share, .none: break
    }
  }

  private func provider() -> NSItemProvider {
    if let url = job?.current, let provider = Self.provider(file: url) { return provider }
    return NSItemProvider(object: image)
  }

  /// Offers the file's contents and also where it is, which shelves and Finder ask for.
  static func provider(file url: URL) -> NSItemProvider? {
    guard let provider = NSItemProvider(contentsOf: url) else { return nil }
    provider.registerObject(url as NSURL, visibility: .all)
    return provider
  }
}

/// Optimization result between the lower corner buttons. Its menu reverts or converts.
private struct ShotCardStatus: View {
  @ObservedObject var job: ShotJob
  let hover: Bool
  var body: some View {
    if hover {
      Menu {
        if job.pending {
          Button("Cancel Optimization") { job.revert() }
        } else {
          if job.output != nil { Button("Revert to Original") { job.revert() } }
          Section("Optimize as") {
            ForEach(job.formats, id: \.self) { format in
              Button(format) {
                job.format = format
                ShotOptimizer.shared.optimize(job)
              }
            }
          }
        }
      } label: {
        HStack(spacing: 4) {
          Text(job.status).lineLimit(1).truncationMode(.tail)
          Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
        }.font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
          .shadow(color: .black.opacity(0.4), radius: 2)
          .frame(height: 28).contentShape(Rectangle())
      }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .frame(maxWidth: 170).fixedSize(horizontal: false, vertical: true)
        .help("Revert or change format")
    } else if job.pending {
      HStack(spacing: 5) {
        ProgressView().controlSize(.mini)
        Text("Optimizing")
      }.font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
        .padding(.horizontal, 9).frame(height: 22)
        .background(.black.opacity(0.55), in: Capsule()).environment(\.colorScheme, .dark)
    }
  }
}

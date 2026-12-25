import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Small pictures of files, drawn by macOS in its own process and only for what is on screen.
@MainActor final class PeekPictures {
  static let shared = PeekPictures()
  private let made: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 600
    return cache
  }()
  private var kinds: [String: NSImage] = [:]

  /// The plain icon for a kind of file, ready at once.
  func icon(_ item: PeekItem) -> NSImage {
    let type = item.info.type
    if let known = kinds[type.identifier] { return known }
    let icon = NSWorkspace.shared.icon(for: type)
    if kinds.count < 500 { kinds[type.identifier] = icon }
    return icon
  }

  private func key(_ item: PeekItem, _ side: CGFloat) -> NSString {
    "\(item.url?.path ?? "")|\(item.info.modified?.timeIntervalSince1970 ?? 0)|\(Int(side))" as NSString
  }

  func ready(_ item: PeekItem, side: CGFloat) -> NSImage? { made.object(forKey: key(item, side)) }

  /// Nothing is asked for inside archives, or where it would download from the cloud.
  func request(
    _ item: PeekItem, side: CGFloat, scale: CGFloat, done: @escaping @MainActor (NSImage) -> Void
  ) -> QLThumbnailGenerator.Request? {
    guard let url = item.url, !item.info.isCloudOnly, !item.info.isLink, item.info.isRegular || item.info.isFolder else { return nil }
    let request = QLThumbnailGenerator.Request(
      fileAt: url, size: CGSize(width: side, height: side), scale: scale,
      representationTypes: item.info.isFolder ? .icon : [.icon, .thumbnail])
    request.iconMode = side <= 20
    let name = key(item, side)
    QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] picture, _ in
      guard let image = picture?.nsImage else { return }
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          self?.made.setObject(image, forKey: name)
          done(image)
        }
      }
    }
    return request
  }

  func cancel(_ request: QLThumbnailGenerator.Request?) {
    if let request { QLThumbnailGenerator.shared.cancel(request) }
  }
}

/// An image view that looks after its own request, so scrolling past cancels it.
final class PeekPicture: NSImageView {
  private var request: QLThumbnailGenerator.Request?
  private weak var item: PeekItem?
  private var side: CGFloat = 0

  func show(_ item: PeekItem, side: CGFloat) {
    guard item !== self.item || side != self.side else { return }
    clear()
    (self.item, self.side) = (item, side)
    imageScaling = .scaleProportionallyUpOrDown
    alphaValue = item.info.isHidden ? 0.5 : 1
    let pictures = PeekPictures.shared
    if let ready = pictures.ready(item, side: side) {
      image = ready
      return
    }
    image = pictures.icon(item)
    request = pictures.request(item, side: side, scale: window?.backingScaleFactor ?? 2) { [weak self, weak item] picture in
      guard let self, let item, self.item === item, self.side == side else { return }
      self.image = picture
      self.request = nil
    }
  }

  func clear() {
    PeekPictures.shared.cancel(request)
    (request, item, image) = (nil, nil, nil)
  }
}

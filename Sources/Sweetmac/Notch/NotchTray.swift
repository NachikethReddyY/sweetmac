import QuickLookThumbnailing
import SwiftUI

/// Files parked in the notch, to drag out again later or save in another format.
struct TrayPage: View {
  @ObservedObject var controller: NotchController
  @ObservedObject var shelf: NotchShelf
  @State private var selection: Set<URL> = []
  @State private var opened: URL?
  @State private var hovered: URL?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Group {
      if let opened { detail(opened) } else if shelf.files.isEmpty { empty } else { files }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .opacity(controller.dropping && !shelf.files.isEmpty ? 0 : 1)
    .overlay {
      // The drop zone, which says so while something is on its way.
      let zone = RoundedRectangle(cornerRadius: 16, style: .continuous)
      zone.fill(Color.accentColor.opacity(controller.dropping ? 0.18 : 0)).allowsHitTesting(false)
      zone.strokeBorder(
        controller.dropping ? Color.accentColor : .white.opacity(0.14),
        style: StrokeStyle(lineWidth: controller.dropping ? 2 : 1, dash: [5, 4])
      ).allowsHitTesting(false)
      if controller.dropping && !shelf.files.isEmpty { invitation.allowsHitTesting(false) }
    }
    .animation(reduceMotion ? .easeOut(duration: 0.15) : NotchStyle.spring, value: controller.dropping)
    .animation(reduceMotion ? nil : NotchStyle.spring, value: shelf.files)
  }

  private var invitation: some View {
    VStack(spacing: 5) {
      Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 22))
        .symbolEffect(.bounce, value: reduceMotion ? false : controller.dropping)
      Text("Release to keep it here").font(.system(size: 12, weight: .semibold))
    }
  }

  @ViewBuilder private var empty: some View {
    if controller.dropping {
      invitation
    } else {
      VStack(spacing: 5) {
        Image(systemName: "tray.and.arrow.down").font(.system(size: 20))
        Text("Drop files, text or links here").font(.system(size: 12, weight: .semibold))
      }.foregroundStyle(.secondary)
    }
  }

  private var files: some View {
    HStack(alignment: .bottom, spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(shelf.files, id: \.self) { url in tile(url) }
        }.padding(10)
      }
      HStack(spacing: 6) {
        if let one = selection.first, selection.count == 1 {
          NotchRound(title: "Quick Look", symbol: "eye", side: 26) { DockFileMenu.look(one) }
        }
        if !selection.isEmpty { NotchRound(title: "Send to…", symbol: "paperplane", side: 26, action: send) }
        NotchRound(title: selection.count == shelf.files.count ? "Select none" : "Select all", symbol: "checkmark.circle", side: 26) {
          selection = selection.count == shelf.files.count ? [] : Set(shelf.files)
        }
        NotchRound(title: "Take out of the tray", symbol: "trash", side: 26) {
          shelf.remove(files: selection)
          selection = []
        }.disabled(selection.isEmpty).opacity(selection.isEmpty ? 0.35 : 1)
      }.padding(10)
    }
  }

  /// The same places as the right-click menu's Send To.
  private func send() {
    let files = Payload.files(shelf.files.filter(selection.contains))
    guard let menu = SendTo.menu(for: SendKind(files), load: { files }) else { return NSSound.beep() }
    // The notch stays open under the menu.
    controller.sliding = true
    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    controller.sliding = false
  }

  private func batch(_ url: URL) -> [URL] {
    selection.contains(url) ? shelf.files.filter(selection.contains) : [url]
  }

  private func tile(_ url: URL) -> some View {
    VStack(spacing: 4) {
      TrayThumbnail(url: url).frame(width: 48, height: 40)
      // Cut in the middle, so the start and the extension both stay.
      Text(url.lastPathComponent).font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
        .frame(width: 72, height: 14)
    }
    .padding(5)
    .background(.white.opacity(selection.contains(url) ? 0.16 : hovered == url ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8))
    .onHover { hovered = $0 ? url : hovered == url ? nil : hovered }
    .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
    .overlay {
      FileDrag(
        urls: batch(url), id: UUID(), dragType: "com.sweetmac.notchtray",
        select: {
          if NSEvent.modifierFlags.contains(.command) {
            selection.formSymmetricDifference([url])
          } else {
            selection = [url]
            opened = NotchShelf.isImage(url) ? url : nil
          }
        },
        copy: { NSWorkspace.shared.open(url) },
        currentURLs: { batch(url) },
        picture: { NSWorkspace.shared.icon(forFile: url.path) }, keepsWindow: true,
        menu: {
          DockFileMenu.make(
            batch(url),
            remove: { gone in
              shelf.remove(files: Set(gone))
              selection.subtract(gone)
            }, removeTitle: "Take Out of the Tray", changed: { shelf.prune() })
        })
    }
    .help(url.lastPathComponent)
    .accessibilityElement(children: .ignore).accessibilityLabel(url.lastPathComponent)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { NSWorkspace.shared.open(url) }
  }

  private func detail(_ url: URL) -> some View {
    VStack(spacing: 10) {
      HStack(spacing: 10) {
        TrayThumbnail(url: url).frame(width: 34, height: 34)
        VStack(alignment: .leading, spacing: 1) {
          Text(url.lastPathComponent).font(.system(size: 12, weight: .semibold)).lineLimit(1)
          Text(Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0).formatted(.byteCount(style: .file)))
            .font(.system(size: 10)).foregroundStyle(.secondary)
        }
        Spacer()
        NotchRound(title: "Back to the tray", symbol: "xmark", side: 24) { opened = nil }
      }
      HStack(spacing: 8) {
        ForEach(NotchShelf.ImageFormat.allCases) { format in
          Button {
            Task.detached(priority: .userInitiated) {
              let made = NotchShelf.convert(url, to: format.type)
              await MainActor.run {
                if let made { shelf.add(files: [made]) } else { NSSound.beep() }
                opened = nil
              }
            }
          } label: {
            VStack(spacing: 3) {
              Image(systemName: format == .pdf ? "doc.richtext" : "photo")
              Text(format.rawValue).font(.system(size: 10, weight: .bold))
            }
            .frame(maxWidth: .infinity).frame(height: 40)
            .background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
          }.buttonStyle(.islandTile).help("Save a copy as \(format.rawValue)")
        }
      }
    }.padding(12)
  }
}

struct TrayThumbnail: View {
  let url: URL
  @State private var image: NSImage?

  var body: some View {
    Image(nsImage: image ?? NSWorkspace.shared.icon(forFile: url.path)).resizable().aspectRatio(contentMode: .fit)
      .task(id: url) {
        let request = QLThumbnailGenerator.Request(
          fileAt: url, size: CGSize(width: 64, height: 64), scale: 2, representationTypes: .thumbnail)
        image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
      }
  }
}

import QuickLookThumbnailing
import SwiftUI

/// Files parked in the notch, to drag out again later or save in another format.
struct TrayPage: View {
  @ObservedObject var controller: NotchController
  @ObservedObject var shelf: NotchShelf
  @State private var selection: Set<URL> = []
  @State private var opened: URL?

  var body: some View {
    Group {
      if let opened { detail(opened) } else if shelf.files.isEmpty { empty } else { files }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(.white.opacity(controller.dropping ? 0.6 : 0.14), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
  }

  private var empty: some View {
    VStack(spacing: 5) {
      Image(systemName: "tray.and.arrow.down").font(.system(size: 20))
      Text("Drop files here").font(.system(size: 12, weight: .semibold))
    }.foregroundStyle(.secondary)
  }

  private var files: some View {
    HStack(alignment: .bottom, spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(shelf.files, id: \.self) { url in tile(url) }
        }.padding(10)
      }
      HStack(spacing: 6) {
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

  private func batch(_ url: URL) -> [URL] {
    selection.contains(url) ? shelf.files.filter(selection.contains) : [url]
  }

  private func tile(_ url: URL) -> some View {
    VStack(spacing: 4) {
      TrayThumbnail(url: url).frame(width: 48, height: 40)
      Text(url.lastPathComponent).font(.system(size: 10)).lineLimit(2).multilineTextAlignment(.center)
        .frame(width: 66, height: 28, alignment: .top)
    }
    .padding(5)
    .background(.white.opacity(selection.contains(url) ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 8))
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
          }.buttonStyle(.plain).help("Save a copy as \(format.rawValue)")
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

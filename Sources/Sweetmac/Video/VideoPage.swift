import SwiftUI

struct VideoPage: View {
  @ObservedObject var controller: VideoController
  @State private var address = ""

  @MainActor init() { controller = .shared }

  var body: some View {
    Form {
      if let problem = controller.problem {
        Section { Text(problem).foregroundStyle(.red) }
      }
      if controller.tools.downloader == nil {
        Section {
          LabeledContent(controller.installing ? "Setting up yt-dlp…" : "yt-dlp does the downloading") {
            if controller.installing {
              ProgressView().controlSize(.small)
            } else {
              Button("Get yt-dlp", action: controller.install).primaryAction()
            }
          }
        }
      }
      Section {
        HStack {
          TextField("Link", text: $address, prompt: Text("Paste a video link")).labelsHidden()
            .onSubmit(start)
            .onChange(of: address) { _, text in controller.look(text) }
          Button("Download", action: start).primaryAction()
            .disabled(VideoCommand.link(address) == nil || controller.tools.downloader == nil)
        }
        if let preview = controller.preview { VideoPreviewRow(preview: preview) }
        Picker("Quality", selection: $controller.quality) {
          ForEach(VideoQuality.allCases) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        LabeledContent("Save to") {
          HStack {
            Text(controller.folder.lastPathComponent).foregroundStyle(.secondary)
            Button("Choose…", action: choose)
          }
        }
      } footer: {
        Text("Download only videos that are yours or that you have permission to keep.")
      }
      if !controller.downloads.isEmpty {
        Section {
          ForEach(controller.downloads) { VideoRow(item: $0, controller: controller) }
        } header: {
          HStack {
            Text("Downloads")
            Spacer()
            Button("Clear Finished", action: controller.clear).buttonStyle(.link)
          }
        }
      }
      if controller.tools.downloader != nil {
        Section {
          if controller.tools.ffmpeg == nil {
            Text("Install ffmpeg to get more than low resolutions: brew install ffmpeg").textSelection(.enabled)
          }
          if controller.tools.runtime == nil {
            Text("YouTube also needs Deno: brew install deno").textSelection(.enabled)
          }
          LabeledContent("If a site stops working, get the newest yt-dlp") {
            if controller.installing {
              ProgressView().controlSize(.small)
            } else {
              Button("Update", action: controller.install)
            }
          }
        }
      }
    }
    .formStyle(.grouped)
    .onAppear {
      controller.refreshTools()
      if address.isEmpty, let link = VideoController.copiedLink(), VideoCommand.isYouTube(link) {
        address = link.absoluteString
      }
      controller.look(address)
    }
  }

  private func start() {
    if controller.download(address) { address = "" }
  }

  private func choose() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.directoryURL = controller.folder
    if panel.runModal() == .OK, let url = panel.url { controller.folder = url }
  }
}

private struct VideoPreviewRow: View {
  let preview: VideoPreview

  var body: some View {
    HStack(spacing: 12) {
      AsyncImage(url: preview.thumbnail) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: {
        Image(systemName: "film").font(.title2).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
      }
      .frame(width: 128, height: 72).clipShape(RoundedRectangle(cornerRadius: 8))
      VStack(alignment: .leading, spacing: 4) {
        if preview.loading {
          ProgressView().controlSize(.small)
        } else if preview.failed {
          Text("Couldn’t read that page. Downloading may still work.").foregroundStyle(.secondary)
        } else {
          Text(preview.title).font(.headline).lineLimit(2)
          Text(preview.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      Spacer(minLength: 0)
    }
  }
}

private struct VideoRow: View {
  let item: VideoDownload
  let controller: VideoController

  var body: some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 4) {
        Text(item.title).lineLimit(1).truncationMode(.middle).help(item.link.absoluteString)
        switch item.state {
        case .starting:
          ProgressView().progressViewStyle(.linear)
          detail("Looking up the video…")
        case .downloading(let share, let speed):
          ProgressView(value: share)
          detail("\(Int(share * 100))%" + (speed.isEmpty ? "" : " · \(speed)"))
        case .finishing:
          ProgressView().progressViewStyle(.linear)
          detail("Finishing…")
        case .done(let file): detail("\(item.quality.rawValue) · \(file.pathExtension.uppercased())")
        case .failed(let text):
          Text(text).font(.caption).foregroundStyle(.red).lineLimit(3).textSelection(.enabled).help(text)
        case .cancelled: detail("Cancelled")
        }
      }
      Spacer(minLength: 0)
      if item.active {
        Button("Cancel", systemImage: "xmark.circle.fill") { controller.cancel(item.id) }
          .labelStyle(.iconOnly).buttonStyle(.borderless)
      } else if case .done(let file) = item.state {
        SendToMenu(.files([file])).fixedSize()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
      }
    }
  }

  private func detail(_ text: String) -> some View {
    Text(text).font(.caption).foregroundStyle(.secondary).monospacedDigit()
  }
}

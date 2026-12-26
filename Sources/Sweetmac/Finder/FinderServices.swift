import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Receives the Finder menu items and asks whatever they need to know.
@MainActor final class FinderServices: NSObject {
  static let shared = FinderServices()

  /// The one message every entry in build.sh sends; its user data says which.
  @objc func finderTool(
    _ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString?>
  ) {
    let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    guard let tool = FinderTool(rawValue: userData), let urls, !urls.isEmpty else { return }
    // Answer macOS first, so a dialog can't time the service out.
    DispatchQueue.main.async { self.run(tool, urls) }
  }

  private func run(_ tool: FinderTool, _ urls: [URL]) {
    guard tool.isOn() else { return tell("“\(tool.title)” is turned off in Sweetmac’s settings") }
    switch tool {
    case .copyPath:
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(FinderActions.paths(urls), forType: .string)
      tell(urls.count == 1 ? "Copied the path" : "Copied \(urls.count) paths")
    case .newText:
      do { NSWorkspace.shared.activateFileViewerSelecting([try FinderActions.newTextFile(at: urls[0])]) }
      catch { show("Couldn’t make the file", error.localizedDescription) }
    case .shelf:
      guard UtilityStore.shared.isEnabled(.notch) else { return tell("Turn on Notch in Sweetmac first") }
      SendTo.send(.files(urls), to: .tray)
    case .rename: rename(urls)
    case .convert: convert(urls)
    }
  }

  private func rename(_ urls: [URL]) {
    // Finder's order is not promised.
    let urls = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    let form = RenameForm()
    let alert = NSAlert()
    alert.messageText = urls.count == 1 ? "Rename 1 item" : "Rename \(urls.count) items"
    alert.accessoryView = fitted(RenameFields(form: form, urls: urls))
    alert.addButton(withTitle: "Rename")
    alert.addButton(withTitle: "Cancel")
    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    do { try FinderActions.rename(form.moves(urls)) } catch { show("Nothing was renamed", error.localizedDescription) }
  }

  private func convert(_ urls: [URL]) {
    let images = urls.contains(where: ImageConverter.recognizes)
    let sounds = urls.contains(where: AudioConverter.recognizes)
    let videos = urls.contains { !ImageConverter.recognizes($0) && !AudioConverter.recognizes($0) }
    let choice = ConvertChoice()
    let alert = NSAlert()
    alert.messageText = urls.count == 1 ? "Convert \(urls[0].lastPathComponent)" : "Convert \(urls.count) files"
    alert.informativeText = "The originals are kept."
    alert.accessoryView = fitted(ConvertFields(choice: choice, images: images, sounds: sounds, videos: videos))
    alert.addButton(withTitle: "Convert")
    alert.addButton(withTitle: "Cancel")
    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    Task {
      let result = await FinderActions.convert(urls, image: choice.image, audio: choice.audio, video: choice.video) {
        ScreenshotController.shared.notify("Converting \($0 + 1) of \(urls.count)…")
      }
      if !result.made.isEmpty { tell(result.made.count == 1 ? "Converted 1 file" : "Converted \(result.made.count) files") }
      if !result.failed.isEmpty { show("Couldn’t convert", result.failed.joined(separator: "\n")) }
    }
  }

  private func fitted(_ view: some View) -> NSView {
    let host = NSHostingView(rootView: view)
    host.setFrameSize(host.fittingSize)
    return host
  }

  private func tell(_ text: String) { ScreenshotController.shared.notify(text) }

  private func show(_ title: String, _ detail: String) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    NSApp.activate(ignoringOtherApps: true)
    alert.runModal()
  }
}

private final class RenameForm: ObservableObject {
  @Published var find = ""
  @Published var replace = ""
  @Published var pattern = "{name}"
  func moves(_ urls: [URL]) -> [(from: URL, to: URL)] {
    FinderActions.renames(urls, find: find, replace: replace, pattern: pattern)
  }
}

private struct RenameFields: View {
  @ObservedObject var form: RenameForm
  let urls: [URL]
  var body: some View {
    let moves = form.moves(urls)
    VStack(alignment: .leading, spacing: 6) {
      TextField("Find", text: $form.find)
      TextField("Replace with", text: $form.replace)
      TextField("Name pattern", text: $form.pattern)
      Text("{name} is the old name, {n} a number. Extensions are kept.").font(.caption).foregroundStyle(.secondary)
      Text(FinderActions.problem(moves) ?? "First: " + moves[0].to.lastPathComponent)
        .font(.caption).lineLimit(1).truncationMode(.middle)
    }.textFieldStyle(.roundedBorder).frame(width: 260)
  }
}

private final class ConvertChoice: ObservableObject {
  @Published var image = ImageFormat.jpg
  @Published var audio = AudioFormat.m4a
  @Published var video: VideoSize? = .full
}

private struct ConvertFields: View {
  @ObservedObject var choice: ConvertChoice
  let images: Bool, sounds: Bool, videos: Bool
  var body: some View {
    Form {
      if images {
        Picker("Images", selection: $choice.image) {
          ForEach(ImageFormat.allCases) { Text($0.rawValue).tag($0) }
        }
      }
      if videos {
        Picker("Videos", selection: $choice.video) {
          ForEach(VideoSize.allCases) { Text("MP4 \($0.rawValue)").tag(Optional($0)) }
          Text("Audio only").tag(VideoSize?.none)
        }
      }
      if sounds || (videos && choice.video == nil) {
        Picker("Audio", selection: $choice.audio) {
          ForEach(AudioFormat.allCases) { Text($0.rawValue).tag($0) }
        }
      }
    }.frame(width: 260, height: 90)
  }
}

struct FinderToolSettings: View {
  var body: some View {
    Section {
      ForEach(FinderTool.allCases) { FinderToolToggle(tool: $0) }
      LabeledContent("Hide items from the menu") {
        Button("Open Keyboard Settings") {
          NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
        }
      }
    } header: {
      Text("Finder Right-Click Menu")
    } footer: {
      Text("Right-click files or folders in Finder; the items may sit under Services. To remove one from the menu, turn it off in Keyboard Shortcuts › Services › Files and Folders. A switch here only stops it from doing anything.")
    }
  }
}

private struct FinderToolToggle: View {
  let tool: FinderTool
  @AppStorage private var on: Bool
  init(tool: FinderTool) {
    self.tool = tool
    _on = AppStorage(wrappedValue: true, tool.key)
  }
  var body: some View { Toggle(tool.title, isOn: $on) }
}

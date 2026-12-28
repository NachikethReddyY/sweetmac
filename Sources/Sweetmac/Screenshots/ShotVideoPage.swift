import AVFoundation
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

struct ShotVideoPage: View {
  let onRecorded: (URL) -> Void
  let onImported: (URL) -> Void
  @AppStorage("shotRecordingFormat") private var format = ShotVideoFormat.mp4
  @ObservedObject private var recorder = ShotRecorder.shared
  @State private var mode = Mode.display
  @State private var display = CGMainDisplayID()
  @State private var window: CGWindowID?
  @State private var windows: [Choice] = []
  @State private var importing = false
  @State private var problem: String?

  init(onRecorded: @escaping (URL) -> Void, onImported: ((URL) -> Void)? = nil) {
    self.onRecorded = onRecorded
    self.onImported = onImported ?? onRecorded
  }

  private enum Mode: String, CaseIterable {
    case display = "Display"
    case window = "Window"
    case area = "Select Area"
    var symbol: String {
      switch self {
      case .display: return "display"
      case .window: return "macwindow"
      case .area: return "viewfinder"
      }
    }
  }

  private struct Choice: Identifiable {
    let id: CGWindowID
    let name: String
  }

  var body: some View {
    Form {
      Section {
        HStack(spacing: 12) {
          ForEach(Mode.allCases, id: \.self) { item in
            Button {
              mode = item
              if item == .window { Task { await loadWindows() } }
            } label: {
              VStack(spacing: 9) {
                Image(systemName: item.symbol).font(.system(size: 27)).foregroundStyle(Color.accentColor)
                  .frame(height: 32)
                Text(item.rawValue).fontWeight(.medium)
              }.frame(maxWidth: .infinity).padding(.vertical, 12).contentShape(Rectangle())
                .overlay(
                  RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, lineWidth: mode == item ? 2 : 0))
            }.buttonStyle(.bordered).accessibilityAddTraits(mode == item ? .isSelected : [])
          }
        }.padding(.vertical, 6)
        if mode == .display, NSScreen.screens.count > 1 {
          Picker("Display", selection: $display) {
            ForEach(NSScreen.screens, id: \.displayID) { Text($0.localizedName).tag($0.displayID) }
          }
        }
        if mode == .window {
          HStack {
            Picker("Window", selection: $window) {
              Text(windows.isEmpty ? "No windows found" : "Choose a window")
                .tag(CGWindowID?.none)
              ForEach(windows) { Text($0.name).tag(CGWindowID?.some($0.id)) }
            }
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await loadWindows() } }
              .labelStyle(.iconOnly)
          }
        }
        if recorder.isActive {
          bigButton(stopTitle, "stop.fill") { recorder.stop() }
            .disabled(recorder.phase == .finishing)
        } else {
          bigButton("Record", "record.circle") { record() }
            .keyboardShortcut(.defaultAction).disabled(mode == .window && window == nil)
        }
        Picker("Format", selection: $format) {
          Text("Video").tag(ShotVideoFormat.mp4)
          Text("GIF").tag(ShotVideoFormat.gif)
        }.pickerStyle(.segmented).disabled(recorder.isActive)
        Picker("Countdown", selection: $recorder.options.countdown) {
          Text("Off").tag(0)
          ForEach([3, 5, 10], id: \.self) { Text("\($0) s").tag($0) }
        }.pickerStyle(.segmented).disabled(recorder.isActive)
        HStack {
          Button("Import Movie…") { importMovie() }.disabled(importing)
          if importing { ProgressView().controlSize(.small) }
        }
      } footer: {
        Text(
          problem
            ?? "Record at up to native resolution. When you stop, drag the original file from its preview or open Studio to edit and export."
        ).foregroundStyle(problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
      }
      Section {
        Toggle("System audio", isOn: $recorder.options.systemAudio)
        Toggle("Microphone", isOn: $recorder.options.microphone)
        Toggle("Camera bubble", isOn: $recorder.options.camera)
      } header: {
        Text("Sound and camera")
      } footer: {
        Text(
          "Your camera is saved inside the recording so you can move or hide it later. Export a copy before you share."
        )
      }.disabled(recorder.isActive)
      Section {
        Toggle(isOn: $recorder.options.smoothCursor) {
          Text("Smooth cursor")
          Text("Resize and smooth the pointer afterwards. The original file has no pointer.")
        }
        Toggle("Highlight clicks", isOn: $recorder.options.showsClicks)
        Toggle("Zoom in on clicks", isOn: $recorder.options.smartZooms)
        Toggle("Keyboard shortcuts", isOn: $recorder.options.shortcuts)
        Picker("Frame rate", selection: $recorder.options.frameRate) {
          Text("30 fps").tag(30)
          Text("60 fps").tag(60)
        }
      } header: {
        Text("Effects")
      } footer: {
        Text(
          "Records ⌘ and ⌃ shortcuts and supported media keys. Text you type never is. macOS asks for Accessibility access the first time."
        )
      }.disabled(recorder.isActive)
    }.formStyle(.grouped).toggleStyle(.switch).tint(.accentColor)
  }

  private func bigButton(_ title: String, _ symbol: String, _ run: @escaping () -> Void)
    -> some View
  {
    Button(action: run) {
      Label(title, systemImage: symbol).font(.system(size: 17, weight: .semibold))
        .frame(maxWidth: .infinity).padding(.vertical, 4)
    }.buttonStyle(.borderedProminent).controlSize(.extraLarge).tint(.red)
  }

  private var stopTitle: String {
    switch recorder.phase {
    case .recording, .paused: return "Stop Recording"
    case .finishing: return "Saving…"
    default: return "Cancel"
    }
  }

  private func record() {
    problem = nil
    switch mode {
    case .display:
      let connected = NSScreen.screens.contains { $0.displayID == display }
      recorder.options.target = .display(connected ? display : CGMainDisplayID())
    case .window:
      guard let window else { return }
      recorder.options.target = .window(window)
    case .area: recorder.options.target = .area
    }
    let output = format
    recorder.start(hiding: NSApp.keyWindow) { file in
      if output == .gif { ScreenshotController.shared.recordedGIF(file) }
      else { onRecorded(file) }
    }
  }

  private func loadWindows() async {
    guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
      problem =
        "Allow Sweetmac in System Settings → Privacy & Security → Screen & System Audio Recording to list windows."
      return
    }
    do {
      let content = try await SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: true)
      let own = ProcessInfo.processInfo.processIdentifier
      windows = content.windows.compactMap { item in
        guard item.windowLayer == 0, item.frame.width >= 100, item.frame.height >= 60,
          let app = item.owningApplication, app.processID != own
        else { return nil }
        let title = item.title ?? ""
        return Choice(
          id: item.windowID,
          name: title.isEmpty || title == app.applicationName
            ? app.applicationName : "\(app.applicationName) — \(title)")
      }
      if !windows.contains(where: { $0.id == window }) { window = windows.first?.id }
      problem = nil
    } catch { problem = error.localizedDescription }
  }

  private func importMovie() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.movie]
    panel.prompt = "Import"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    importing = true
    problem = nil
    Task {
      defer { importing = false }
      do {
        let copy = try await ShotVideoImport.copy(url)
        onImported(copy)
        // Removes the folder only once the movie has been moved out of it.
        rmdir(copy.deletingLastPathComponent().path)
      } catch { problem = error.localizedDescription }
    }
  }
}

enum ShotVideoImport {
  /// The receiver moves the file it gets, so the person's original must stay where it is.
  static func copy(_ url: URL) async throws -> URL {
    _ = try await ShotVideoSource.load(url)
    return try await Task.detached {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      let copy = folder.appendingPathComponent(url.lastPathComponent)
      do { try FileManager.default.copyItem(at: url, to: copy) } catch {
        try? FileManager.default.removeItem(at: folder)
        throw error
      }
      return copy
    }.value
  }
}

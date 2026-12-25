import AVFoundation
import SwiftUI

/// The next few events.
struct NookCalendar: View {
  @ObservedObject var controller: NotchController

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(Date(), format: .dateTime.weekday(.wide).day().month()).font(.system(size: 11, weight: .semibold))
        .foregroundStyle(NotchStyle.orange)
      if !controller.showCalendar {
        NotchPill(title: "Show Calendar", height: 24) { controller.setCalendar(true) }
      } else if controller.events.isEmpty {
        Text("Nothing coming up").font(.system(size: 11)).foregroundStyle(.secondary)
      } else {
        ForEach(controller.events.prefix(3)) { event in
          HStack(spacing: 6) {
            Capsule().fill(Color(nsColor: event.color)).frame(width: 3, height: 24)
            VStack(alignment: .leading, spacing: 0) {
              Text(event.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
              Text(event.start, format: .dateTime.weekday(.abbreviated).hour().minute())
                .font(.system(size: 9)).foregroundStyle(.secondary)
            }
          }
        }
      }
      Spacer(minLength: 0)
    }.frame(maxWidth: .infinity, maxHeight: 118, alignment: .leading)
  }
}

/// A look at yourself before a call. Nothing is recorded or kept.
struct NookMirror: View {
  @State private var looking = false
  @State private var refused = false

  var body: some View {
    ZStack {
      if looking {
        CameraPreview().onTapGesture { looking = false }
      } else {
        NotchStyle.card
        VStack(spacing: 6) {
          Image(systemName: "web.camera").font(.system(size: 22))
          Text(refused ? "Allow the camera in System Settings" : "Mirror")
            .font(.system(size: 10, weight: .semibold)).multilineTextAlignment(.center)
        }.foregroundStyle(.secondary).padding(6)
      }
    }
    .frame(height: 118).frame(maxWidth: .infinity)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .contentShape(Rectangle())
    .onTapGesture {
      Task {
        let allowed = await AVCaptureDevice.requestAccess(for: .video)
        refused = !allowed
        looking = allowed
      }
    }
    .onDisappear { looking = false }
    .accessibilityElement().accessibilityLabel(looking ? "Stop the mirror" : "Start the mirror")
    .accessibilityAddTraits(.isButton)
  }
}

private struct CameraPreview: NSViewRepresentable {
  final class Surface: NSView {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "sweetmac.mirror")

    func start() {
      guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
        session.canAddInput(input)
      else { return }
      session.addInput(input)
      let layer = AVCaptureVideoPreviewLayer(session: session)
      layer.videoGravity = .resizeAspectFill
      // Flipped, as a mirror is.
      layer.connection?.automaticallyAdjustsVideoMirroring = false
      layer.connection?.isVideoMirrored = true
      self.layer = layer
      wantsLayer = true
      queue.async { [session] in session.startRunning() }
    }

    func stop() { queue.async { [session] in session.stopRunning() } }
  }

  func makeNSView(context: Context) -> Surface {
    let view = Surface()
    view.start()
    return view
  }

  func updateNSView(_ view: Surface, context: Context) {}
  static func dismantleNSView(_ view: Surface, coordinator: ()) { view.stop() }
}

/// The Shortcuts app's command line.
enum MacShortcuts {
  static func list() async -> [String] {
    await withCheckedContinuation { done in
      DispatchQueue.global().async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["list"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return done.resume(returning: []) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        done.resume(returning: String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init))
      }
    }
  }

  static func run(_ name: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
    process.arguments = ["run", name]
    try? process.run()
  }
}

struct NookShortcuts: View {
  let picked: [String]

  var body: some View {
    VStack(spacing: 5) {
      if picked.isEmpty {
        Text("Choose shortcuts in Settings → Notch → Widgets").font(.system(size: 10)).foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
      }
      ForEach(picked.prefix(4), id: \.self) { name in
        Button { MacShortcuts.run(name) } label: {
          HStack(spacing: 6) {
            Image(systemName: "play.fill").font(.system(size: 8))
            Text(name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 9).frame(height: 25)
          .background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Run \(name)")
      }
    }.frame(maxWidth: .infinity, maxHeight: 118)
  }
}

/// A scratch note that stays where you left it.
struct NookScratch: View {
  @ObservedObject var controller: NotchController
  @ObservedObject var shelf: NotchShelf
  @FocusState private var focused: Bool

  var body: some View {
    ZStack(alignment: .topLeading) {
      if controller.typing {
        TextEditor(text: $shelf.note).font(.system(size: 11)).scrollContentBackground(.hidden).focused($focused)
          .onAppear { focused = true }
      } else {
        Text(shelf.note.isEmpty ? "Click to jot something down" : shelf.note).font(.system(size: 11))
          .foregroundStyle(shelf.note.isEmpty ? .secondary : .primary)
          .padding(.horizontal, 5).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .contentShape(Rectangle()).onTapGesture { controller.type() }
      }
    }
    .padding(6).frame(height: 118)
    .background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }
}

import AVFoundation
import Combine
import LocalAuthentication
import SwiftUI
import Vision

// Presence is a reason to hide content. Only macOS authentication can reveal it again.
final class GlanceGuard: ObservableObject {
  static let shared = GlanceGuard()
  @Published private(set) var locked = UserDefaults.standard.bool(forKey: "historyHidden") {
    didSet { UserDefaults.standard.set(locked, forKey: "historyHidden") }
  }
  @Published private(set) var monitoring = false
  @Published var message: String?
  @Published var enabled = UserDefaults.standard.bool(forKey: "presenceMonitoring") {
    didSet {
      UserDefaults.standard.set(enabled, forKey: "presenceMonitoring")
      update()
    }
  }
  private var surfaces = Set<UUID>()
  private let camera = PresenceCamera()
  private var timer: Timer?
  private var lastSeen = Date()
  private var observer: AnyCancellable?
  private var installed = false
  private var context: LAContext?

  init() {
    observer = UtilityStore.shared.$installations.sink { [weak self] states in
      guard let self else { return }
      installed = states["glance"] == InstallationState.enabled.rawValue
      if states["glance"] == nil && enabled { enabled = false }
      update()
    }
  }

  func visible(_ id: UUID, _ showing: Bool) {
    if showing { surfaces.insert(id) } else { surfaces.remove(id) }
    update()
  }

  func requestCamera() {
    AVCaptureDevice.requestAccess(for: .video) { granted in
      DispatchQueue.main.async {
        self.message =
          granted ? nil : "Allow Sweetmac in System Settings → Privacy & Security → Camera."
        self.enabled = granted
      }
    }
  }

  private func update() {
    let shouldRun = installed && enabled && !locked && !surfaces.isEmpty
    guard shouldRun != monitoring else { return }
    monitoring = shouldRun
    timer?.invalidate()
    if shouldRun {
      lastSeen = Date()
      camera.start { [weak self] found in
        guard let self, monitoring else { return }
        if found {
          lastSeen = Date()
        } else {
          message = "Camera unavailable. Check camera access in System Settings."
          lock()
        }
      }
      timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
        guard let self else { return }
        if Date().timeIntervalSince(lastSeen) >= 8 { lock() }
      }
    } else {
      camera.stop()
    }
  }

  func lock() {
    locked = true
    update()
  }

  func unlock() {
    guard context == nil else { return }
    let auth = LAContext()
    context = auth
    auth.evaluatePolicy(
      .deviceOwnerAuthentication, localizedReason: "Reveal your Sweetmac clipboard history"
    ) { success, _ in
      DispatchQueue.main.async {
        self.context = nil
        if success {
          self.locked = false
          self.update()
        }
      }
    }
  }
}

private final class PresenceCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
  private let queue = DispatchQueue(label: "sweetmac.presence", qos: .utility)
  private let session = AVCaptureSession()
  private var callback: ((Bool) -> Void)?
  private var lastFrame: TimeInterval = 0

  func start(_ callback: @escaping (Bool) -> Void) {
    queue.async { [self] in
      self.callback = callback
      guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
        let camera = AVCaptureDevice.default(for: .video),
        let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input)
      else {
        DispatchQueue.main.async { callback(false) }
        return
      }
      session.sessionPreset = .low
      session.addInput(input)
      let output = AVCaptureVideoDataOutput()
      output.alwaysDiscardsLateVideoFrames = true
      output.setSampleBufferDelegate(self, queue: queue)
      guard session.canAddOutput(output) else {
        DispatchQueue.main.async { callback(false) }
        return
      }
      session.addOutput(output)
      session.startRunning()
    }
  }

  func stop() {
    queue.async { [self] in
      session.stopRunning()
      session.outputs.forEach { session.removeOutput($0) }
      session.inputs.forEach { session.removeInput($0) }
      callback = nil
    }
  }

  func captureOutput(
    _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    let now = ProcessInfo.processInfo.systemUptime
    guard now - lastFrame > 0.7, let callback else { return }
    lastFrame = now
    let request = VNDetectFaceRectanglesRequest()
    try? VNImageRequestHandler(cmSampleBuffer: sampleBuffer).perform([request])
    if request.results?.isEmpty == false { DispatchQueue.main.async { callback(true) } }
  }
}

private struct HistoryVisibility: NSViewRepresentable {
  class Probe: NSView {
    let id = UUID()
    override func viewDidMoveToWindow() {
      NotificationCenter.default.removeObserver(self)
      if let window {
        NotificationCenter.default.addObserver(
          self, selector: #selector(changed), name: NSWindow.didChangeOcclusionStateNotification,
          object: window)
      }
      changed()
    }
    @objc func changed() {
      let visible = window?.occlusionState.contains(.visible) == true
      DispatchQueue.main.async { [id] in GlanceGuard.shared.visible(id, visible) }
    }
  }
  func makeNSView(context: Context) -> Probe { Probe() }
  func updateNSView(_ nsView: Probe, context: Context) {}
}

struct ProtectedHistory<Content: View>: View {
  @ObservedObject private var privacy = GlanceGuard.shared
  @ViewBuilder let content: () -> Content
  var body: some View {
    Group {
      if privacy.locked {
        VStack(spacing: 12) {
          Image(systemName: "lock.fill").font(.largeTitle)
          Text("History is hidden").font(.headline)
          Button("Unlock History") { privacy.unlock() }.primaryAction()
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(
          .regularMaterial, in: RoundedRectangle(cornerRadius: 22))
      } else {
        content()
      }
    }.background(HistoryVisibility())
  }
}

struct GlanceArtwork: View {
  let active: Bool
  var body: some View {
    ZStack {
      Circle().fill(.cyan.opacity(0.12)).frame(width: 152, height: 152)
      ForEach(0..<3) { i in
        Circle().stroke(.blue.opacity(0.28 - Double(i) * 0.07), lineWidth: 1)
          .frame(width: CGFloat(88 + i * 22)).scaleEffect(active ? 1.12 : 1)
      }
      Image(systemName: "faceid").font(.system(size: 43, weight: .medium)).foregroundStyle(.white)
        .frame(width: 76, height: 76).background(
          .black.gradient, in: RoundedRectangle(cornerRadius: 24)
        )
        .shadow(color: .indigo.opacity(0.35), radius: 12, y: 6)
    }.frame(width: 180, height: 160).accessibilityHidden(true)
  }
}

struct GlanceSettings: View {
  @ObservedObject private var privacy = GlanceGuard.shared
  var body: some View {
    Form {
      Section {
        Toggle(
          isOn: Binding(
            get: { privacy.enabled },
            set: { if $0 { privacy.requestCamera() } else { privacy.enabled = false } })
        ) {
          Text("Hide history when you step away")
          Text(
            "While history is visible, the camera checks for any face. After eight seconds without one, Sweetmac hides both clipboard views."
          )
        }.toggleStyle(.switch)
        if let message = privacy.message {
          Text(message).foregroundStyle(.secondary)
          Link(
            "Camera Settings",
            destination: URL(
              string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
        }
        LabeledContent("Clipboard history") {
          Button(privacy.locked ? "Unlock History" : "Hide Now") {
            if privacy.locked { privacy.unlock() } else { privacy.lock() }
          }.primaryAction()
        }
      } header: {
        Text("Presence")
      } footer: {
        Text(
          "Use Touch ID or your Mac password to reveal history. Camera frames stay on this Mac and are discarded. Glance can’t identify you or unlock macOS. This protects the view only. Saved files and the system clipboard remain accessible."
        )
      }
      Section {
        Link("Open Touch ID & Password Settings",
          destination: URL(string: "x-apple.systempreferences:com.apple.Touch-ID-Settings.extension")!)
      } header: {
        Text("Mac Unlock")
      } footer: {
        Text("Set up Touch ID or Apple Watch Auto Unlock in macOS.")
      }
    }.formStyle(.grouped)
  }
}

import AVFoundation
import ApplicationServices
import Combine
import CoreBluetooth
import EventKit
import IOBluetooth
import SwiftUI

enum Permission: String, CaseIterable, Identifiable {
  case screen = "Screen Recording"
  case accessibility = "Accessibility"
  case microphone = "Microphone"
  case camera = "Camera"
  case bluetooth = "Bluetooth"
  case reminders = "Reminders"
  case calendars = "Calendars"
  case disk = "Full Disk Access"
  enum Status { case allowed, notAsked, off }

  var id: Self { self }
  var isOptional: Bool { self != .screen && self != .accessibility }
  var symbol: String {
    switch self {
    case .screen: "rectangle.inset.filled.badge.record"
    case .accessibility: "accessibility"
    case .microphone: "mic.fill"
    case .camera: "camera.fill"
    case .bluetooth: "airpods"
    case .reminders: "checklist"
    case .calendars: "calendar"
    case .disk: "internaldrive.fill"
    }
  }
  var tint: Color {
    switch self {
    case .screen: .pink
    case .accessibility: .blue
    case .microphone: .orange
    case .camera: .green
    case .bluetooth: .blue
    case .reminders: .indigo
    case .calendars: .red
    case .disk: .gray
    }
  }
  var purpose: String {
    switch self {
    case .screen: "Take screenshots, record your screen and show Sky High the window in front."
    case .accessibility: "Use Hyper Key and App Keys, copy new screenshots with ⌘C, paste into other apps, suggest words as you type and let Sky High read the window in front."
    case .microphone: "Record your voice for dictation, spoken questions to Sky High and screen recordings."
    case .camera: "Show your camera in recordings, and hide history with Glance."
    case .bluetooth: "Show device alerts in the notch and connect paired headphones from Switches."
    case .reminders: "Sync timers to your iPhone and Apple Watch through Apple Reminders."
    case .calendars: "Show today’s events in the menu bar, the notch and beside the Dock."
    case .disk: "Let Mac Care include protected folders in a startup disk scan."
    }
  }
  /// The utilities that stop working without it.
  var tools: [SuitePage] {
    switch self {
    case .screen: [.screenshot, .float, .skyhigh]
    case .accessibility: [.hyperkey, .cleaning, .windows, .switches, .skyhigh, .appkeys, .autocomplete]
    case .microphone, .camera, .bluetooth, .reminders, .calendars, .disk: []
    }
  }
  private var pane: String {
    switch self {
    case .screen: "ScreenCapture"
    case .accessibility: "Accessibility"
    case .microphone: "Microphone"
    case .camera: "Camera"
    case .bluetooth: "Bluetooth"
    case .reminders: "Reminders"
    case .calendars: "Calendars"
    case .disk: "AllFiles"
    }
  }

  var status: Status {
    func media(_ type: AVMediaType) -> Status {
      switch AVCaptureDevice.authorizationStatus(for: type) {
      case .authorized: .allowed
      case .notDetermined: .notAsked
      default: .off
      }
    }
    switch self {
    case .screen: return CGPreflightScreenCaptureAccess() ? .allowed : .off
    case .accessibility: return AXIsProcessTrusted() ? .allowed : .off
    case .microphone: return media(.audio)
    case .camera: return media(.video)
    case .bluetooth:
      // Reading this never brings up the question.
      switch CBManager.authorization {
      case .allowedAlways: return .allowed
      case .notDetermined: return .notAsked
      default: return .off
      }
    case .reminders:
      switch EKEventStore.authorizationStatus(for: .reminder) {
      case .fullAccess: return .allowed
      case .notDetermined: return .notAsked
      default: return .off
      }
    case .calendars:
      switch EKEventStore.authorizationStatus(for: .event) {
      case .fullAccess: return .allowed
      case .notDetermined: return .notAsked
      default: return .off
      }
    case .disk:
      // macOS has no question to ask, but only apps with access can open this file.
      let file = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
      guard file >= 0 else { return .off }
      close(file)
      return .allowed
    }
  }

  func openSettings() {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane)
    {
      NSWorkspace.shared.open(url)
    }
  }

  /// Asks macOS, which also adds Sweetmac to the list in System Settings.
  func request(done: @escaping () -> Void) {
    switch self {
    case .screen:
      if !CGRequestScreenCaptureAccess() { openSettings() }
    case .accessibility:
      let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
      if !AXIsProcessTrustedWithOptions(options as CFDictionary) { openSettings() }
    case .microphone, .camera:
      guard status == .notAsked else { return openSettings() }
      AVCaptureDevice.requestAccess(for: self == .camera ? .video : .audio) { _ in
        DispatchQueue.main.async(execute: done)
      }
    case .bluetooth:
      // Without the usage string, as in tests and bare builds, macOS ends the process for asking.
      guard status == .notAsked, Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil
      else { return openSettings() }
      _ = IOBluetoothDevice.pairedDevices()
      done()
    case .reminders:
      guard status == .notAsked else { return openSettings() }
      Task { @MainActor in
        _ = await AppleReminders.shared.requestAccess()
        done()
      }
    case .calendars:
      guard status == .notAsked else { return openSettings() }
      Task { @MainActor in
        await CalendarController.shared.askForAccess()
        done()
      }
    case .disk: openSettings()
    }
  }
}

struct PermissionsView: View {
  @State private var status: [Permission: Permission.Status] = [:]
  /// macOS applies these two only after the app reopens.
  @State private var needsReopen = false
  private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 14) {
        UtilityIcon(tool: .permissions, size: 52)
        VStack(alignment: .leading, spacing: 2) {
          Text("Permissions").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
          Text(summary).font(.callout).foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 4)
      Form {
        if needsReopen {
          Section {
            LabeledContent {
              Button("Reopen Sweetmac") { Self.reopen() }.primaryAction()
            } label: {
              Text("Turned it on?")
              Text("Reopen Sweetmac to start using it.")
            }
          }
        }
        Section("Needed") { rows(optional: false) }
        Section {
          rows(optional: true)
        } header: {
          Text("Optional")
        } footer: {
          Text("macOS asks before sharing anything. You can turn permissions off at any time in System Settings → Privacy & Security.")
        }
      }.formStyle(.grouped)
    }.frame(maxWidth: 780)
      .onAppear { refresh() }
      .onReceive(timer) { _ in refresh() }
  }

  private var summary: String {
    let missing = Permission.allCases.filter { !$0.isOptional && status[$0] != .allowed }
    return missing.isEmpty
      ? "Everything Sweetmac needs is on."
      : "Turn on \(missing.map(\.rawValue).formatted(.list(type: .and))) to use every utility."
  }

  private func rows(optional: Bool) -> some View {
    ForEach(Permission.allCases.filter { $0.isOptional == optional }) { permission in
      let allowed = status[permission] == .allowed
      HStack(spacing: 12) {
        Image(systemName: permission.symbol).font(.system(size: 14, weight: .semibold))
          .foregroundStyle(.white).frame(width: 30, height: 30)
          .background(permission.tint.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 1) {
          Text(permission.rawValue)
          Text(permission.purpose).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 12)
        if allowed {
          Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
          Button("Open Settings", systemImage: "gearshape") { permission.openSettings() }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .help("Open \(permission.rawValue) in System Settings")
        } else {
          Button("Allow…") {
            permission.request { refresh() }
            if permission == .screen || permission == .disk { needsReopen = true }
          }.primaryAction().accessibilityLabel("Allow \(permission.rawValue)")
        }
      }.padding(.vertical, 3)
    }
  }

  private func refresh() {
    let next = Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, $0.status) })
    if next != status { status = next }
    if needsReopen, next[.screen] == .allowed, next[.disk] == .allowed { needsReopen = false }
  }

  /// Waits for this copy to quit, so shortcuts are free when the new one starts.
  static func reopen() {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
      "-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"", "sh",
      String(getpid()), Bundle.main.bundlePath,
    ]
    guard (try? process.run()) != nil else { return }
    NSApp.terminate(nil)
  }
}

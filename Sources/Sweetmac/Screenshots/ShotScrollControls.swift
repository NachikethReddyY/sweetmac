import SwiftUI

/// How the person likes scrolling captures taken. Remembered between captures.
@MainActor final class ShotScrollSettings: ObservableObject {
  static let shared = ShotScrollSettings()
  /// Points, and zero for as tall as an image can be.
  static let limits = [5_000, 10_000, 0]

  @Published var auto: Bool { didSet { defaults.set(auto, forKey: "shotAutoScroll") } }
  @Published var pace: ShotScrollPace {
    didSet { defaults.set(pace.rawValue, forKey: "shotAutoScrollPace") }
  }
  @Published var fromTop: Bool { didSet { defaults.set(fromTop, forKey: "shotAutoScrollTop") } }
  @Published var limit: Int { didSet { defaults.set(limit, forKey: "shotAutoScrollLimit") } }
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    auto = defaults.bool(forKey: "shotAutoScroll")
    pace = defaults.string(forKey: "shotAutoScrollPace").flatMap(ShotScrollPace.init) ?? .automatic
    fromTop = defaults.bool(forKey: "shotAutoScrollTop")
    limit = defaults.object(forKey: "shotAutoScrollLimit") as? Int ?? 0
  }

  func limitRows(scale: CGFloat) -> Int { limit > 0 ? Int(CGFloat(limit) * scale) : .max }
}

@MainActor final class ShotScrollStatus: ObservableObject {
  enum Auto: Equatable {
    case off, needsAccess
    /// Ready, once the pointer is over the page.
    case waiting
    case goingToTop, scrolling
    case paused(ShotScrollInterruption)
    case noWindow, cannotScroll, lost, reachedLimit
  }

  @Published var finishing = false
  @Published private(set) var points = 0
  @Published private(set) var lost = false
  @Published var auto = Auto.off
  /// Auto scroll has begun, so Escape keeps the picture and the top can no longer be chosen.
  @Published var autoStarted = false
  /// Auto scroll has added to the picture, so it must not be thrown away to go to the top.
  var autoCaptured = false
  private var misses = 0

  func show(_ update: ShotScrollStitcher.Update, points: Int) {
    if self.points != points { self.points = points }
    misses = update == .lost ? misses + 1 : 0
    // One odd frame is normal while a page redraws.
    if lost != (misses > 3) { lost = misses > 3 }
  }

  var isScrolling: Bool { auto == .scrolling || auto == .goingToTop }
  /// Reaching for the bar takes the pointer off the page. Its buttons must not change on the way.
  var isUnderWay: Bool { isScrolling || auto == .paused(.pointerLeft) }

  var title: String {
    if auto == .reachedLimit { return "Reached the height limit" }
    if finishing { return "Finishing…" }
    switch auto {
    case .goingToTop: return "Going to the top…"
    case .scrolling: return "Scrolling…"
    case .waiting: return "Point at the page"
    case .paused: return "Paused"
    case .lost: return "Lost the page"
    case .cannotScroll: return "This area didn’t scroll"
    case .noWindow: return "No window here"
    case .needsAccess: return "Allow Accessibility"
    case .off, .reachedLimit: return lost ? "Lost the page" : "Scroll down slowly"
    }
  }

  var detail: String {
    let height = points == 0 ? "Getting ready…" : "\(points.formatted()) pt captured"
    if auto == .reachedLimit || finishing { return height }
    switch auto {
    case .goingToTop: return "Capture starts from there."
    case .scrolling, .reachedLimit: return height
    case .waiting: return "Scrolling starts by itself."
    case .paused(let why):
      let reason: String
      switch why {
      case .scrolled: reason = "You scrolled"
      case .clicked: reason = "You clicked"
      case .typed: reason = "You typed"
      case .pointerLeft: return "Move the pointer back to go on."
      case .appChanged: reason = "Another app came forward"
      case .covered: reason = "Another window is in the way"
      case .stopped, .turnedOff: return height
      }
      return "\(reason) · \(points.formatted()) pt"
    case .lost: return "Scroll back up a little, or choose Done."
    case .cannotScroll: return "Scroll it yourself, or choose Cancel."
    case .noWindow: return "Auto scroll needs a window to scroll."
    case .needsAccess: return "Or scroll down slowly yourself."
    case .off: return lost ? "Scroll back up a little to continue." : height
    }
  }

  var symbol: String {
    switch auto {
    case .needsAccess: return "hand.raised.fill"
    case .waiting: return "cursorarrow.rays"
    case .goingToTop: return "arrow.up.to.line"
    case .scrolling: return "arrow.down.circle.fill"
    case .paused: return "pause.circle.fill"
    case .reachedLimit: return "checkmark.circle.fill"
    case .lost, .cannotScroll, .noWindow: return "exclamationmark.triangle.fill"
    case .off: return lost ? "exclamationmark.triangle.fill" : "arrow.down"
    }
  }

  var isWarning: Bool {
    switch auto {
    case .lost, .cannotScroll, .noWindow, .needsAccess: return true
    case .off: return lost
    default: return false
    }
  }
}

struct ShotScrollControls: View {
  @ObservedObject var status: ShotScrollStatus
  @ObservedObject var settings: ShotScrollSettings = .shared
  /// Asks for Accessibility if it is missing.
  var turnOn: () -> Void = {}
  var pause: () -> Void = {}
  var resume: () -> Void = {}
  let cancel: () -> Void
  let done: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: status.symbol)
          .font(.title3)
          .symbolRenderingMode(.hierarchical)
          .foregroundStyle(status.isWarning ? Color.orange : Color.accentColor)
          .frame(width: 26)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(status.title).font(.headline)
          Text(status.detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        middleButton.disabled(status.finishing)
        Button("Cancel", action: cancel)
          .help(status.autoStarted ? "Discard this capture" : "Cancel (Esc)")
        // Asking for access is the main thing to do when it is missing.
        Button(status.isUnderWay ? "Stop" : "Done", action: done)
          .prominent(status.auto != .needsAccess)
          .disabled(status.finishing)
          .help(status.autoStarted ? "Keep what was captured (Esc)" : "Keep what was captured")
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 11)
      Divider()
      HStack(spacing: 14) {
        Toggle(
          "Auto scroll",
          isOn: Binding(
            get: { settings.auto },
            set: {
              settings.auto = $0
              if $0 { turnOn() }
            })
        )
        .toggleStyle(.switch)
        .controlSize(.small)
        .font(.callout.weight(.medium))
        .fixedSize()
        Spacer(minLength: 0)
        if settings.auto {
          Toggle("From the top", isOn: $settings.fromTop)
            .toggleStyle(.checkbox)
            .fixedSize()
            .disabled(status.autoStarted)
            .help("Go to the top of the page before capturing")
          Picker("Speed", selection: $settings.pace) {
            ForEach(ShotScrollPace.allCases) { Text($0.rawValue).tag($0) }
          }
          .pickerStyle(.menu)
          .fixedSize()
          .help("Automatic goes as fast as the page keeps up")
        } else {
          Text("Scrolls the page for you and stops at the end")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      .controlSize(.small)
      .disabled(status.finishing)
      .padding(.horizontal, 14)
      .frame(height: 38)
    }
    .frame(width: 500)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }

  @ViewBuilder private var middleButton: some View {
    switch status.auto {
    case .scrolling, .goingToTop, .paused(.pointerLeft): Button("Pause", action: pause)
    case .paused, .lost, .cannotScroll: Button("Resume", action: resume)
    case .needsAccess: Button("Allow…", action: turnOn).buttonStyle(.borderedProminent)
    case .off, .waiting, .noWindow, .reachedLimit: EmptyView()
    }
  }
}

private extension View {
  @ViewBuilder func prominent(_ on: Bool) -> some View {
    if on { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
  }
}

/// The same choices on the Screenshot page, plus how tall a capture may get.
struct ShotScrollSection: View {
  @ObservedObject var settings: ShotScrollSettings = .shared

  var body: some View {
    Section("Scrolling capture") {
      Toggle(isOn: $settings.auto) {
        Text("Auto scroll")
        Text("Scrolls the page for you and stops at the end. Needs Accessibility.")
      }
      Picker("Speed", selection: $settings.pace) {
        ForEach(ShotScrollPace.allCases) { Text($0.rawValue).tag($0) }
      }.disabled(!settings.auto)
      Toggle("Start from the top of the page", isOn: $settings.fromTop).disabled(!settings.auto)
      Picker("Stop at", selection: $settings.limit) {
        ForEach(ShotScrollSettings.limits, id: \.self) {
          Text($0 == 0 ? "Largest image" : "\($0.formatted()) pt").tag($0)
        }
      }.disabled(!settings.auto)
    }
  }
}

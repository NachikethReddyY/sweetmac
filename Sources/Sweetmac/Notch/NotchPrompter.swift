import SwiftUI

/// Where the reading is, apart from the views so it carries on while the page is redrawn.
struct PrompterRun: Equatable {
  /// Points scrolled when paused, and when the present run began.
  var held: Double = 0
  var since: Date?
  var countdown: Date?

  /// Points a second at normal speed.
  static let pace = 24.0
  static let delay: TimeInterval = 3

  var running: Bool { since != nil || countdown != nil }

  func offset(at now: Date, speed: Double) -> Double {
    held + max(0, since.map { now.timeIntervalSince($0) } ?? 0) * Self.pace * speed
  }

  mutating func start(at now: Date) {
    // Count in only from the top.
    if held == 0 {
      countdown = now
      since = now.addingTimeInterval(Self.delay)
    } else {
      since = now
    }
  }

  mutating func pause(at now: Date, speed: Double) {
    held = offset(at: now, speed: speed)
    since = nil
    countdown = nil
  }
}

/// A script that scrolls just below the camera, so reading it looks like looking at the viewer.
struct PrompterPage: View {
  @ObservedObject var controller: NotchController
  @ObservedObject var shelf: NotchShelf
  @State private var height: CGFloat = 1
  @FocusState private var writing: Bool

  private var run: PrompterRun { controller.run }

  var body: some View {
    VStack(spacing: 10) {
      HStack(spacing: 8) {
        NotchPill(title: controller.typing ? "Done" : "Edit script", symbol: "doc.text") {
          if controller.typing {
            controller.typing = false
          } else {
            controller.run = PrompterRun()
            controller.type()
          }
        }
        NotchPill(title: "Paste", symbol: "doc.on.clipboard") {
          if let text = NSPasteboard.general.string(forType: .string) {
            shelf.script = text
            controller.run = PrompterRun()
          }
        }
        Spacer()
        NotchRound(
          title: controller.pinned ? "Let the notch close" : "Keep the notch open",
          symbol: controller.pinned ? "lock.fill" : "lock.open", side: 26,
          tint: controller.pinned ? .blue : .white
        ) { controller.pinned.toggle() }
      }
      card
      controls
    }
  }

  private var card: some View {
    Group {
      if controller.typing {
        TextEditor(text: $shelf.script).font(.system(size: 13)).scrollContentBackground(.hidden)
          .focused($writing).onAppear { writing = true }.padding(8)
      } else if shelf.script.isEmpty {
        VStack(spacing: 6) {
          Image(systemName: "play.circle").font(.system(size: 20)).foregroundStyle(.secondary)
          Text("Paste a script and read along").font(.system(size: 13, weight: .semibold))
          Text("A 3-second countdown gives you time to get ready.").font(.system(size: 10)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        reading
      }
    }
    .frame(height: 134)
    .background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  private var reading: some View {
    TimelineView(.animation(paused: !run.running)) { context in
      let offset = run.offset(at: context.date, speed: shelf.speed)
      let left = run.countdown.map { PrompterRun.delay - context.date.timeIntervalSince($0) } ?? 0
      GeometryReader { space in
        Text(shelf.script).font(.system(size: NotchShelf.textSizes[shelf.textSize], weight: .semibold))
          .lineSpacing(4).frame(width: space.size.width - 28, alignment: .leading)
          .fixedSize(horizontal: false, vertical: true)
          .background(GeometryReader { text in
            Color.clear.onChange(of: text.size.height, initial: true) { _, new in height = new }
          })
          .offset(x: 14, y: 40 - min(offset, height))
          .opacity(left > 0 ? 0 : 1)
          .frame(maxHeight: .infinity, alignment: .top)
        if left > 0 {
          Text("\(Int(left.rounded(.up)))").font(.system(size: 40, weight: .bold, design: .rounded))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .mask(LinearGradient(stops: [
        .init(color: .clear, location: 0), .init(color: .black, location: 0.22),
        .init(color: .black, location: 0.85), .init(color: .clear, location: 1),
      ], startPoint: .top, endPoint: .bottom))
      .overlay(alignment: .bottomLeading) {
        GeometryReader { space in
          Capsule().fill(.white.opacity(0.6)).frame(width: space.size.width * min(1, offset / Double(max(1, height))), height: 3)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }.padding(.horizontal, 14).padding(.bottom, 6)
      }
      .onChange(of: offset >= Double(height)) { _, end in
        if end { controller.run.pause(at: context.date, speed: shelf.speed) }
      }
    }
  }

  private var controls: some View {
    HStack(spacing: 8) {
      NotchRound(title: "Back to the start", symbol: "backward.end.fill", side: 28) { controller.run = PrompterRun() }
      NotchPill(
        title: run.running ? "Pause" : "Start", symbol: run.running ? "pause.fill" : "play.fill", tint: .black,
        fill: .white
      ) {
        if run.running {
          controller.run.pause(at: .now, speed: shelf.speed)
        } else if !shelf.script.isEmpty {
          controller.typing = false
          if run.held >= Double(height) { controller.run = PrompterRun() }
          controller.run.start(at: .now)
        }
      }
      Spacer()
      stepper("Speed", "\(shelf.speed.formatted(.number.precision(.fractionLength(1))))×") {
        change(speed: -0.2)
      } up: {
        change(speed: 0.2)
      }
      stepper("Text size", "Aa \(shelf.textSize + 1)/\(NotchShelf.textSizes.count)") {
        shelf.textSize = max(0, shelf.textSize - 1)
      } up: {
        shelf.textSize = min(NotchShelf.textSizes.count - 1, shelf.textSize + 1)
      }
    }
  }

  private func change(speed delta: Double) {
    // Keep the place while the pace changes.
    let now = Date.now
    if controller.run.since.map({ $0 <= now }) == true {
      controller.run.held = controller.run.offset(at: now, speed: shelf.speed)
      controller.run.since = now
    }
    shelf.speed = min(3, max(0.4, ((shelf.speed + delta) * 10).rounded() / 10))
  }

  private func stepper(_ title: String, _ value: String, down: @escaping () -> Void, up: @escaping () -> Void) -> some View {
    HStack(spacing: 2) {
      NotchRound(title: "\(title) down", symbol: "minus", side: 26, fill: .clear, action: down)
      Text(value).font(.system(size: 11, weight: .semibold)).monospacedDigit().frame(minWidth: 40)
      NotchRound(title: "\(title) up", symbol: "plus", side: 26, fill: .clear, action: up)
    }
    .background(NotchStyle.card, in: Capsule())
  }
}

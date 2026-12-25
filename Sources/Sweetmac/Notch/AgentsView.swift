import SwiftUI

enum AgentStyle {
  static func tint(_ kind: AgentSession.Kind) -> Color {
    kind == .claude ? Color(red: 0.91, green: 0.52, blue: 0.34) : Color(red: 0.45, green: 0.75, blue: 1)
  }
  static func name(_ kind: AgentSession.Kind) -> String { kind == .claude ? "Claude Code" : kind.rawValue }
  static func mark(_ kind: AgentSession.Kind) -> AgentLogo.Mark { kind == .claude ? .claude : .codex }
}

/// What each agent is doing: its latest steps on the left, what is running or was said on the right.
struct AgentsView: View {
  @ObservedObject var monitor: AgentMonitor
  @Binding var picked: String?

  private var current: AgentSession? { monitor.sessions.first { $0.id == picked } ?? monitor.sessions.first }

  var body: some View {
    if let session = current {
      let tint = AgentStyle.tint(session.kind)
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 6) {
          Image(systemName: "checklist")
          Text("Progress")
          Spacer()
          if monitor.sessions.count > 1 {
            ForEach(monitor.sessions.prefix(5)) { other in
              let chosen = other.id == session.id
              NotchRound(
                title: "\(other.kind.rawValue): \(other.name)", symbol: "", logo: AgentStyle.mark(other.kind), side: 26,
                tint: AgentStyle.tint(other.kind), fill: AgentStyle.tint(other.kind).opacity(chosen ? 0.25 : 0.07)
              ) { picked = other.id }
            }
          }
        }.font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).frame(height: 26)
        HStack(spacing: 8) {
          AgentCharacter(mark: AgentStyle.mark(session.kind)).frame(height: 18).accessibilityHidden(true)
          Text(session.kind.rawValue).font(.system(size: 15, weight: .bold))
          Circle().fill(tint).frame(width: 5, height: 5)
          Text(session.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint).lineLimit(1)
          Spacer(minLength: 6)
          status(session)
        }
        HStack(alignment: .top, spacing: 18) {
          VStack(alignment: .leading, spacing: 6) {
            ForEach(session.steps) { step in
              HStack(spacing: 8) {
                Image(systemName: step.done ? "checkmark" : "play.fill")
                  .font(.system(size: step.done ? 10 : 9, weight: .heavy)).foregroundStyle(tint).frame(width: 12)
                Text(step.text).lineLimit(1).truncationMode(.middle).foregroundStyle(step.done ? .secondary : .primary)
              }.accessibilityElement(children: .combine)
            }
            if session.steps.isEmpty {
              Text(session.state == .working ? "Thinking…" : "No steps yet").foregroundStyle(.secondary)
            }
          }
          .font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
          card(session).frame(width: 232)
        }.frame(height: 84, alignment: .top)
      }
    } else {
      VStack(spacing: 6) {
        Image(systemName: "sparkles").font(.system(size: 22)).foregroundStyle(.secondary)
        Text("No agent has run in the last half hour").font(.system(size: 13, weight: .semibold))
        Text("Claude Code and Codex sessions appear here as they work.")
          .font(.system(size: 11)).foregroundStyle(.secondary)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  @ViewBuilder private func card(_ session: AgentSession) -> some View {
    let running = session.state == .working ? session.steps.last { !$0.done } : nil
    if let step = running, !step.detail.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          Image(systemName: "terminal.fill")
          Text(step.detail).lineLimit(1).truncationMode(.tail)
        }.font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(AgentStyle.tint(session.kind))
        TimelineView(.animation(minimumInterval: 1 / 20)) { context in
          let elapsed = step.started.map { max(0, context.date.timeIntervalSince($0)) } ?? 0
          let sweep = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
          VStack(alignment: .leading, spacing: 7) {
            Text("\(elapsed.formatted(.number.precision(.fractionLength(1)))) seconds")
              .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
            GeometryReader { space in
              Capsule().fill(.white.opacity(0.1))
              Capsule().fill(AgentStyle.tint(session.kind)).frame(width: space.size.width * 0.22)
                .offset(x: space.size.width * 0.78 * sweep)
            }.frame(height: 3)
          }
        }
      }
      .padding(11).background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    } else if !session.message.isEmpty {
      Text(session.message).font(.system(size: 11)).multilineTextAlignment(.center).lineLimit(5)
        .frame(maxWidth: .infinity).padding(10)
        .background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
  }

  @ViewBuilder private func status(_ session: AgentSession) -> some View {
    switch session.state {
    case .working: ProgressView().controlSize(.small).accessibilityLabel("Working")
    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Finished")
    case .idle: Image(systemName: "moon.zzz").foregroundStyle(.secondary).accessibilityLabel("Quiet")
    }
  }
}

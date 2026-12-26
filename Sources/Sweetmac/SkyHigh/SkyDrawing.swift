import SwiftUI

/// The drawings over a window. It animates only while a new mark is being drawn.
struct SkyMarksHost: View {
  @ObservedObject var model: SkyStageModel
  @Environment(\.accessibilityReduceMotion) private var still
  @State private var drawing = false

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !drawing || still)) { timeline in
      SkyMarksView(marks: model.marks, time: still ? .distantFuture : timeline.date)
    }
    .task(id: model.marks.last?.id) {
      drawing = true
      try? await Task.sleep(for: .seconds(1.4))
      if !Task.isCancelled { drawing = false }
    }
    .accessibilityHidden(true)
  }
}

struct SkyMarksView: View {
  var marks: [SkyStageModel.Shown]
  var time = Date.distantFuture

  static let ink = Color(red: 1, green: 0.36, blue: 0.24)

  var body: some View {
    Canvas { context, size in
      for shown in marks { draw(shown.mark, age: time.timeIntervalSince(shown.at), in: &context, size: size) }
    }
  }

  private func draw(_ mark: SkyMark, age: TimeInterval, in context: inout GraphicsContext, size: CGSize) {
    let progress = min(max(age / 0.5, 0), 1)
    func stroke(_ path: Path, width: CGFloat = 4) {
      let drawn = path.trimmedPath(from: 0, to: progress)
      // White underneath, so it shows on any window.
      let style = StrokeStyle(lineWidth: width + 3, lineCap: .round, lineJoin: .round)
      context.stroke(drawn, with: .color(.white.opacity(0.9)), style: style)
      context.stroke(drawn, with: .color(Self.ink), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
    func ripple(_ at: CGPoint, _ radius: CGFloat) {
      guard age > 0.3, age < 1.3 else { return }
      let spread = radius + CGFloat(age - 0.3) * 26
      context.stroke(
        Path(ellipseIn: CGRect(x: at.x - spread, y: at.y - spread, width: spread * 2, height: spread * 2)),
        with: .color(Self.ink.opacity(1.3 - age)), lineWidth: 2)
    }
    /// A tag kept wholly inside the window.
    func tag(_ text: String, near: CGPoint) {
      guard !text.isEmpty, progress > 0.6 else { return }
      let words = context.resolve(Text(text).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.white))
      let fits = words.measure(in: CGSize(width: max(min(260, size.width - 20), 10), height: 60))
      let box = CGSize(width: fits.width + 18, height: fits.height + 10)
      let origin = CGPoint(
        x: min(max(near.x - box.width / 2, 2), max(size.width - box.width - 2, 2)),
        y: min(max(near.y - box.height / 2, 2), max(size.height - box.height - 2, 2)))
      let area = CGRect(origin: origin, size: box)
      let shape = Path(roundedRect: area, cornerRadius: min(box.height / 2, 12), style: .continuous)
      context.fill(shape, with: .color(Self.ink))
      context.stroke(shape, with: .color(.white), lineWidth: 1.5)
      context.draw(words, in: area.insetBy(dx: 9, dy: 5))
    }
    /// Above a shape, away from the character, or below it near the top edge.
    func by(_ area: CGRect) -> CGPoint {
      CGPoint(x: area.midX, y: area.minY > 34 ? area.minY - 18 : area.maxY + 18)
    }

    switch mark.shape {
    case .point(let p):
      let at = SkyMap.point(p, in: size)
      let dot = CGRect(x: at.x - 8, y: at.y - 8, width: 16, height: 16)
      context.fill(Path(ellipseIn: dot.insetBy(dx: -2, dy: -2)), with: .color(.white))
      context.fill(Path(ellipseIn: dot), with: .color(Self.ink))
      ripple(at, 10)
      tag(mark.label, near: by(dot))
    case .circle(let c, let r):
      let at = SkyMap.point(c, in: size), radius = SkyMap.radius(r, in: size)
      let area = CGRect(x: at.x - radius, y: at.y - radius, width: radius * 2, height: radius * 2)
      // A little more than once round, as a hand would.
      var path = Path()
      path.addArc(center: at, radius: radius, startAngle: .degrees(-100), endAngle: .degrees(275), clockwise: false)
      stroke(path)
      ripple(at, radius)
      tag(mark.label, near: by(area))
    case .box(let b):
      let area = SkyMap.box(b, in: size)
      stroke(Path(roundedRect: area, cornerRadius: 8, style: .continuous))
      tag(mark.label, near: by(area))
    case .arrow(let a, let b):
      let from = SkyMap.point(a, in: size), to = SkyMap.point(b, in: size)
      let angle = atan2(to.y - from.y, to.x - from.x)
      var path = Path()
      path.move(to: from)
      path.addLine(to: to)
      for side in [-0.5, 0.5] {
        path.move(to: to)
        path.addLine(to: CGPoint(x: to.x - 18 * cos(angle + side), y: to.y - 18 * sin(angle + side)))
      }
      stroke(path, width: 5)
      tag(mark.label, near: CGPoint(x: from.x - 14 * cos(angle), y: from.y - 18 * sin(angle)))
    case .label(let p):
      tag(mark.label, near: SkyMap.point(p, in: size))
    case .step(let number, let p):
      let at = SkyMap.point(p, in: size)
      let badge = CGRect(x: at.x - 15, y: at.y - 15, width: 30, height: 30)
      context.fill(Path(ellipseIn: badge.insetBy(dx: -2, dy: -2)), with: .color(.white))
      context.fill(Path(ellipseIn: badge), with: .color(Self.ink))
      context.draw(
        Text("\(number)").font(.system(size: 16, weight: .bold, design: .rounded)).foregroundStyle(.white), at: at)
      ripple(at, 17)
      tag(mark.label, near: by(badge))
    }
  }
}

struct SkyOrbHost: View {
  @ObservedObject var model: SkyStageModel
  @Environment(\.accessibilityReduceMotion) private var still

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still)) { timeline in
      SkyOrbView(
        mood: model.mood, aiming: model.aiming,
        time: still ? 0 : timeline.date.timeIntervalSinceReferenceDate, still: still)
    }
    .accessibilityHidden(true)
  }
}

/// The character: a glossy ball with two eyes. Each mood differs in shape as well as colour, so it reads
/// without movement too.
struct SkyOrbView: View {
  var mood: SkyMood
  var aiming = false
  var time: TimeInterval = 0
  var still = false

  private var colours: (light: Color, main: Color, deep: Color) {
    switch mood {
    case .listening: (Color(red: 0.7, green: 1, blue: 0.85), Color(red: 0.1, green: 0.75, blue: 0.55), Color(red: 0, green: 0.3, blue: 0.3))
    case .thinking: (Color(red: 0.88, green: 0.8, blue: 1), Color(red: 0.52, green: 0.38, blue: 0.95), Color(red: 0.2, green: 0.1, blue: 0.5))
    case .speaking: (Color(red: 0.75, green: 0.9, blue: 1), Color(red: 0.15, green: 0.55, blue: 1), Color(red: 0.05, green: 0.15, blue: 0.55))
    case .pointing: (Color(red: 1, green: 0.85, blue: 0.72), Color(red: 1, green: 0.45, blue: 0.25), Color(red: 0.55, green: 0.12, blue: 0.1))
    }
  }

  var body: some View {
    Canvas { context, size in
      let colours = colours
      let bob = still ? 0 : sin(time * 2.4) * 2
      let pulse = still ? 0.5 : (sin(time * 7) + sin(time * 11.3)) / 4 + 0.5
      let centre = CGPoint(x: size.width * 0.56, y: size.height * 0.56 + bob)
      var radius: CGFloat = 23
      if mood == .speaking { radius += pulse * 2.5 }
      func circle(_ at: CGPoint, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: r * 2, height: r * 2)) }

      // Glow.
      context.fill(
        circle(centre, radius * 1.75),
        with: .radialGradient(
          Gradient(colors: [colours.main.opacity(0.45), colours.main.opacity(0)]), center: centre,
          startRadius: radius * 0.7, endRadius: radius * 1.75))
      if mood == .listening {
        for ring in 0..<2 {
          let t = still ? Double(ring) * 0.5 + 0.25 : (time * 0.8 + Double(ring) * 0.5).truncatingRemainder(dividingBy: 1)
          context.stroke(circle(centre, radius + 4 + t * 16), with: .color(colours.main.opacity(1 - t)), lineWidth: 2)
        }
      }
      if mood == .speaking {
        for side in [0.0, Double.pi] {
          for wave in 1...2 {
            var arc = Path()
            let middle = Angle(radians: side)
            arc.addArc(
              center: centre, radius: radius + CGFloat(wave) * 6 + (wave == 1 ? pulse * 3 : (1 - pulse) * 3),
              startAngle: middle - .degrees(28), endAngle: middle + .degrees(28), clockwise: false)
            context.stroke(arc, with: .color(colours.main.opacity(wave == 1 ? 0.9 : 0.5)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
          }
        }
      }
      // Arrow to the spot.
      if aiming {
        let tip = SkyStage.tip
        var arrow = Path()
        arrow.move(to: tip)
        arrow.addLine(to: CGPoint(x: tip.x + 26, y: tip.y + 9))
        arrow.addLine(to: CGPoint(x: tip.x + 9, y: tip.y + 26))
        arrow.closeSubpath()
        context.stroke(arrow, with: .color(.white), style: StrokeStyle(lineWidth: 4, lineJoin: .round))
        context.fill(arrow, with: .color(colours.main))
      }
      // Shadow under the ball, then the ball lit from the upper left.
      context.drawLayer { layer in
        layer.addFilter(.shadow(color: .black.opacity(0.35), radius: 5, x: 0, y: 4))
        layer.fill(
          circle(centre, radius),
          with: .radialGradient(
            Gradient(colors: [colours.light, colours.main, colours.deep]),
            center: CGPoint(x: centre.x - radius * 0.35, y: centre.y - radius * 0.4), startRadius: 0, endRadius: radius * 1.55))
      }
      context.stroke(circle(centre, radius - 0.5), with: .color(.white.opacity(0.45)), lineWidth: 1)
      var shine = context
      shine.translateBy(x: centre.x - radius * 0.38, y: centre.y - radius * 0.52)
      shine.rotate(by: .degrees(-32))
      shine.fill(Path(ellipseIn: CGRect(x: -7, y: -3.5, width: 14, height: 7)), with: .color(.white.opacity(0.75)))

      // Eyes, which look up while thinking and toward the spot while pointing.
      let blink = !still && time.truncatingRemainder(dividingBy: 3.7) < 0.12
      let look: CGSize = mood == .thinking
        ? CGSize(width: still ? 2 : cos(time * 3) * 3, height: -4)
        : mood == .pointing ? CGSize(width: -4, height: -3) : .zero
      for side in [-1.0, 1.0] {
        let at = CGPoint(x: centre.x + side * 7 + look.width, y: centre.y + 1 + look.height)
        let height: CGFloat = blink ? 1.5 : mood == .listening ? 10 : 8
        context.fill(
          Path(roundedRect: CGRect(x: at.x - 2.5, y: at.y - height / 2, width: 5, height: height), cornerRadius: 2.5),
          with: .color(.white))
      }
      if mood == .speaking {
        let open = 2 + pulse * 5
        context.fill(
          Path(ellipseIn: CGRect(x: centre.x - 4, y: centre.y + 9, width: 8, height: open)), with: .color(.white))
      }
      if mood == .thinking {
        for dot in 0..<3 {
          let angle = (still ? -2.2 : time * 3.2) + Double(dot) * 0.55
          let at = CGPoint(x: centre.x + cos(angle) * (radius + 9), y: centre.y + sin(angle) * (radius + 9))
          context.fill(circle(at, 3.6 - CGFloat(dot) * 0.8), with: .color(colours.main))
        }
      }
    }
    .frame(width: SkyStage.orbSide, height: SkyStage.orbSide)
  }
}

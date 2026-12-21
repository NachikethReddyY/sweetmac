import SwiftUI

enum ShelfEntry: Identifiable {
  case day(Date)
  case clip(Clip)

  enum ID: Hashable { case day(Date), clip(UUID) }

  var id: ID {
    switch self {
    case .day(let day): return .day(day)
    case .clip(let clip): return .clip(clip.id)
    }
  }

  static func entries(_ clips: [Clip], now: Date = Date(), calendar: Calendar = .current) -> [Self] {
    var entries: [Self] = []
    var previous = calendar.startOfDay(for: now)
    for clip in clips {
      let date = calendar.startOfDay(for: clip.date)
      if date != previous {
        entries.append(.day(date))
        previous = date
      }
      entries.append(.clip(clip))
    }
    return entries
  }
}

struct ShelfDay: View {
  let date: Date
  var body: some View {
    VStack(spacing: 3) {
      Text(date, format: .dateTime.weekday(.wide)).font(.headline)
      Text(date, format: .dateTime.day()).font(.system(size: 64, weight: .semibold, design: .rounded))
      Text(date, format: .dateTime.month(.wide).year()).font(.subheadline.weight(.medium))
    }
    .foregroundStyle(.white).frame(width: 166, height: 236)
    .background(Color(red: 0.02, green: 0.36, blue: 0.81), in: RoundedRectangle(cornerRadius: 15))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
  }
}

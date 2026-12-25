import AppKit

/// Which apps the ring shows, and in what order.
enum RingRules {
  /// Pinned apps lead, in the order you gave them. The rest go by how often you switch to them, or
  /// by name. Only a doubling of use moves an app, so places stay learned.
  static func order(
    running: [(id: String, name: String)], pinned: [String], hidden: Set<String>, uses: [String: Int], mostUsed: Bool
  ) -> [String] {
    var seen = Set(pinned).union(hidden)
    let rest = running.filter { seen.insert($0.id).inserted }
    let level = { (id: String) in mostUsed ? Int.bitWidth - (uses[id] ?? 0).leadingZeroBitCount : 0 }
    return pinned
      + rest.sorted {
        let a = level($0.id), b = level($1.id)
        if a != b { return a > b }
        let names = $0.name.localizedCaseInsensitiveCompare($1.name)
        return names == .orderedSame ? $0.id < $1.id : names == .orderedAscending
      }.map(\.id)
  }

  /// Old habits fade: everything is halved once there is a lot of it.
  static func counted(_ id: String, in uses: [String: Int]) -> [String: Int] {
    var next = uses
    next[id, default: 0] += 1
    if next.values.reduce(0, +) > 4000 { next = next.mapValues { $0 / 2 }.filter { $0.value > 0 } }
    return next
  }

  /// What typing leaves. A name that starts with it beats a later word that does, which beats initials.
  static func matches(_ query: String, in names: [String]) -> [Int] {
    guard !query.isEmpty else { return Array(names.indices) }
    let ranks = names.map { AppIndex.rank($0, query).map { max($0, 1) } }
    guard let best = ranks.compactMap({ $0 }).min(), best < 4 else { return [] }
    return names.indices.filter { ranks[$0] == best }
  }
}

/// Names, icons and places of apps, looked up once each.
@MainActor final class RingApps {
  struct Known {
    let name: String
    let icon: NSImage
    let url: URL?
  }
  private var known: [String: Known] = [:]

  func item(_ id: String, app: NSRunningApplication?) -> AppRing.Item? {
    guard let found = known[id] ?? look(id, app: app) else { return nil }
    known[id] = found
    return AppRing.Item(
      id: id, name: found.name, icon: found.icon, letter: found.name.first.map { String($0).uppercased() }, running: app != nil)
  }

  func url(_ id: String) -> URL? { known[id]?.url ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }

  static func running() -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && !$0.isTerminated }
  }

  private func look(_ id: String, app: NSRunningApplication?) -> Known? {
    let url = app?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    guard app != nil || url != nil else { return nil }
    let name = app?.localizedName ?? url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
    let icon = app?.icon ?? url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage()
    return Known(name: name ?? id, icon: Self.flat(icon), url: url)
  }

  /// One picture of the right size, so drawing it later is quick.
  private static func flat(_ icon: NSImage) -> NSImage {
    let side = 144
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { return icon }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
    NSGraphicsContext.restoreGraphicsState()
    bitmap.size = NSSize(width: 72, height: 72)
    let image = NSImage(size: bitmap.size)
    image.addRepresentation(bitmap)
    return image
  }
}

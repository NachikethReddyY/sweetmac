import AppKit

typealias ClipSelection = ItemSelection<UUID>

struct ItemSelection<ID: Hashable> {
  var ids: Set<ID> = []
  var focus: ID?
  private var anchor: ID?

  mutating func reset(_ id: ID?) {
    ids = Set([id].compactMap { $0 })
    focus = id
    anchor = id
  }

  mutating func select(_ id: ID, in order: [ID], modifiers: NSEvent.ModifierFlags) {
    if modifiers.contains(.shift), let anchor, let start = order.firstIndex(of: anchor),
       let end = order.firstIndex(of: id) {
      let range = order[min(start, end)...max(start, end)]
      ids = modifiers.contains(.command) ? ids.union(range) : Set(range)
      focus = id
    } else if modifiers.contains(.command) {
      if ids.remove(id) != nil {
        focus = order.first { ids.contains($0) }
      } else {
        ids.insert(id)
        focus = id
      }
      anchor = focus
    } else {
      reset(id)
    }
  }

  mutating func selectAll(_ order: [ID]) {
    ids = Set(order)
    if focus == nil || !ids.contains(focus!) { focus = order.first }
    anchor = focus
  }

  mutating func reconcile(_ order: [ID]) {
    ids.formIntersection(order)
    if ids.isEmpty { reset(order.first); return }
    if let focus, ids.contains(focus) { return }
    focus = order.first { ids.contains($0) }
    anchor = focus
  }
}

extension History {
  var selected: UUID? {
    get { selection.focus }
    set { selection.reset(newValue) }
  }

  func select(_ id: UUID, modifiers: NSEvent.ModifierFlags) {
    guard !modifiers.intersection([.command, .shift]).isEmpty else { selection.reset(id); return }
    selection.select(id, in: visible.map(\.id), modifiers: modifiers)
  }

  func batch(for clip: Clip) -> [Clip] {
    guard selection.ids.count > 1, selection.ids.contains(clip.id) else { return [clip] }
    return visible.filter { selection.ids.contains($0.id) }
  }

  func assign(_ ids: Set<UUID>, to title: String?) {
    var updated = clips
    for i in updated.indices where ids.contains(updated[i].id) { updated[i].collection = title }
    clips = updated
  }
}

extension Collection where Element == Clip {
  func pasteboardItems() -> [NSPasteboardItem] {
    flatMap { clip -> [NSPasteboardItem] in
      switch clip.payload {
      case .files(let urls):
        return urls.map { url in
          let item = NSPasteboardItem()
          item.setString(url.absoluteString, forType: .fileURL)
          return item
        }
      case .text(let value):
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        if clip.payload.label == "Link" { item.setString(value, forType: .URL) }
        return [item]
      case .image(let data):
        let item = NSPasteboardItem()
        item.setData(data, forType: .png)
        return [item]
      }
    }
  }

  func writeSelection(to board: NSPasteboard) -> Bool {
    guard allSatisfy({ $0.availablePayload != nil }) else { return false }
    guard let first else { return false }
    if count == 1 { return first.payload.write(to: board) }
    if allSatisfy({ if case .text = $0.payload { return true }; return false }) {
      return Payload.text(map { $0.payload.description }.joined(separator: "\n")).write(to: board)
    }
    let items = pasteboardItems()
    guard !items.isEmpty else { return false }
    board.clearContents()
    return board.writeObjects(items)
  }
}

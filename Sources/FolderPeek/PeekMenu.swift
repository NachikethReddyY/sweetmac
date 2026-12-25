import AppKit

/// What the list and the grid share: the right-click menu, copying and the keys.
@MainActor final class PeekActions: NSObject {
  let model: PeekModel
  init(_ model: PeekModel) { self.model = model }

  func menu(for items: [PeekItem]) -> NSMenu? {
    let items = items.filter { !$0.isNotice }
    guard !items.isEmpty else { return nil }
    let menu = NSMenu()
    func add(_ title: String, _ action: Selector, key: String = "", option: Bool = false) {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
      item.keyEquivalentModifierMask = option ? [.command, .option] : .command
      item.target = self
      item.representedObject = items
      menu.addItem(item)
    }
    if items.count == 1, items[0].opens {
      add("Open", #selector(open(_:)))
      menu.addItem(.separator())
    }
    // Something in an archive isn't a file yet, so only its name can be copied.
    add(model.isArchive ? (items.count == 1 ? "Copy Name" : "Copy Names") : "Copy", #selector(copyItems(_:)), key: "c")
    add(items.count == 1 ? "Copy Path" : "Copy Paths", #selector(copyPaths(_:)), key: "c", option: true)
    if model.reveal != nil, !model.isArchive {
      menu.addItem(.separator())
      add("Show in Finder", #selector(reveal(_:)))
    }
    return menu
  }

  private func items(_ sender: Any?) -> [PeekItem] { (sender as? NSMenuItem)?.representedObject as? [PeekItem] ?? model.selection }

  @objc func open(_ sender: Any?) { if let item = items(sender).first { model.open(item) } }
  @objc func copyItems(_ sender: Any?) { copy(items(sender), to: .general) }
  @objc func copyPaths(_ sender: Any?) { copyPath(items(sender), to: .general) }
  @objc func reveal(_ sender: Any?) { model.reveal?(items(sender).compactMap(\.url)) }

  func copy(_ items: [PeekItem], to board: NSPasteboard) {
    guard !items.isEmpty else { return }
    board.clearContents()
    let files = items.compactMap(\.url)
    if files.isEmpty { board.setString(items.map(\.name).joined(separator: "\n"), forType: .string) } else {
      board.writeObjects(files as [NSURL])
    }
  }

  func copyPath(_ items: [PeekItem], to board: NSPasteboard) {
    guard !items.isEmpty else { return }
    board.clearContents()
    board.setString(items.map(model.path).joined(separator: "\n"), forType: .string)
  }

  /// True if the key was used.
  func key(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
    switch (event.charactersIgnoringModifiers?.lowercased(), flags) {
    case ("c", .command): copyItems(nil)
    case ("c", [.command, .option]): copyPaths(nil)
    default:
      switch (event.keyCode, flags) {
      case (126, .command): model.goUp()
      case (125, .command), (36, []):
        guard model.selection.count == 1, model.selection[0].opens else { return false }
        model.open(model.selection[0])
      default: return false
      }
    }
    return true
  }
}

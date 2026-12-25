import AppKit
import Combine
import SwiftUI

struct PeekList: NSViewRepresentable {
  let model: PeekModel
  let columns: Set<PeekColumn>
  let sort: PeekColumn
  let ascending: Bool

  func makeCoordinator() -> Coordinator { Coordinator(model) }

  func makeNSView(context: Context) -> NSScrollView {
    let list = ListView()
    let coordinator = context.coordinator
    list.coordinator = coordinator
    for column in PeekColumn.allCases {
      let made = NSTableColumn(identifier: .init(column.rawValue))
      made.title = column.title
      made.width = column.width
      made.minWidth = column == .name ? 140 : 54
      made.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: column.startsAscending)
      if column == .size { made.headerCell.alignment = .right }
      list.addTableColumn(made)
      if column == .name { list.outlineTableColumn = made }
    }
    list.usesAlternatingRowBackgroundColors = true
    list.allowsMultipleSelection = true
    list.allowsColumnReordering = true
    list.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    list.style = .inset
    list.rowHeight = 22
    list.indentationPerLevel = 15
    list.backgroundColor = .clear
    list.autosaveExpandedItems = false
    list.dataSource = coordinator
    list.delegate = coordinator
    list.doubleAction = #selector(Coordinator.doubleClicked)
    list.target = coordinator
    list.setAccessibilityLabel("Items")
    let menu = NSMenu()
    menu.delegate = coordinator
    list.headerView?.menu = menu
    coordinator.headerMenu = menu
    coordinator.list = list
    let scroll = NSScrollView()
    scroll.documentView = list
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    coordinator.apply(columns: columns, sort: sort, ascending: ascending)
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.apply(columns: columns, sort: sort, ascending: ascending)
  }

  @MainActor final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    let model: PeekModel
    let actions: PeekActions
    weak var list: NSOutlineView?
    weak var headerMenu: NSMenu?
    private weak var folder: PeekItem?
    private var observers: Set<AnyCancellable> = []
    private var isApplying = false

    init(_ model: PeekModel) {
      self.model = model
      actions = PeekActions(model)
      folder = model.folder
      super.init()
      model.rowsChanged.sink { [weak self] in self?.reload($0) }.store(in: &observers)
      model.itemChanged.sink { [weak self] item in
        guard let self, let list = self.list else { return }
        let row = list.row(forItem: item)
        guard row >= 0 else { return }
        let columns = [PeekColumn.size, .dimensions].map { list.column(withIdentifier: .init($0.rawValue)) }.filter { $0 >= 0 }
        list.reloadData(forRowIndexes: [row], columnIndexes: IndexSet(columns))
      }.store(in: &observers)
    }

    private func reload(_ item: PeekItem) {
      guard let list else { return }
      let chosen = model.selection
      if model.folder !== folder || item === model.folder {
        let isNew = model.folder !== folder
        folder = model.folder
        list.reloadData()
        if isNew { list.scrollRowToVisible(0) }
      } else if list.row(forItem: item) >= 0, list.isItemExpanded(item) {
        list.reloadItem(item, reloadChildren: true)
      } else { return }
      let rows = IndexSet(chosen.map { list.row(forItem: $0) }.filter { $0 >= 0 })
      if list.selectedRowIndexes != rows { list.selectRowIndexes(rows, byExtendingSelection: false) }
    }

    func apply(columns: Set<PeekColumn>, sort: PeekColumn, ascending: Bool) {
      guard let list else { return }
      isApplying = true
      defer { isApplying = false }
      for made in list.tableColumns {
        guard let column = PeekColumn(rawValue: made.identifier.rawValue) else { continue }
        let hidden = column != .name && (!columns.contains(column) || model.isArchive && !column.inArchives)
        if made.isHidden != hidden { made.isHidden = hidden }
      }
      let order = NSSortDescriptor(key: sort.rawValue, ascending: ascending)
      if list.sortDescriptors.first != order { list.sortDescriptors = [order] }
    }

    // MARK: Rows

    private func item(_ any: Any?) -> PeekItem? { any == nil ? folder : any as? PeekItem }

    func outlineView(_ list: NSOutlineView, numberOfChildrenOfItem any: Any?) -> Int { item(any)?.shown.count ?? 0 }

    func outlineView(_ list: NSOutlineView, child index: Int, ofItem any: Any?) -> Any {
      guard let parent = item(any), parent.shown.indices.contains(index) else { return PeekItem.notice("", in: model.root) }
      return parent.shown[index]
    }

    func outlineView(_ list: NSOutlineView, isItemExpandable any: Any) -> Bool { (any as? PeekItem)?.opens ?? false }

    func outlineViewItemWillExpand(_ note: Notification) {
      if let item = note.userInfo?["NSObject"] as? PeekItem { model.load(item) }
    }

    func outlineView(_ list: NSOutlineView, shouldSelectItem any: Any) -> Bool { (any as? PeekItem)?.isNotice == false }

    func outlineView(_ list: NSOutlineView, typeSelectStringFor column: NSTableColumn?, item any: Any) -> String? {
      (any as? PeekItem)?.name
    }

    func outlineView(_ list: NSOutlineView, viewFor made: NSTableColumn?, item any: Any) -> NSView? {
      guard let made, let column = PeekColumn(rawValue: made.identifier.rawValue), let item = any as? PeekItem else { return nil }
      let cell = list.makeView(withIdentifier: made.identifier, owner: nil) as? PeekCell ?? PeekCell(column)
      cell.show(item, column)
      if column == .dimensions { model.askDetails(item) }
      return cell
    }

    func outlineViewSelectionDidChange(_ note: Notification) {
      model.selection = list.map { list in list.selectedRowIndexes.compactMap { list.item(atRow: $0) as? PeekItem } } ?? []
    }

    func outlineView(_ list: NSOutlineView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
      guard !isApplying, let order = list.sortDescriptors.first, let column = order.key.flatMap(PeekColumn.init) else { return }
      model.options.ascending = order.ascending
      model.options.sort = column
    }

    @objc func doubleClicked() {
      guard let list, list.clickedRow >= 0, let item = list.item(atRow: list.clickedRow) as? PeekItem else { return }
      model.open(item)
    }

    // MARK: Choosing columns

    func menuNeedsUpdate(_ menu: NSMenu) {
      menu.removeAllItems()
      for column in PeekColumn.allCases where column != .name && (!model.isArchive || column.inArchives) {
        if column == .dimensions { menu.addItem(.separator()) }
        let item = NSMenuItem(title: column.title, action: #selector(toggle(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = column.rawValue
        item.state = model.options.columns.contains(column) ? .on : .off
        menu.addItem(item)
      }
    }

    @objc private func toggle(_ sender: NSMenuItem) {
      (sender.representedObject as? String).flatMap(PeekColumn.init).map(model.options.toggle)
    }
  }

  final class ListView: NSOutlineView {
    weak var coordinator: Coordinator?

    override func menu(for event: NSEvent) -> NSMenu? {
      let row = row(at: convert(event.locationInWindow, from: nil))
      guard row >= 0, let coordinator, let item = item(atRow: row) as? PeekItem, !item.isNotice else { return nil }
      if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
      return coordinator.actions.menu(for: coordinator.model.selection)
    }

    override func keyDown(with event: NSEvent) {
      if coordinator?.actions.key(event) != true { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      window?.firstResponder === self && coordinator?.actions.key(event) == true || super.performKeyEquivalent(with: event)
    }
  }
}

private final class PeekCell: NSTableCellView {
  private let text = NSTextField(labelWithString: "")
  private let picture = PeekPicture()
  private let badge = NSImageView()

  init(_ column: PeekColumn) {
    super.init(frame: .zero)
    identifier = .init(column.rawValue)
    text.font = [.name, .kind, .comments, .tags].contains(column)
      ? .systemFont(ofSize: 13) : .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    text.alignment = column == .size ? .right : .left
    text.lineBreakMode = column == .name ? .byTruncatingMiddle : .byTruncatingTail
    text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    text.translatesAutoresizingMaskIntoConstraints = false
    addSubview(text)
    textField = text
    var rules = [text.centerYAnchor.constraint(equalTo: centerYAnchor)]
    if column == .name {
      badge.contentTintColor = .secondaryLabelColor
      badge.symbolConfiguration = .init(pointSize: 10, weight: .regular)
      for part in [picture, badge] {
        part.translatesAutoresizingMaskIntoConstraints = false
        addSubview(part)
      }
      badge.setContentHuggingPriority(.required, for: .horizontal)
      rules += [
        picture.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
        picture.centerYAnchor.constraint(equalTo: centerYAnchor),
        picture.widthAnchor.constraint(equalToConstant: 16), picture.heightAnchor.constraint(equalToConstant: 16),
        text.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 6),
        badge.leadingAnchor.constraint(equalTo: text.trailingAnchor, constant: 4),
        badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        badge.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
      ]
    } else {
      rules += [
        text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
        text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
      ]
    }
    NSLayoutConstraint.activate(rules)
  }
  required init?(coder: NSCoder) { nil }

  func show(_ item: PeekItem, _ column: PeekColumn) {
    text.stringValue = item.isNotice && column != .name ? "" : PeekText.value(item, column)
    text.toolTip = column == .name || column == .comments ? text.stringValue : nil
    text.textColor = item.isNotice || column != .name ? .secondaryLabelColor : .labelColor
    text.alphaValue = item.info.isHidden ? 0.6 : 1
    guard column == .name else { return }
    picture.isHidden = item.isNotice
    if !item.isNotice { picture.show(item, side: 16) }
    let info = item.info
    let (symbol, words) = info.isCloudOnly ? ("icloud.and.arrow.down", "Not downloaded") : info.isLocked ? ("lock.fill", "Needs a password")
      : info.isLink ? ("arrowshape.turn.up.right.fill", "Alias") : ("", "")
    badge.image = symbol.isEmpty ? nil : NSImage(systemSymbolName: symbol, accessibilityDescription: words)
    badge.toolTip = words
  }
}

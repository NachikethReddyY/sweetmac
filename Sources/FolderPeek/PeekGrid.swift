import AppKit
import Combine
import SwiftUI

struct PeekGrid: NSViewRepresentable {
  let model: PeekModel
  let iconSize: Double

  func makeCoordinator() -> Coordinator { Coordinator(model) }

  func makeNSView(context: Context) -> NSScrollView {
    let grid = GridView()
    grid.coordinator = context.coordinator
    let layout = GridLayout()
    grid.collectionViewLayout = layout
    grid.register(PeekTile.self, forItemWithIdentifier: PeekTile.id)
    grid.isSelectable = true
    grid.allowsMultipleSelection = true
    grid.allowsEmptySelection = true
    grid.backgroundColors = [.clear]
    grid.dataSource = context.coordinator
    grid.delegate = context.coordinator
    grid.setAccessibilityLabel("Items")
    let scroll = NSScrollView()
    scroll.documentView = grid
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    context.coordinator.grid = grid
    layout.icon = iconSize
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.resize(iconSize)
  }

  @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
    let model: PeekModel
    let actions: PeekActions
    weak var grid: NSCollectionView?
    private var items: [PeekItem] = []
    private var observers: Set<AnyCancellable> = []

    init(_ model: PeekModel) {
      self.model = model
      actions = PeekActions(model)
      items = model.folder.shown
      super.init()
      model.rowsChanged.sink { [weak self] item in
        guard let self, item === self.model.folder else { return }
        let chosen = Set(self.model.selection.map(ObjectIdentifier.init))
        self.items = item.shown
        self.grid?.reloadData()
        if !chosen.isEmpty {
          self.grid?.selectionIndexPaths = Set(
            self.items.indices.filter { chosen.contains(ObjectIdentifier(self.items[$0])) }.map { IndexPath(item: $0, section: 0) })
        }
      }.store(in: &observers)
      model.itemChanged.sink { [weak self] item in
        self?.grid?.visibleItems().compactMap { $0 as? PeekTile }.first { $0.item === item }?.updateDetail()
      }.store(in: &observers)
    }

    func resize(_ icon: Double) {
      guard let layout = grid?.collectionViewLayout as? GridLayout, layout.icon != icon else { return }
      layout.icon = icon
      layout.invalidateLayout()
      grid?.visibleItems().forEach { ($0 as? PeekTile)?.icon = icon }
    }

    func item(at path: IndexPath) -> PeekItem? { items.indices.contains(path.item) ? items[path.item] : nil }

    func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
      let tile = view.makeItem(withIdentifier: PeekTile.id, for: path)
      if let tile = tile as? PeekTile, let item = item(at: path) {
        tile.show(item, icon: (view.collectionViewLayout as? GridLayout)?.icon ?? 72)
        model.askDetails(item)
      }
      return tile
    }

    private func selected() { model.selection = grid?.selectionIndexPaths.sorted().compactMap(item) ?? [] }
    func collectionView(_ view: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { selected() }
    func collectionView(_ view: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { selected() }
  }

  final class GridView: NSCollectionView {
    weak var coordinator: Coordinator?

    override func menu(for event: NSEvent) -> NSMenu? {
      guard let coordinator, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)),
        let item = coordinator.item(at: path)
      else { return nil }
      if !selectionIndexPaths.contains(path) {
        selectionIndexPaths = [path]
        coordinator.model.selection = [item]
      }
      return coordinator.actions.menu(for: coordinator.model.selection)
    }

    override func mouseDown(with event: NSEvent) {
      super.mouseDown(with: event)
      guard event.clickCount == 2, let coordinator,
        let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)), let item = coordinator.item(at: path)
      else { return }
      coordinator.model.open(item)
    }

    override func keyDown(with event: NSEvent) {
      if coordinator?.actions.key(event) != true { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      window?.firstResponder === self && coordinator?.actions.key(event) == true || super.performKeyEquivalent(with: event)
    }
  }

  /// Even columns that fill the width, with a last row that lines up with the others.
  final class GridLayout: NSCollectionViewFlowLayout {
    var icon: Double = 72

    override func prepare() {
      let inset: CGFloat = 14
      let width = max((collectionView?.enclosingScrollView?.contentSize.width ?? 400) - inset * 2, 60)
      let wanted = max(CGFloat(icon) + 34, 92)
      let columns = max(1, (width / wanted).rounded(.down))
      sectionInset = NSEdgeInsets(top: 14, left: inset, bottom: 14, right: inset)
      minimumInteritemSpacing = 0
      minimumLineSpacing = 10
      itemSize = NSSize(width: (width / columns).rounded(.down), height: CGFloat(icon) + 60)
      super.prepare()
    }

    override func shouldInvalidateLayout(forBoundsChange bounds: NSRect) -> Bool {
      bounds.width != collectionView?.bounds.width
    }
  }
}

final class PeekTile: NSCollectionViewItem {
  static let id = NSUserInterfaceItemIdentifier("PeekTile")
  private(set) weak var item: PeekItem?
  private let picture = PeekPicture()
  private let back = PeekBacking()
  private let label = PeekBacking()
  private let caption = NSTextField(wrappingLabelWithString: "")
  private let detail = NSTextField(labelWithString: "")
  private let badge = NSImageView()
  private var side: NSLayoutConstraint?

  var icon: Double = 72 {
    didSet {
      side?.constant = icon
      if let item { picture.show(item, side: icon) }
    }
  }

  override func loadView() {
    view = NSView()
    caption.font = .systemFont(ofSize: 12)
    caption.alignment = .center
    caption.maximumNumberOfLines = 2
    caption.isSelectable = false
    caption.cell?.truncatesLastVisibleLine = true
    // Names break anywhere, since many have no spaces.
    caption.lineBreakMode = .byCharWrapping
    caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    detail.font = .systemFont(ofSize: 11)
    detail.textColor = .systemBlue
    detail.alignment = .center
    detail.lineBreakMode = .byTruncatingTail
    picture.setContentHuggingPriority(.defaultLow, for: .horizontal)
    picture.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    picture.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    badge.contentTintColor = .secondaryLabelColor
    back.fill = { .quaternaryLabelColor }
    back.radius = 8
    label.fill = { .selectedContentBackgroundColor }
    label.radius = 5
    for part in [back, picture, badge, label, caption, detail] {
      part.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(part)
    }
    let side = picture.widthAnchor.constraint(equalToConstant: 72)
    self.side = side
    NSLayoutConstraint.activate([
      side, picture.heightAnchor.constraint(equalTo: picture.widthAnchor),
      picture.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
      picture.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      back.leadingAnchor.constraint(equalTo: picture.leadingAnchor, constant: -4),
      back.trailingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 4),
      back.topAnchor.constraint(equalTo: picture.topAnchor, constant: -4),
      back.bottomAnchor.constraint(equalTo: picture.bottomAnchor, constant: 4),
      badge.trailingAnchor.constraint(equalTo: picture.trailingAnchor),
      badge.bottomAnchor.constraint(equalTo: picture.bottomAnchor),
      caption.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 7),
      caption.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      caption.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -10),
      label.leadingAnchor.constraint(equalTo: caption.leadingAnchor, constant: -3),
      label.trailingAnchor.constraint(equalTo: caption.trailingAnchor, constant: 3),
      label.topAnchor.constraint(equalTo: caption.topAnchor, constant: -1),
      label.bottomAnchor.constraint(equalTo: caption.bottomAnchor, constant: 1),
      detail.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 2),
      detail.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      detail.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -8),
    ])
    view.setAccessibilityElement(true)
    view.setAccessibilityRole(.image)
  }

  func show(_ item: PeekItem, icon: Double) {
    self.item = item
    self.icon = icon
    caption.stringValue = item.name
    caption.preferredMaxLayoutWidth = max(icon + 24, 82)
    caption.toolTip = item.name
    caption.alphaValue = item.info.isHidden ? 0.6 : 1
    let symbol = item.info.isCloudOnly ? "icloud.and.arrow.down" : item.info.isLocked ? "lock.fill" : item.info.isLink ? "arrowshape.turn.up.right.fill" : nil
    badge.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    updateDetail()
    updateSelection()
  }

  func updateDetail() {
    guard let item else { return }
    detail.stringValue = PeekText.detail(item)
    view.setAccessibilityLabel([item.name, item.info.kind, detail.stringValue].filter { !$0.isEmpty }.joined(separator: ", "))
  }

  override var isSelected: Bool { didSet { updateSelection() } }

  private func updateSelection() {
    back.isHidden = !isSelected
    label.isHidden = !isSelected
    caption.textColor = isSelected ? .alternateSelectedControlTextColor : .labelColor
    view.setAccessibilitySelected(isSelected)
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    picture.clear()
    item = nil
  }
}

/// A rounded fill that follows light and dark by itself.
final class PeekBacking: NSView {
  var fill: () -> NSColor = { .clear }
  var radius: CGFloat = 6
  override func draw(_ dirty: NSRect) {
    fill().setFill()
    NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
  }
}

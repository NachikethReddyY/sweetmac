import Combine
import Foundation
import UniformTypeIdentifiers

/// One preview: a folder or archive, what is loaded so far and which folder inside it is showing.
/// Reading happens on other threads and stops as soon as the preview goes away.
@MainActor public final class PeekModel: ObservableObject {
  public let source: URL
  public let options: PeekOptions
  let root: PeekItem
  let isArchive: Bool

  @Published private(set) var folder: PeekItem
  /// Set when there is nothing to list and why.
  @Published private(set) var problem: PeekProblem?
  @Published private(set) var isLoading = false
  @Published private(set) var isCounting = false
  @Published private(set) var summary = ArchiveSummary()
  @Published private(set) var cutFolders: Set<String> = []
  @Published private var running: PeekTotal?
  @Published var selection: [PeekItem] = []

  /// A folder whose rows changed, then an item whose details did.
  let rowsChanged = PassthroughSubject<PeekItem, Never>()
  let itemChanged = PassthroughSubject<PeekItem, Never>()

  /// Only the app can show things in the Finder; the extension is sandboxed.
  public var reveal: (([URL]) -> Void)?

  private let stopper = PeekStop()
  private var totals: [String: PeekTotal] = [:]
  private var folders: [String: PeekItem] = [:]
  private var counter = PeekStop()
  private var nodes = 0
  private var observers: Set<AnyCancellable> = []
  private var sorting: [ObjectIdentifier: Int] = [:]
  private var sortSoon: Task<Void, Never>?
  private let guarded: Set<String>
  private let details: OperationQueue = {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 2
    queue.qualityOfService = .userInitiated
    return queue
  }()

  public init(_ url: URL, options: PeekOptions) {
    source = url
    self.options = options
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
    isArchive = exists && !isDirectory.boolValue
    guarded = isArchive ? [] : FolderReader.guarded(below: url)
    let name = url.path == "/" ? FileManager.default.displayName(atPath: "/") : url.lastPathComponent
    root = PeekItem(
      PeekInfo(name: name, isFolder: true, isRegular: false, type: isArchive ? UTType(filenameExtension: url.pathExtension) ?? .archive : .folder),
      url: isArchive ? nil : url, parent: nil)
    folder = root
    folders[""] = root

    // Published values arrive just before they change, so wait for the next turn.
    options.$sort.combineLatest(options.$ascending, options.$foldersFirst).dropFirst().map { _ in () }
      .merge(with: options.$showsHidden.dropFirst().map { [weak self] _ in self?.recount() })
      .debounce(for: .milliseconds(1), scheduler: RunLoop.main)
      .sink { [weak self] in MainActor.assumeIsolated { self?.sortEverything() } }.store(in: &observers)
  }

  deinit {
    stopper.stop()
    counter.stop()
    details.cancelAllOperations()
  }

  // MARK: Life

  public func start() {
    guard root.state == .idle else { return }
    if isArchive { readArchive() } else {
      load(root)
      countEverything()
    }
  }

  public func stop() {
    stopper.stop()
    counter.stop()
    sortSoon?.cancel()
    details.cancelAllOperations()
  }

  /// Whether there is something to show, so Quick Look can put the panel up.
  public var hasContent: Bool { !root.children.isEmpty || root.state == .ready || problem != nil }

  public var title: String { folder.name }

  // MARK: Folders

  func load(_ item: PeekItem) {
    guard item.state == .idle, item.opens || item === root, let url = item.url else { return }
    item.state = .loading
    if item === folder { isLoading = true }
    let stop = stopper
    let stream = AsyncThrowingStream<[PeekInfo], Error> { stream in
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          if try FolderReader.list(url, stop: stop, emit: { stream.yield($0) }) { throw Cut() }
          stream.finish()
        } catch { stream.finish(throwing: error) }
      }
    }
    Task { [weak self] in
      do {
        for try await batch in stream { self?.add(batch, to: item) }
        self?.finish(item)
      } catch is Cut {
        self?.cutFolders.insert(item.place)
        self?.finish(item)
      } catch { self?.finish(item, problem: error as? PeekProblem ?? .failed(error.localizedDescription)) }
    }
  }

  private struct Cut: Error {}

  private func add(_ batch: [PeekInfo], to item: PeekItem) {
    guard !stopper.isStopped, let base = item.url else { return }
    for info in batch {
      let child = PeekItem(info, url: base.appendingPathComponent(info.name, isDirectory: info.isFolder), parent: item)
      if info.isFolder && !info.isLink {
        child.total = totals[child.place]
        folders[child.place] = child
      }
      item.children.append(child)
    }
    sortIfGrown(item)
  }

  /// Sorting after every batch of a huge folder would cost far more than reading it.
  private func sortIfGrown(_ item: PeekItem) {
    let count = item.children.count
    guard count < 2_000 || count >= item.sortedCount * 2 else { return }
    item.sortedCount = count
    sort(item)
  }

  private func finish(_ item: PeekItem, problem: PeekProblem? = nil) {
    guard !stopper.isStopped else { return }
    item.state = .ready
    if item === root { self.problem = problem } else if let problem {
      item.children = [.notice(problem.short, in: item)]
    }
    if item === folder { isLoading = false }
    sort(item)
  }

  func open(_ item: PeekItem) {
    guard item.opens || item === root else { return }
    selection = []
    folder = item
    isLoading = item.state == .loading || item === root && item.state != .ready
    load(item)
    rowsChanged.send(item)
  }

  func goUp() { if let up = folder.parent { open(up) } }

  // MARK: Archives

  private func readArchive() {
    root.state = .loading
    isLoading = true
    isCounting = true
    let url = source, stop = stopper
    let stream = AsyncThrowingStream<Read, Error> { stream in
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          let summary = try ArchiveReader.read(url, stop: stop) { stream.yield(.entries($0)) }
          stream.yield(.end(summary))
          stream.finish()
        } catch { stream.finish(throwing: error) }
      }
    }
    Task { [weak self] in
      var kinds = PeekKinds()
      var failure: PeekProblem?
      do {
        for try await part in stream {
          guard let self, !stop.isStopped else { return }
          switch part {
          case .entries(let entries): self.add(entries, &kinds)
          case .end(let summary): self.summary = summary
          }
        }
      } catch { failure = error as? PeekProblem ?? (error is UnpackProblem ? .damaged : .failed(error.localizedDescription)) }
      guard let self, !stop.isStopped else { return }
      if self.nodes >= Self.nodeLimit { self.summary.isCut = true }
      self.finishArchive(failure)
    }
  }

  private enum Read { case entries([ArchiveEntry]), end(ArchiveSummary) }
  /// Folders can be implied by the names inside them, so a few entries could ask for many.
  private static let nodeLimit = 150_000

  private func add(_ entries: [ArchiveEntry], _ kinds: inout PeekKinds) {
    var changed: [ObjectIdentifier: PeekItem] = [:]
    for entry in entries {
      var parent = root
      for (index, name) in entry.path.enumerated() {
        let isLast = index == entry.path.count - 1
        let isFolder = !isLast || entry.isFolder
        let known = parent.named[name]
        if let known, known.info.isFolder {
          if isLast, isFolder { known.info.modified = entry.modified ?? known.info.modified }
          parent = known
          continue
        }
        guard known != nil || nodes < Self.nodeLimit else { break }
        var info = PeekInfo(name: name, isFolder: isFolder)
        (info.type, info.kind) = kinds.of(name, folder: isFolder)
        info.isHidden = name.hasPrefix(".") || name == "__MACOSX"
        if isLast {
          (info.size, info.modified) = (isFolder ? nil : entry.size, entry.modified)
          (info.isLink, info.isLocked) = (entry.isLink, entry.isLocked)
          if entry.isLink { info.kind = "Alias" }
        }
        if let known {
          // The same name twice: the later one is what unpacking would leave.
          known.info = info
          parent = known
          continue
        }
        let item = PeekItem(info, url: nil, parent: parent)
        item.state = .ready
        nodes += 1
        parent.named[name] = item
        parent.children.append(item)
        changed[ObjectIdentifier(parent)] = parent
        parent = item
      }
    }
    for item in changed.values { sortIfGrown(item) }
  }

  private func finishArchive(_ failure: PeekProblem?) {
    root.state = .ready
    if root.children.isEmpty { problem = failure } else if failure != nil { summary.isDamaged = true }
    addUp(root)
    isLoading = false
    isCounting = false
    sortEverything()
  }

  /// Folders in an archive are at most a few dozen deep, so this can call itself.
  @discardableResult private func addUp(_ item: PeekItem) -> PeekTotal {
    var total = PeekTotal(isPartial: item === root && (summary.isCut || summary.isDamaged))
    for child in item.children {
      if child.info.isFolder { total.add(addUp(child)) } else {
        total.add(PeekTotal(bytes: child.info.size ?? 0, isPartial: child.info.size == nil))
      }
      if options.showsHidden || !child.info.isHidden { total.items += 1 }
    }
    item.total = total
    item.childCount = item.children.filter { options.showsHidden || !$0.info.isHidden }.count
    return total
  }

  // MARK: Totals

  private func countEverything() {
    counter = PeekStop()
    let stop = counter, url = source, hidden = options.showsHidden
    isCounting = true
    running = nil
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let total = FolderReader.total(url, hidden: hidden, stop: stop) { fresh, running in
        DispatchQueue.main.async { [weak self] in
          MainActor.assumeIsolated { if !stop.isStopped { self?.take(fresh, running) } }
        }
      }
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          guard let self, !stop.isStopped else { return }
          self.root.total = total
          self.isCounting = false
        }
      }
    }
  }

  private func take(_ fresh: [String: PeekTotal], _ running: PeekTotal) {
    self.running = running
    totals.merge(fresh) { $1 }
    for (place, total) in fresh {
      guard let item = folders[place] else { continue }
      item.total = total
      itemChanged.send(item)
    }
    guard options.sort == .size, !fresh.isEmpty, sortSoon == nil else { return }
    sortSoon = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(600))
      guard !Task.isCancelled else { return }
      self?.sortSoon = nil
      self?.sortEverything()
    }
  }

  private func recount() {
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self, !self.stopper.isStopped else { return }
        if self.isArchive {
          if self.root.state == .ready { self.addUp(self.root) }
        } else {
          self.counter.stop()
          for item in self.folders.values { (item.childCount, item.asked) = (nil, false) }
          self.countEverything()
        }
      }
    }
  }

  /// "85.2 MB, 26 items" for the folder showing, and everything in it.
  var status: String {
    if problem != nil { return "" }
    let total = folder.total ?? (folder === root ? running : nil)
    guard let total else {
      return isArchive ? "Reading…" : isCounting ? "Calculating size…" : PeekText.items(folder.shown.count)
    }
    let known = isCounting && folder === root ? "…" : total.isPartial ? " or more" : ""
    return PeekText.size(total.bytes) + known + ", " + PeekText.items(total.items)
  }

  /// Anything the reader should know about what is or isn't shown.
  var warning: String? {
    var notes: [String] = []
    if summary.isDamaged { notes.append("This archive is damaged, so some items may be missing.") }
    if summary.isCut { notes.append("This archive is too large to list in full.") }
    if summary.unsafe > 0 {
      notes.append(
        summary.unsafe == 1
          ? "1 item has a path that leads outside the archive." : "\(summary.unsafe.formatted()) items have paths that lead outside the archive.")
    }
    if summary.hasLocked { notes.append("Some items need a password to open.") }
    if cutFolders.contains(folder.place) { notes.append("Only the first \(FolderReader.itemLimit.formatted()) items are shown.") }
    return notes.isEmpty ? nil : notes.joined(separator: " ")
  }

  // MARK: Details of one item

  func askDetails(_ item: PeekItem) {
    guard !item.asked, !stopper.isStopped, let url = item.url, !item.info.isCloudOnly, !item.isNotice else { return }
    let isPicture = item.info.isRegular && item.info.type.conforms(to: .image)
    // Only looking inside a protected folder would bring up a permission prompt.
    let isFolder = item.opens && !guarded.contains(item.place)
    guard isPicture || isFolder else { return }
    item.asked = true
    let hidden = options.showsHidden, stop = stopper
    details.addOperation { [weak self] in
      if stop.isStopped { return }
      let size = isPicture ? FolderReader.dimensions(url) : nil
      let count = isFolder ? FolderReader.count(url, hidden: hidden) : nil
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, !stop.isStopped, size != nil || count != nil else { return }
          (item.dimensions, item.childCount) = (size, count)
          self.itemChanged.send(item)
        }
      }
    }
  }

  // MARK: Order

  private struct Key: Sendable {
    var index: Int
    var name: String
    var isFolder: Bool
    var number: Double?
    var text: String?
  }

  private func sortEverything() {
    if options.sort == .dimensions { (folder.children.prefix(2_000)).forEach(askDetails) }
    var waiting = [root]
    while let item = waiting.popLast() {
      guard !item.children.isEmpty else { continue }
      sort(item)
      waiting += item.children.filter { !$0.children.isEmpty }
    }
    if folder.children.isEmpty { rowsChanged.send(folder) }
  }

  func sort(_ item: PeekItem) {
    let sort = options.sort, up = options.ascending, first = options.foldersFirst, hidden = options.showsHidden
    let children = item.children
    var keys: [Key] = []
    keys.reserveCapacity(children.count)
    for (index, child) in children.enumerated() where hidden || !child.info.isHidden {
      var key = Key(index: index, name: child.name, isFolder: child.info.isFolder && !child.info.isPackage)
      switch sort {
      case .name: break
      case .modified: key.number = child.info.modified?.timeIntervalSinceReferenceDate
      case .created: key.number = child.info.created?.timeIntervalSinceReferenceDate
      case .opened: key.number = child.info.opened?.timeIntervalSinceReferenceDate
      case .added: key.number = child.info.added?.timeIntervalSinceReferenceDate
      case .size: key.number = child.bytes.map(Double.init)
      case .dimensions: key.number = child.dimensions.map { $0.width * $0.height }
      case .kind: key.text = child.info.kind
      case .comments: key.text = child.info.comment.isEmpty ? nil : child.info.comment
      case .tags: key.text = child.info.tags.isEmpty ? nil : child.info.tags.joined(separator: ", ")
      }
      keys.append(key)
    }
    let id = ObjectIdentifier(item)
    let turn = (sorting[id] ?? 0) + 1
    sorting[id] = turn
    guard keys.count > 1_500 else {
      show(Self.ordered(keys, by: sort, up: up, foldersFirst: first), of: children, in: item)
      return
    }
    Task { [weak self] in
      let order = await Task.detached(priority: .userInitiated) { [keys] in
        Self.ordered(keys, by: sort, up: up, foldersFirst: first)
      }.value
      // A later batch or a new order has already asked again.
      guard let self, self.sorting[id] == turn, !self.stopper.isStopped else { return }
      self.show(order, of: children, in: item)
    }
  }

  private func show(_ order: [Int], of children: [PeekItem], in item: PeekItem) {
    item.shown = order.map { children[$0] }
    rowsChanged.send(item)
  }

  nonisolated private static func ordered(_ keys: [Key], by sort: PeekColumn, up: Bool, foldersFirst: Bool) -> [Int] {
    keys.sorted { a, b in
      if foldersFirst && a.isFolder != b.isFolder { return a.isFolder }
      if sort != .name {
        if let x = a.number, let y = b.number {
          if x != y { return (x < y) == up }
        } else if (a.number == nil) != (b.number == nil) { return a.number != nil }
        if let x = a.text, let y = b.text {
          let order = x.localizedStandardCompare(y)
          if order != .orderedSame { return (order == .orderedAscending) == up }
        } else if (a.text == nil) != (b.text == nil) { return a.text != nil }
      }
      let order = a.name.localizedStandardCompare(b.name)
      if order == .orderedSame { return a.index < b.index }
      return (order == .orderedAscending) == (sort != .name || up)
    }.map(\.index)
  }

  // MARK: Copying

  /// Where an item is. Inside an archive that is the archive's path and then the item's.
  func path(of item: PeekItem) -> String {
    item.url?.path ?? item.trail.dropFirst().reduce(source.path) { $0 + "/" + $1.name }
  }
}

extension PeekProblem {
  var short: String {
    switch self {
    case .denied: "You don’t have permission to see this folder."
    case .gone: "This folder has been moved or deleted."
    case .cloudOnly: "This folder isn’t downloaded."
    default: "This folder can’t be read."
    }
  }

  var title: String {
    switch self {
    case .denied: "No Access"
    case .gone: "Not Found"
    case .cloudOnly: "Not Downloaded"
    case .locked: "Locked Archive"
    case .damaged: "Damaged Archive"
    case .notSupported: "Can’t Show This"
    case .failed: "Can’t Read This"
    }
  }

  var detail: String {
    switch self {
    case .denied: "You don’t have permission to see what’s inside."
    case .gone: "It has been moved, renamed or deleted."
    case .cloudOnly: "Download it in Finder to see what’s inside."
    case .locked: "The names inside are encrypted and need a password."
    case .damaged: "It’s incomplete or isn’t really an archive."
    case .notSupported: "Folder Peek opens folders and zip, tar, gzip, bzip2 and xz archives."
    case .failed(let text): text
    }
  }

  var symbol: String {
    switch self {
    case .denied, .locked: "lock"
    case .gone: "questionmark.folder"
    case .cloudOnly: "icloud.and.arrow.down"
    case .damaged: "exclamationmark.triangle"
    case .notSupported, .failed: "doc.questionmark"
    }
  }
}

@MainActor enum PeekText {
  private static let bytes: ByteCountFormatter = {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    return formatter
  }()
  private static let dates: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    formatter.doesRelativeDateFormatting = true
    return formatter
  }()

  static func size(_ count: Int64) -> String { count == 0 ? "Zero KB" : bytes.string(fromByteCount: count) }
  static func items(_ count: Int) -> String { count == 1 ? "1 item" : "\(count.formatted()) items" }
  static func date(_ date: Date?) -> String { date.map(dates.string) ?? "--" }
  static func dimensions(_ size: CGSize?) -> String {
    size.map { "\(Int($0.width).formatted()) × \(Int($0.height).formatted())" } ?? "--"
  }

  static func value(_ item: PeekItem, _ column: PeekColumn) -> String {
    let info = item.info
    switch column {
    case .name: return item.name
    case .modified: return date(info.modified)
    case .created: return date(info.created)
    case .opened: return date(info.opened)
    case .added: return date(info.added)
    case .size: return item.bytes.map(size) ?? "--"
    case .kind: return info.kind
    case .comments: return info.comment
    case .tags: return info.tags.joined(separator: ", ")
    case .dimensions: return item.info.type.conforms(to: .image) ? dimensions(item.dimensions) : "--"
    }
  }

  /// The line under a tile's name.
  static func detail(_ item: PeekItem) -> String {
    if item.info.isLink { return "Alias" }
    if item.info.isCloudOnly && item.info.isFolder { return "Not downloaded" }
    if item.info.isFolder && !item.info.isPackage {
      return item.childCount.map { $0 >= 10_000 ? "10,000+ items" : items($0) } ?? ""
    }
    if let size = item.dimensions { return dimensions(size) }
    return item.bytes.map(size) ?? ""
  }
}

import Foundation
import UniformTypeIdentifiers

/// What is known about one file, gathered off the main thread.
struct PeekInfo: Sendable {
  /// As stored on disk or in the archive.
  var name: String
  var isFolder = false
  var isPackage = false
  var isLink = false
  var isRegular = true
  /// Its contents are in iCloud or another provider. Reading them would download them.
  var isCloudOnly = false
  var isHidden = false
  var isLocked = false
  var size: Int64?
  var modified: Date?
  var created: Date?
  var opened: Date?
  var added: Date?
  var kind = ""
  var type: UTType = .data
  var comment = ""
  var tags: [String] = []
}

struct PeekTotal: Sendable, Equatable {
  var bytes: Int64 = 0
  var items = 0
  /// Something couldn't be read, was left alone, or there was too much to count.
  var isPartial = false

  mutating func add(_ other: PeekTotal) {
    bytes = bytes.addingReportingOverflow(other.bytes).overflow ? .max : bytes + other.bytes
    items += other.items
    isPartial = isPartial || other.isPartial
  }
}

/// A row or tile. A class, because the outline view recognises rows by identity.
@MainActor final class PeekItem: NSObject {
  enum State { case idle, loading, ready }

  var info: PeekInfo
  /// Safe to show: no control characters, or marks that reverse how a name reads.
  let name: String
  /// Nil inside an archive.
  let url: URL?
  /// Where it is below the previewed folder, "" for that folder itself.
  let place: String
  private(set) weak var parent: PeekItem?
  /// An explanation in place of files, such as for a folder that can't be read.
  let isNotice: Bool

  var state = State.idle
  var children: [PeekItem] = []
  /// The children in order, without the hidden ones.
  var shown: [PeekItem] = []
  /// For archives, whose entries arrive in any order.
  var named: [String: PeekItem] = [:]
  var total: PeekTotal?
  var childCount: Int?
  var dimensions: CGSize?
  var asked = false
  var sortedCount = 0

  init(_ info: PeekInfo, url: URL?, parent: PeekItem?, notice: Bool = false) {
    self.info = info
    self.url = url
    self.parent = parent
    isNotice = notice
    name = PeekName.clean(info.name, onDisk: url != nil)
    if let parent { place = parent.place.isEmpty ? info.name : parent.place + "/" + info.name } else { place = "" }
  }

  static func notice(_ text: String, in parent: PeekItem) -> PeekItem {
    PeekItem(PeekInfo(name: text, isRegular: false), url: nil, parent: parent, notice: true)
  }

  /// Links are never followed, so a loop of them can't trap anyone.
  var opens: Bool { info.isFolder && !info.isPackage && !info.isLink && !info.isCloudOnly && !isNotice }
  var bytes: Int64? { info.isFolder ? total?.bytes : info.size }

  var trail: [PeekItem] {
    var list = [self]
    while let up = list[0].parent { list.insert(up, at: 0) }
    return list
  }
}

enum PeekName {
  /// Names in archives and on disk are untrusted. A right-to-left mark can make "exe.gpj" of
  /// "jpg.exe", and a line break pasted into Terminal would run what follows it.
  static func clean(_ name: String, onDisk: Bool = false) -> String {
    var text = ""
    text.unicodeScalars.reserveCapacity(min(name.utf8.count, 1024))
    for (index, scalar) in name.unicodeScalars.enumerated() {
      if index >= 1024 {
        text += "…"
        break
      }
      switch scalar.value {
      case 0..<0x20, 0x7F..<0xA0, 0x061C, 0x200B, 0x200E, 0x200F, 0x2028...0x202E, 0x2066...0x2069, 0xFEFF:
        text.unicodeScalars.append("\u{FFFD}")
      // The Finder shows a stored colon as the slash that was typed.
      case 0x3A where onDisk: text += "/"
      default: text.unicodeScalars.append(scalar)
      }
    }
    return text.isEmpty ? "Unnamed" : text
  }
}

/// Kinds as the Finder words them, looked up once for each extension.
struct PeekKinds {
  private var known: [String: (UTType, String)] = [:]

  mutating func of(_ name: String, folder: Bool, type exact: UTType? = nil) -> (UTType, String) {
    let ending = (name as NSString).pathExtension.lowercased()
    let key = exact?.identifier ?? (folder ? "/" : "." + ending)
    if let found = known[key] { return found }
    let type = exact ?? (folder ? .folder : UTType(filenameExtension: ending) ?? .data)
    var words = type == .data && !ending.isEmpty && ending.count < 12
      ? PeekName.clean(ending).uppercased() + " file" : type.localizedDescription ?? "Document"
    if type == .data && ending.isEmpty { words = "Document" }
    words = words.prefix(1).uppercased() + words.dropFirst()
    if known.count < 2_000 { known[key] = (type, words) }
    return (type, words)
  }
}

import AppKit
import UniformTypeIdentifiers

/// Turns whatever was dropped on the file shelf into a file.
enum DockDrop {
  static let types: [UTType] = [.fileURL, .image]
  /// Where pictures that arrive without a file, such as from a web page, are kept.
  static let folder = DockFiles.home.appendingPathComponent(".sweet/dockshelf", isDirectory: true)

  static func file(from provider: NSItemProvider, saveTo folder: URL = DockDrop.folder) async -> URL? {
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      let url = await withCheckedContinuation { done in
        _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
      }
      if let url, url.isFileURL { return url }
      let data = await withCheckedContinuation { done in
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
          done.resume(returning: data)
        }
      }
      if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL { return url }
    }
    let identifier = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true }
    guard let identifier, let type = UTType(identifier) else { return nil }
    let data = await withCheckedContinuation { done in
      _ = provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, _ in done.resume(returning: data) }
    }
    guard let data else { return nil }
    // A suggested name comes from another app, so only its last part is used.
    let suggested = (provider.suggestedName.map { ($0 as NSString).lastPathComponent } ?? "") as NSString
    let name = suggested.deletingPathExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    let file = folder.appendingPathComponent(
      "\(name.isEmpty ? "Image" : name) \(UUID().uuidString.prefix(6)).\(type.preferredFilenameExtension ?? "png")")
    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try data.write(to: file, options: .withoutOverwriting)
      return file
    } catch { return nil }
  }
}

import Foundation
import NaturalLanguage
import Vision

struct ImageIndex: Equatable, Codable {
  var text = ""
  var labels: [String] = []
  var ocrFailed = false

  static func analyze(_ data: Data) -> Self {
    let handler = VNImageRequestHandler(data: data)
    let ocr = VNRecognizeTextRequest()
    ocr.recognitionLevel = .accurate
    ocr.usesLanguageCorrection = true
    ocr.automaticallyDetectsLanguage = true
    let classifier = VNClassifyImageRequest()
    let failed = (try? handler.perform([ocr])) == nil
    try? handler.perform([classifier])
    let text =
      ocr.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
    let labels = (classifier.results ?? []).filter { $0.confidence >= 0.25 }.prefix(6)
      .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    return Self(text: text, labels: labels, ocrFailed: failed)
  }
}

struct ClipSearch {
  static let types = [
    "link": "Link", "links": "Link", "url": "Link", "urls": "Link", "website": "Link",
    "image": "Image", "images": "Image", "photo": "Image", "photos": "Image",
    "picture": "Image", "pictures": "Image", "screenshot": "Image", "screenshots": "Image",
    "text": "Text", "texts": "Text", "file": "File", "files": "File",
  ]
  var type: String?
  var source: String?
  var terms: [String] = []
  var today = false

  init(_ input: String, sources: [String]) {
    var query = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if let source = sources.first(where: { $0.lowercased() == query }) {
      self.source = source
      return
    }
    if let range = query.range(of: "from ", options: .backwards),
      range.lowerBound == query.startIndex
        || query[query.index(before: range.lowerBound)].isWhitespace
    {
      let tail = String(query[range.upperBound...])
      let app = sources.sorted { $0.count > $1.count }.first {
        tail == $0.lowercased() || tail.hasPrefix($0.lowercased() + " ")
      }
      if !tail.isEmpty {
        source = app ?? tail
        query = String(query[..<range.lowerBound]) + String(tail.dropFirst(source!.count))
      }
    }
    let tokenizer = NLTokenizer(unit: .word)
    tokenizer.string = query
    tokenizer.enumerateTokens(in: query.startIndex..<query.endIndex) { range, _ in
      let token = String(query[range])
      if type == nil, let label = Self.types[token] {
        type = label
      } else if token == "today" {
        today = true
      } else {
        terms.append(token)
      }
      return true
    }
    if type != nil || source != nil || today {
      terms.removeAll {
        [
          "show", "me", "my", "find", "all", "of", "with", "containing", "the", "i", "copied",
          "from", "in", "a", "for", "about",
        ].contains($0)
      }
    }
    if type == nil && source == nil && !query.isEmpty && !today && terms.isEmpty { terms = [query] }
  }

  func matches(_ clip: Clip) -> Bool {
    if let type, !clip.label.hasPrefix(type) { return false }
    if let source, !clip.source.localizedCaseInsensitiveContains(source) { return false }
    if today && !Calendar.current.isDateInToday(clip.date) { return false }
    guard !terms.isEmpty else { return true }
    let fields = [
      clip.source, clip.searchText, clip.label, clip.collection ?? "",
      clip.index?.text ?? "", clip.index?.labels.joined(separator: " ") ?? "",
    ]
    return terms.allSatisfy { term in
      fields.contains { field in
        field.localizedCaseInsensitiveContains(term)
          || (term.count > 4 && term.hasSuffix("s")
            && field.localizedCaseInsensitiveContains(String(term.dropLast())))
      }
    }
  }
}

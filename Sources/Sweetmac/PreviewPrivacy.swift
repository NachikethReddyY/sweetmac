import Foundation

enum PreviewPrivacy: Equatable {
  case visible, checking, hidden

  private static let patterns = [
    // Credentials, private keys and token-bearing URLs.
    #"(?i)\b(?:api[ _-]?key|access[ _-]?token|secret|password|passcode|token|auth|signature|client_secret|private_key|x-amz-signature)["']?\s*[:=]\s*\S+"#,
    #"(?i)\b(?:bearer\s+|sk[-_]|pk_(?:live|test)_|gh[pousr]_|github_pat_|xox[baprs]-|AIza|AKIA|ASIA|glpat-|npm_|eyJ)[a-z0-9_./+=-]{8,}"#,
    #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
    #"\b(?=[A-Za-z0-9_+=]{28,}\b)(?=[A-Za-z0-9_+=]*\d)(?=[A-Za-z0-9_+=]*[A-Z])(?=[A-Za-z0-9_+=]*[a-z])[A-Za-z0-9_+=]+\b"#,
    // Payment cards, domestic and international phone numbers, PINs and verification codes.
    #"(?<!\d)(?:\+?\d[\s().–-]{0,3}){9,19}(?!\d)"#,
    #"(?<!\d)\d{3}[-. ]\d{4}(?!\d)"#,
    #"(?i)\b(?:otp|pin|cvv|cvc|code|redeem|serial|license|verification|2fa|security key)\b[\s:=#-]*(?:is\s+)?(?=[A-Z0-9-]{0,31}\d)[A-Z0-9-]{3,32}\b"#,
    #"(?m)^\s*\d{4,8}\s*$"#,
    #"\b(?:[A-Z0-9]{4,5}-){2,5}[A-Z0-9]{4,5}\b"#,
    #"\b(?=[A-Z0-9 ]{0,28}\d)(?:[A-Z0-9]{4,5} ){2,4}[A-Z0-9]{4,5}\b"#,
    #"\b(?=[A-Z0-9]{8,27}\b)(?=[A-Z0-9]*\d)(?=[A-Z0-9]*[A-Z])[A-Z0-9]+\b"#,
  ].map { try! NSRegularExpression(pattern: $0) }

  static func classify(_ text: String) -> Self {
    // Bound the work on the UI thread and never show an unchecked prefix.
    guard text.utf8.count <= 65536 else { return .hidden }
    let input = text.precomposedStringWithCompatibilityMapping
    let range = NSRange(input.startIndex..., in: input)
    return patterns.contains { $0.firstMatch(in: input, range: range) != nil } ? .hidden : .visible
  }

  static func classify(_ clip: Clip) -> Self {
    if clip.label == "Image" {
      guard let index = clip.index else { return .checking }
      return index.ocrFailed ? .hidden : classify(index.text)
    }
    return classify(clip.payload.description)
  }
}

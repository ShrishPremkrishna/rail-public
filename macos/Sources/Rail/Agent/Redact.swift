import Foundation

/// Masks anything shaped like a key before an agent's error output reaches the screen or a saved chat.
enum Redact {
  private static let patterns: [NSRegularExpression] = [
    #"sk-ant-[A-Za-z0-9_\-]{8,}"#,
    #"\bsk-[A-Za-z0-9_\-]{16,}"#,
    #"\b(?:ghp|gho|ghs|ghu|github_pat)_[A-Za-z0-9_]{16,}"#,
    #"\bxox[abprs]-[A-Za-z0-9\-]{10,}"#,
    #"\bAKIA[0-9A-Z]{16}\b"#,
    #"\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}"#,
    #"(?i)\bbearer\s+[A-Za-z0-9._~+/=\-]{8,}"#,
    #"(?i)((?:api[_\-]?key|access[_\-]?token|auth[_\-]?token|refresh[_\-]?token|secret|password|authorization|x-api-key)["']?\s*[:=]\s*["']?)[^\s"',;]{6,}"#,
  ].compactMap { try? NSRegularExpression(pattern: $0) }

  static func text(_ input: String) -> String {
    var text = input
    for (index, pattern) in patterns.enumerated() {
      // The key=value pattern keeps its key name. The rest replace the whole match.
      let template = index == patterns.count - 1 ? "$1[redacted]" : "[redacted]"
      text = pattern.stringByReplacingMatches(
        in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
    return text
  }
}

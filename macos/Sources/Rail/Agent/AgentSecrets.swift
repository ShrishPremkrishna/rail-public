import Foundation
import Security

/// API keys live in the login Keychain, one item per provider. Never in settings files,
/// argv, child environments, logs or error text.
enum AgentKeychain {
  static let service = "Rail agent API key"

  static func key(for kind: AgentProviderKind) -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: kind.rawValue,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var out: AnyObject?
    guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
      let data = out as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty
    else { return nil }
    Redact.register(key)
    return key
  }

  /// Whether a key is saved, read from attributes only (never the secret itself).
  static func hasKey(for kind: AgentProviderKind) -> Bool {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: kind.rawValue,
      kSecReturnAttributes as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var out: AnyObject?
    return SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess
  }

  /// Saves or replaces the key; nil or empty removes it. A failed replacement leaves the old
  /// key in place.
  @discardableResult
  static func setKey(_ key: String?, for kind: AgentProviderKind) -> Bool {
    let base: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: kind.rawValue,
    ]
    let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !trimmed.isEmpty else {
      let rc = SecItemDelete(base as CFDictionary)
      return rc == errSecSuccess || rc == errSecItemNotFound
    }
    Redact.register(trimmed)
    let value: [String: Any] = [kSecValueData as String: Data(trimmed.utf8)]
    let updated = SecItemUpdate(base as CFDictionary, value as CFDictionary)
    if updated == errSecSuccess { return true }
    guard updated == errSecItemNotFound else { return false }
    var add = base
    add[kSecValueData as String] = Data(trimmed.utf8)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
    return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
  }
}

/// Masks credentials in any text Rail shows or stores: keys it knows about, plus common
/// token shapes (API keys, bearer tokens, JWTs, key=value secrets).
enum Redact {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var known = Set<String>()

  static func register(_ secret: String) {
    guard secret.count >= 8 else { return }
    lock.lock()
    known.insert(secret)
    lock.unlock()
  }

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

  /// For model answers: masks only keys Rail has registered, so ordinary prose
  /// ("the ring bearer", "The secret: nobody") passes through untouched.
  static func knownKeys(_ input: String) -> String {
    var s = input
    lock.lock()
    let secrets = known
    lock.unlock()
    for k in secrets where s.contains(k) { s = s.replacingOccurrences(of: k, with: "[redacted]") }
    return s
  }

  /// For errors, stderr and logs: registered keys plus common token shapes.
  static func text(_ input: String) -> String {
    var s = input
    lock.lock()
    let secrets = known
    lock.unlock()
    for k in secrets where s.contains(k) { s = s.replacingOccurrences(of: k, with: "[redacted]") }
    for (i, re) in patterns.enumerated() {
      let range = NSRange(s.startIndex..., in: s)
      // The key=value pattern keeps its key name; the rest replace the whole match.
      let template = i == patterns.count - 1 ? "$1[redacted]" : "[redacted]"
      s = re.stringByReplacingMatches(in: s, range: range, withTemplate: template)
    }
    return s
  }
}

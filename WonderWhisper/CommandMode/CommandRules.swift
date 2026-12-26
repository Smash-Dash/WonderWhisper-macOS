import CryptoKit
import Foundation

/// The Command rules saved in Settings, as writing instructions for a session. Only rules the
/// user wrote are used: the defaults the app came with were written for the one-shot Command Mode
/// and work against a conversation about a draft.
enum CommandRules {
  /// SHA-256 of every default Command rules text the app has shipped.
  private static let shippedDefaults: Set<String> = [
    "84b278cd813bd55e498b4189ec03c6934c56a385c2b535750d1b1805b63d9122",
    "958b8d2f4d367286a4a063fa6192ece9a60f9844704da1f3333723e4d7f440bf"
  ]

  static func custom(in saved: String) -> String? {
    let rules = saved.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !rules.isEmpty,
          rules != SimpleModeDefaults.defaultRules(for: .command)
            .trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
    let digest = SHA256.hash(data: Data(rules.utf8)).map { String(format: "%02x", $0) }.joined()
    return shippedDefaults.contains(digest) ? nil : rules
  }
}

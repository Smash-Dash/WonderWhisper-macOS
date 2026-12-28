import CryptoKit
import Foundation

/// The instructions saved on the Command page: how a session writes, unless a turn says otherwise.
/// A new install starts with `DefaultInstructions`.
enum CommandRules {
  /// SHA-256 of every earlier default. They were written for the one-shot Command Mode.
  private static let earlierDefaults: Set<String> = [
    "84b278cd813bd55e498b4189ec03c6934c56a385c2b535750d1b1805b63d9122",
    "958b8d2f4d367286a4a063fa6192ece9a60f9844704da1f3333723e4d7f440bf"
  ]

  /// The current default when `saved` is an earlier one, else nil: what the user wrote or cleared
  /// is never replaced. An update does not change the spelling, so it is the one that sessions
  /// had with an earlier default: American in the United States, British anywhere else.
  static func upgraded(
    _ saved: String, region: Locale.Region? = Locale.current.region
  ) -> String? {
    let digest = SHA256.hash(data: Data(trimmed(saved).utf8))
      .map { String(format: "%02x", $0) }.joined()
    guard earlierDefaults.contains(digest) else { return nil }
    return DefaultInstructions.text(americanSpelling: region == .unitedStates)
  }

  /// What a session is sent of `saved`: nothing when the box is empty.
  static func instructions(in saved: String) -> String? {
    let rules = trimmed(saved)
    return rules.isEmpty ? nil : rules
  }

  private static func trimmed(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

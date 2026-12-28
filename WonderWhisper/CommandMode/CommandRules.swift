import CryptoKit
import Foundation

/// The instructions on the Command page: how a session writes, unless a turn says otherwise.
enum CommandRules {
  /// Whether English is written in American spelling: on a Mac set to the United States.
  static var usesAmericanSpelling: Bool { Locale.current.region == .unitedStates }

  /// What a new install starts with, and what "Restore Default" brings back.
  static func standard(americanSpelling: Bool = usesAmericanSpelling) -> String {
    let spelling = americanSpelling ? "American" : "British"
    return """
      Use \(spelling) English and reformat the text to optimise for visual structure, \
      brevity and readability.

      Assume the reader has ADHD. The goal is to make the content easy to scan, digest and \
      fully understand in a single pass.

      Follow these formatting and writing guidelines:

      • Use clear headings and subheadings where appropriate.
      • Use numbered and bullet lists to break down information.
      • Keep paragraphs short and visually distinct.
      • Prioritise key information and remove unnecessary repetition.
      • Prefer numerals over written numbers (e.g. 5 instead of five).
      • Prefer symbols where appropriate (e.g. %, +, &, £).
      • Use concise, direct and easily digestible language.
      • Maintain sufficient white space between sections.
      • Preserve the original meaning and important context.
      • Avoid unnecessary filler and overly complex sentences.
      • Never use em dashes.
      • Never begin a sentence with "And".

      Prioritise clarity and comprehension without sacrificing important details.
      """
  }

  /// Whether nobody changed the default, in either spelling: settings sync between Macs.
  static func isStandard(_ rules: String) -> Bool {
    let rules = trimmed(rules)
    return [false, true].contains { rules == standard(americanSpelling: $0) }
  }

  /// SHA-256 of every earlier default. They were written for the one-shot Command Mode.
  private static let earlierDefaults: Set<String> = [
    "84b278cd813bd55e498b4189ec03c6934c56a385c2b535750d1b1805b63d9122",
    "958b8d2f4d367286a4a063fa6192ece9a60f9844704da1f3333723e4d7f440bf"
  ]

  /// The current default when `saved` is an earlier one, else nil: what the user wrote or cleared
  /// is never replaced.
  static func upgraded(
    _ saved: String, americanSpelling: Bool = usesAmericanSpelling
  ) -> String? {
    let digest = SHA256.hash(data: Data(trimmed(saved).utf8))
      .map { String(format: "%02x", $0) }.joined()
    return earlierDefaults.contains(digest) ? standard(americanSpelling: americanSpelling) : nil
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

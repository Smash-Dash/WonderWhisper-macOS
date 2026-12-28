import Foundation

/// The text that both the Rules of the Dictation page and the Instructions of the Command page
/// start with, and that "Restore Default" brings back.
enum DefaultInstructions {
  static func text(americanSpelling: Bool = usesAmericanSpelling) -> String {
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
      • Convert dictated emojis, for example fire emoji into 🔥.
      • Use concise, direct and easily digestible language.
      • Maintain sufficient white space between sections.
      • Preserve the original meaning and important context.
      • Avoid unnecessary filler and overly complex sentences.
      • Never use em dashes.
      • Never begin a sentence with "And".
      • Do not use markdown syntax in the output.
      • Write what the speaker would have typed, not what they said aloud. Cut speech-only words \
      (openers, run-ups, check-ins) unless they add real meaning or tone.

      Prioritise clarity and comprehension without sacrificing important details.
      """
  }

  /// Whether nobody changed the default, in either spelling: settings sync between Macs.
  static func isUnedited(_ rules: String) -> Bool {
    let rules = rules.trimmingCharacters(in: .whitespacesAndNewlines)
    return [false, true].contains { rules == text(americanSpelling: $0) }
  }

  // MARK: - Spelling

  /// Regions where English is written the British way, or closer to it than to the American.
  private static let britishSpellingRegions: Set<Locale.Region> = [
    "GB", "GG", "IM", "JE", "IE", "MT", "AU", "NZ", "CA", "SG", "MY", "BN", "HK", "IN", "PK", "BD",
    "LK", "ZA", "KE", "NG", "GH"
  ]

  static func usesAmericanSpelling(in region: Locale.Region?) -> Bool {
    region.map { !britishSpellingRegions.contains($0) } ?? true
  }

  /// The spelling of the region this Mac is set to. It only fills in the default and stands in when
  /// there are no instructions: a saved text keeps its own.
  static var usesAmericanSpelling: Bool { usesAmericanSpelling(in: Locale.current.region) }
}

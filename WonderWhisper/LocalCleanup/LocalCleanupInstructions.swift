import Foundation

/// The user's own instructions as the built-in model gets them.
enum LocalCleanupInstructions {
  /// The default instructions in a short form, for this model only: with the long text it turns
  /// single sentences into headed documents. No times, dates or amounts, which it would copy.
  static func shortDefault(americanSpelling: Bool) -> String {
    """
    - \(americanSpelling ? "American spelling: color, organize." : "British spelling: colour, organise.")
    - Digits and symbols, never number words.
    - Short paragraphs. Steps, or 3 or more points: a list, one item per line, with "1." or "-".
    - Chat messages stay short, with no headings.
    - "fire emoji" becomes 🔥. No markdown, no em dashes. Never start a sentence with "And".
    """
  }

  /// `settings` as they are saved, before any default is filled in: rules the user has cleared
  /// stay cleared. The header and footer describe the cloud prompt, so only what the user wrote
  /// into them is taken over.
  static func text(for settings: SimplePromptSettings) -> String {
    let rules = settings.rules.trimmingCharacters(in: .whitespacesAndNewlines)
    let own = DefaultInstructions.isUnedited(rules)
      ? shortDefault(americanSpelling: rules == DefaultInstructions.text(americanSpelling: true)) : rules
    let header = addedLines(in: settings.header, to: SimpleModeDefaults.systemHeader(for: .dictation))
    let footer = addedLines(in: settings.footer, to: SimpleModeDefaults.systemFooter(for: .dictation))
    return ([header, own, footer].filter { !$0.isEmpty }).joined(separator: "\n")
  }

  private static let cloudTag = LocalCleanupPattern(#"</?[A-Z]+(?:_[A-Z]+)*\b[^>\n]*>"#)

  private static func addedLines(in text: String, to standard: String) -> String {
    func lines(_ text: String) -> [String] {
      text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
    }
    let known = Set(lines(standard))
    return lines(text).filter { !$0.isEmpty && !known.contains($0) && !cloudTag.matches($0) }
      .joined(separator: "\n")
  }
}

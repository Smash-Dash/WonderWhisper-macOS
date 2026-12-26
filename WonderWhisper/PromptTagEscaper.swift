import Foundation

/// Writes the `<` of a prompt's own tags as `&lt;`, so text put into a message can neither close
/// its block nor open another one.
struct PromptTagEscaper: Sendable {
  /// Immutable and documented as safe to share across threads.
  private struct Patterns: @unchecked Sendable {
    let start: NSRegularExpression?
    let escaped: NSRegularExpression?
  }

  private let patterns: Patterns

  /// The `<` of a tag. Written in capitals as the message writes it, a tag always matches. In any
  /// other case it matches only as a bare tag, and an opening one only when it does not follow a
  /// word, so ordinary code (`<input type="text">`, `Promise<Output>`) is left as it is.
  init(tags: [String]) {
    let names = tags.joined(separator: "|")
    let pattern = [
      #"<(?=\s*/?\s*(?:\#(names))\b)"#,
      #"<(?=\s*/\s*(?i:\#(names))\s*>)"#,
      #"(?<!\w)<(?=\s*(?i:\#(names))\s*/?\s*>)"#
    ].joined(separator: "|")
    patterns = Patterns(
      start: try? NSRegularExpression(pattern: pattern),
      escaped: try? NSRegularExpression(
        pattern: pattern.replacingOccurrences(of: "<(?=", with: "&lt;(?=")
      )
    )
  }

  func escaping(_ text: String) -> String {
    text.contains("<") ? Self.replace(patterns.start, in: text, with: "&lt;") : text
  }

  /// Undoes `escaping` in an answer that repeats the text.
  func unescaping(_ text: String) -> String {
    text.contains("&lt;") ? Self.replace(patterns.escaped, in: text, with: "<") : text
  }

  private static func replace(
    _ pattern: NSRegularExpression?, in text: String, with replacement: String
  ) -> String {
    guard let pattern else { return text }
    return pattern.stringByReplacingMatches(
      in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement
    )
  }
}

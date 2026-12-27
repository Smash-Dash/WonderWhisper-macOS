import Foundation

/// Finds what is left of the answer's own tags in a text, where whole ones are escaped. Only two
/// things count: one of the names as a tag in capitals, whole or cut off at the very end, and a
/// misspelt closing tag at the very end. Everything else is text, however much it looks like a tag:
/// refusing what the user wants is worse than a rare slip of the writer.
struct CommandTagPieces: Sendable {
  static let names = ["READING", "SCOPE", "DRAFT", "EDIT", "LOCK", "UNLOCK", "LOOKUP", "REMEMBER"]

  /// The starts of tags in the draft and in the spoken words, where whole ones are escaped.
  private let known: Set<String>
  private let said: Set<String>

  init(draft: String? = nil, spoken: [String] = []) {
    let source = ([draft ?? ""] + spoken).map(CommandPrompt.tags.escaping).joined(separator: "\n")
    known = Set(source.matches(of: #/</?[A-Za-z]+/#).map { String($0.output) })
    said = Set(spoken.flatMap { $0.lowercased().split { !$0.isLetter }.map(String.init) })
  }

  /// Whether `text`, as the writer sent it, holds a piece of a tag.
  func isIn(_ text: String) -> Bool {
    guard text.contains("<") else { return false }
    if Patterns.whole.first(in: text) != nil { return true }
    if let cut = Patterns.cutOpening.first(in: text) { return !known.contains(cut.word) }
    guard let end = Patterns.closing.first(in: text) else { return false }
    guard !end.word.isEmpty else { return !end.hasBracket }
    guard end.word.first?.isUppercase == true, !known.contains("</" + end.word),
          // An element of its own, such as `<LOC>…</LOC>`.
          !text.contains("<\(end.word)>"), !text.contains("<\(end.word) ") else { return false }
    if Self.names.contains(where: { $0.hasPrefix(end.word) }) { return true }
    return !said.contains(end.word.lowercased()) && Self.isMisspelt(end.word)
  }

  /// Which tags are opened in `text`, in any case.
  static func names(openedIn text: String) -> Set<String> {
    Set(Patterns.opened.words(in: text).map { $0.uppercased() })
  }

  /// Which are closed in it, as they are written there.
  static func tags(closedIn text: String) -> Set<String> { Patterns.closed.words(in: text) }

  // MARK: - While an answer arrives

  /// `raw` without the few characters at its end that can still become a tag or a piece of one, or
  /// the escaped `<` of one. What was let through is never held back again.
  static func settled(_ raw: String) -> String {
    var text = raw[...]
    while let start = unsettledEnd(of: text) { text = text[..<start] }
    return String(text)
  }

  private static func unsettledEnd(of text: Substring) -> String.Index? {
    guard text.suffix(tailLength).contains(where: { $0 == "<" || $0 == "&" }) else { return nil }
    let tail = String(text.suffix(tailLength))
    func start(_ found: Match) -> String.Index {
      text.index(text.endIndex, offsetBy: -tail.distance(from: found.start, to: tail.endIndex))
    }
    if let opening = Patterns.arriving.first(in: tail) { return start(opening) }
    guard let end = Patterns.closing.first(in: tail) else { return nil }
    let word = end.word
    let isCapital = word.first?.isUppercase == true
    let isOpen: Bool
    if word.isEmpty {
      isOpen = !end.hasBracket
    } else if end.hasBracket {
      // Not a whole one: nothing can be added to it.
      isOpen = isCapital && !names.contains(word)
        && (names.contains { $0.hasPrefix(word) } || isMisspelt(word))
    } else {
      isOpen = names.contains { name in
        name.hasPrefix(word.uppercased())
          || isCapital && name.indices.contains { isOneSlip(word, String(name[...$0])) }
      }
    }
    return isOpen ? start(end) : nil
  }

  /// Longer than any tag of the form.
  private static let tailLength = 48

  // MARK: - One slip

  private static func isMisspelt(_ word: String) -> Bool {
    word.count > 2 && names.contains { isOneSlip(word, $0) }
  }

  /// Whether one character too many, missing or wrong, or two that changed places, is all that
  /// tells `one` from `other`.
  private static func isOneSlip(_ one: String, _ other: String) -> Bool {
    let start = zip(one, other).prefix { $0 == $1 }.count
    let one = one.dropFirst(start), other = other.dropFirst(start)
    let end = zip(one.reversed(), other.reversed()).prefix { $0 == $1 }.count
    let left = one.dropLast(end), right = other.dropLast(end)
    return max(left.count, right.count) <= 1
      || left.count == 2 && left.elementsEqual(right.reversed())
  }

  // MARK: - Patterns

  private struct Match {
    let start: String.Index
    /// The name in it, as it is written.
    let word: String
    let hasBracket: Bool
  }

  /// `NSRegularExpression` is immutable and documented as safe to share across threads.
  private struct Pattern: @unchecked Sendable {
    let expression: NSRegularExpression?

    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
      expression = try? NSRegularExpression(pattern: pattern, options: options)
    }

    func first(in text: String) -> Match? {
      let range = NSRange(text.startIndex..., in: text)
      guard let match = expression?.firstMatch(in: text, range: range),
            let whole = Range(match.range, in: text) else { return nil }
      let word = Self.word(of: match, in: text).trimmingCharacters(in: .whitespaces)
      return Match(start: whole.lowerBound, word: word, hasBracket: text[whole].contains(">"))
    }

    func words(in text: String) -> Set<String> {
      let range = NSRange(text.startIndex..., in: text)
      let matches = expression?.matches(in: text, range: range) ?? []
      return Set(matches.map { Self.word(of: $0, in: text) })
    }

    private static func word(of match: NSTextCheckingResult, in text: String) -> String {
      (1..<match.numberOfRanges).lazy.compactMap { Range(match.range(at: $0), in: text) }.first
        .map { String(text[$0]) } ?? ""
    }
  }

  private enum Patterns {
    private static let name = "(?:\(names.joined(separator: "|")))"
    private static let attribute = "(?:block|after|draft)"
    private static let attributeStart = starts(of: ["block", "after", "draft"])

    static let whole = Pattern(#"</?\#(name)(?:\s*/?>|\s+\#(attribute)\s*=)"#)
    static let cutOpening = Pattern(
      #"(<\#(starts(of: names, from: 2)))\s*\z|(<\#(name))\s+\#(attributeStart)\s*\z"#
    )
    /// The last closing tag, whatever its name, when nothing comes after it.
    static let closing = Pattern(#"</(?:([A-Za-z][^<>\n]{0,8})?>?)\s*\z"#)

    static let opened = Pattern(#"<(\#(name))(?=[\s/>]|\z)"#, .caseInsensitive)
    static let closed = Pattern(#"</(\#(name))(?=[\s/>]|\z)"#, .caseInsensitive)

    /// An opening tag that has not ended, or the start of an escaped tag.
    static let arriving = Pattern(
      #"(?:<(?:\#(starts(of: names)))?"#
        + #"|<\#(starts(of: names, from: 2))\s*"#
        + #"|<\#(name)(?:\s+\#(attribute)\s*=\s*(?:["'][^"'<>]{0,12}["']?|[^\s"'<>]{0,12}))*"#
        + #"(?:\s+\#(attributeStart))?\s*/?"#
        + #"|&(?:l(?:t(?:;\s*/?\s*(?:\#(starts(of: CommandPrompt.tagNames))\s*/?\s*)?)?)?)?)\z"#,
      .caseInsensitive
    )

    /// All beginnings of `words` with at least `count` letters.
    private static func starts(of words: [String], from count: Int = 1) -> String {
      let starts = words.flatMap { word in (count...word.count).map { String(word.prefix($0)) } }
      return "(?:\(Set(starts).sorted { $0.count > $1.count }.joined(separator: "|")))"
    }
  }
}

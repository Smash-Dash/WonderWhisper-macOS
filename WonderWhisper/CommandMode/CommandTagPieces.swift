import Foundation

/// Finds what is left of the answer's own tags in a text: whole, cut or misspelt. In a text they
/// are escaped, so a piece of one is a mistake in the form and must not end up in a draft.
///
/// Everything else with a `<` is text. A word that only resembles one of the tags counts as text
/// too when it was in the draft before, or when the user said it.
struct CommandTagPieces: Sendable {
  static let names = ["READING", "SCOPE", "DRAFT", "EDIT", "LOCK", "UNLOCK", "LOOKUP", "REMEMBER"]

  /// The draft and the spoken words the way the writer got them, with whole tags escaped.
  private let source: String
  /// What looks like a tag in there.
  private let known: Set<String>
  private let said: Set<String>

  init(draft: String? = nil, spoken: [String] = []) {
    source = ([draft ?? ""] + spoken).map(CommandPrompt.tags.escaping).joined(separator: "\n")
    known = Set(Self.tokens(in: source).map(\.text))
    said = Set(spoken.flatMap {
      $0.lowercased().split { !$0.isLetter }.map(String.init)
    })
  }

  /// Whether `text`, as the writer sent it, holds a piece of a tag.
  func isIn(_ text: String) -> Bool {
    guard text.contains(where: { $0 == "<" || $0 == ">" }) else { return false }
    let tokens = Self.tokens(in: text)
    let paired = Set(tokens.filter { !$0.isClosing }.map(\.word))
      .intersection(tokens.filter(\.isClosing).map(\.word))
    return tokens.contains { token in
      !known.contains(token.text) && isPiece(token, isPaired: paired.contains(token.word))
    } || hasTorn(text)
  }

  /// Which tags are opened, or closed, in `text`, spelt right or nearly.
  static func names(openedIn text: String) -> Set<String> { names(in: text, isClosing: false) }
  static func names(closedIn text: String) -> Set<String> { names(in: text, isClosing: true) }

  private static func names(in text: String, isClosing: Bool) -> Set<String> {
    tokens(in: text).filter { $0.isClosing == isClosing }.reduce(into: []) { found, token in
      let word = token.word.uppercased()
      guard endsWord(token.next) else { return }
      if names.contains(word) {
        found.insert(word)
      } else if word.count > 1 {
        found.formUnion(names.filter { $0.hasPrefix(word) || resembles(word, $0) })
      }
    }
  }

  // MARK: - While an answer arrives

  /// `raw` without a last piece that can still become one of the tags, or the escaped `<` of one.
  /// What has once been let through never is held back again, so the text on screen only grows.
  static func settled(_ raw: String) -> String {
    let end = NSRange(raw.index(raw.endIndex, offsetBy: -100, limitedBy: raw.startIndex)
      .map { $0..<raw.endIndex } ?? raw.startIndex..<raw.endIndex, in: raw)
    guard let match = Patterns.end?.firstMatch(in: raw, range: end),
          let whole = Range(match.range, in: raw) else { return raw }
    if let name = Range(match.range(at: 1), in: raw) {
      let isOver = raw[name.lowerBound...].contains(where: \.isWhitespace)
      // A `/` can have slipped in among the letters.
      let word = (isOver ? raw[name] : raw[name.lowerBound...].filter { $0 != "/" }[...])
        .uppercased()
      guard names.contains(where: { isOver ? resembles(word, $0) : canBecome(word, $0) }) else {
        return raw
      }
    }
    return String(raw[..<whole.lowerBound])
  }

  // MARK: - One tag

  private struct Token {
    /// From the `<` to the end of the word.
    let text: String
    let word: String
    let isClosing: Bool
    /// With white space between the `<` and the word.
    let isSpaced: Bool
    /// Straight behind a word, as in `Promise<Output>`.
    let followsWord: Bool
    /// The next few characters.
    let next: String
  }

  private func isPiece(_ token: Token, isPaired: Bool) -> Bool {
    let word = token.word.uppercased()
    let isCapital = token.word == word
    let isEnd = token.next.isEmpty
    let isTag = Patterns.matches(Patterns.tagEnd, token.next)
    if Self.names.contains(word) {
      if token.isSpaced { return isTag }
      if isCapital || token.isClosing { return isCapital || isEnd || Self.endsWord(token.next) }
      // `Array<Edit>` is code, `text<edit>` and `text<Edit block="2">` are not.
      if token.followsWord, token.word.first?.isUppercase == true, token.next.first == ">" {
        return false
      }
      return isEnd || Self.endsWord(token.next)
    }
    if isCapital, CommandPrompt.tagNames.contains(word) { return !token.isSpaced || isTag }
    if Self.names.contains(where: { token.word.hasPrefix($0) }), !isCapital { return true }

    let isCut = Self.names.contains { $0.hasPrefix(word) }
    let lower = token.word.lowercased()
    if said.contains(lower), !(isCapital && isCut) { return false }
    guard word.count > 1 else {
      // `</b>` and `List<E>` are common, a lone `</D>` or `<D` at the end is not.
      return isCut && isCapital && !token.isSpaced
        && (isEnd || token.isClosing && !isPaired && Self.endsWord(token.next))
    }
    let isTail = (token.isClosing || isCapital) && word.count >= 3
      && Self.names.contains { $0.hasSuffix(word) }
    let isNear = Self.names.contains { Self.resembles(word, $0) }
    guard isCut || isTail || isNear else { return false }
    if token.isSpaced { return isTag }
    if isEnd { return true }
    guard Self.endsWord(token.next) else { return false }
    if isCapital { return true }
    // An element of its own, such as `<heading>…</heading>`.
    if isPaired, !isCut { return false }
    return token.isClosing || isTag && !(token.followsWord && token.next.first == ">")
  }

  private static func endsWord(_ next: String) -> Bool {
    next.first.map { $0.isWhitespace || "/><\"'=!".contains($0) } ?? true
  }

  /// Pieces without their `<`, such as `/DRAFT>` or `block="2">`, and a `<` or `</` without a name.
  private func hasTorn(_ text: String) -> Bool {
    func found(_ pattern: NSRegularExpression?, _ isPiece: (NSTextCheckingResult) -> Bool) -> Bool {
      let matches = pattern?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
      return matches.contains { match in
        guard let range = Range(match.range, in: text), !source.contains(text[range]) else {
          return false
        }
        return isPiece(match)
      }
    }
    return found(Patterns.bareClose) { _ in true }
      || found(Patterns.broken) { match in
        guard let range = Range(match.range, in: text) else { return false }
        let letters = String(text[range].filter(\.isLetter))
        return Self.names.contains { $0 == letters || Self.resembles(letters, $0) }
      }
      || found(Patterns.bareAttribute) { match in
        guard let start = Range(match.range, in: text)?.lowerBound else { return false }
        guard let bracket = text[..<start].lastIndex(where: { $0 == "<" || $0 == ">" }) else {
          return !text[..<start].contains("&lt;")
        }
        // In a tag of another kind, or an escaped one, it is that one's.
        return text[bracket] == ">" && !text[bracket..<start].contains("&lt;")
      }
      || found(Patterns.bareName) { match in
        guard let name = Range(match.range(at: 2), in: text) else { return false }
        let word = String(text[name])
        let hasSlash = match.range(at: 1).length > 0
        return Self.names.contains { name in
          Self.resembles(word, name) || name.hasSuffix(word) || hasSlash && name.hasPrefix(word)
        }
      }
  }

  private static func tokens(in text: String) -> [Token] {
    guard text.contains("<") else { return [] }
    let range = NSRange(text.startIndex..., in: text)
    return (Patterns.token?.matches(in: text, range: range) ?? []).compactMap { match in
      guard let whole = Range(match.range, in: text),
            let start = Range(match.range(at: 1), in: text),
            let word = Range(match.range(at: 2), in: text) else { return nil }
      let before = whole.lowerBound > text.startIndex ? text[..<whole.lowerBound].last : nil
      return Token(
        text: String(text[whole]), word: String(text[word]), isClosing: text[start].contains("/"),
        isSpaced: text[start].contains(where: \.isWhitespace),
        followsWord: before.map { $0.isLetter || $0.isNumber } ?? false,
        next: String(text[whole.upperBound...].prefix(24))
      )
    }
  }

  /// Whether `word` is `name` with one slip: a letter too many, missing, wrong or in the wrong
  /// place. In a long one there may be two.
  private static func resembles(_ word: String, _ name: String) -> Bool {
    let limit = word.count >= 5 ? slips(in: name) : 1
    guard word.count > 2, abs(word.count - name.count) <= limit else { return false }
    return (distances(from: word, toStartsOf: name).last ?? .max) <= limit
  }

  /// Whether `word` can be the first letters of what `resembles` takes for `name`, or is a part of
  /// it. What is true for a word is true for all its beginnings.
  private static func canBecome(_ word: String, _ name: String) -> Bool {
    name.contains(word)
      || (distances(from: word, toStartsOf: name).min() ?? .max) <= slips(in: name)
  }

  private static func slips(in name: String) -> Int { name.count > 5 ? 2 : 1 }

  /// How many letters have to be put in, left out, replaced or swapped to get from `word` to the
  /// first 0, 1, 2 ... letters of `name`.
  private static func distances(from word: String, toStartsOf name: String) -> [Int] {
    let a = Array(word), b = Array(name)
    var older: [Int] = [], last = Array(0...b.count)
    guard !a.isEmpty else { return last }
    for i in 1...a.count {
      var row = [i]
      for j in 1...b.count {
        var cost = min(last[j] + 1, row[j - 1] + 1, last[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
        if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
          cost = min(cost, older[j - 2] + 1)
        }
        row.append(cost)
      }
      older = last
      last = row
    }
    return last
  }

  /// Immutable and documented as safe to share across threads.
  private enum Patterns {
    static let token = make(#"(<\s*(?:/\s*)*)([A-Za-z_]+)"#)
    /// What makes a word behind a `<` a tag whatever it is called.
    static let tagEnd = make(#"^(?:\s*/?>|\s+(?:block|after|draft)\s*=)"#)
    /// `less than <` can end a text, `text<` is half a tag.
    static let bareClose = make(#"</+(?=[\s<]|\z)|[^\s<]<+\s*\z"#)
    /// With something else among its letters.
    static let broken = make(#"<(?!/?[A-Z]+/?>)(?=[^<>]*[A-Z])[^<>\sa-z]{3,14}>"#)
    static let bareAttribute = make(
      #"\b(?:block|after|draft)\s*=\s*["']\[?b?[0-9][0-9b, +\[\]-]*["']\s*/?>"#
    )
    static let bareName = make(
      #"(?:(?<![<;])(?<!<\s)(/)|(?<![A-Z0-9_<;/])(?<!<\s))"#
        + #"([A-Z]{3,})(?:>|\s+(?:block|after|draft)\s*=\s*["'])"#
    )
    /// A `<`, or the start of an escaped one, with whatever of a tag has come after it.
    static let end = make(
      #"(?:(?:(?:<|&lt;)\s*)+(?:/\s*)*(?:([A-Za-z_]+)(?:[\s/][^<>]{0,80})?)?|&(?:l|lt)?)\z"#
    )

    private static func make(_ pattern: String) -> NSRegularExpression? {
      try? NSRegularExpression(pattern: pattern)
    }

    static func matches(_ pattern: NSRegularExpression?, _ text: String) -> Bool {
      pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
  }
}

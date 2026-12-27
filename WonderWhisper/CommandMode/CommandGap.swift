import Foundation

/// The place in a draft where a fact is missing, written as `[look up: what is needed]`.
enum CommandGap {
  /// Every complete gap in `text`, in order and exactly as written.
  static func all(in text: String) -> [String] {
    var gaps: [String] = []
    var start = text.startIndex
    while let open = text.range(
      of: CommandAnswerParser.gapStart, options: .literal, range: start..<text.endIndex
    ), let end = text[open.upperBound...].firstIndex(where: { $0 == "]" || $0.isNewline }) {
      if text[end] == "]" { gaps.append(String(text[open.lowerBound...end])) }
      start = text.index(after: end)
    }
    return gaps
  }

  /// The gaps that `base` did not have yet.
  static func allNew(in text: String, since base: String?) -> [String] {
    let old = Set(all(in: base ?? ""))
    return all(in: text).filter { !old.contains($0) }
  }

  /// Whether two answers lack the same thing: the same words in the same order, whatever the
  /// articles. "Address" and "email address" are two things.
  static func isSame(_ words: String, as other: String) -> Bool {
    let words = self.words(of: words)
    return !words.isEmpty && words == self.words(of: other)
  }

  private static func words(of request: String) -> [Substring] {
    CommandSpokenCue.plain(request).split(separator: " ")
      .filter { !["a", "an", "the"].contains($0) }
  }

  /// What the gap is for, in the words of whoever wrote it.
  static func request(of gap: String) -> String {
    gap.dropFirst(CommandAnswerParser.gapStart.count).dropLast()
      .trimmingCharacters(in: .whitespaces)
  }

  /// `fact` as it goes into the first `gap` of `draft`, without what the sentence there already
  /// has: "is [gap] tall" with "The tower is 330 metres tall" would have it twice.
  static func wording(of fact: String, for gap: String, in draft: String) -> String {
    guard let place = draft.range(of: gap, options: .literal) else { return fact }
    let line = draft.lineRange(for: place)
    let before = draft[line.lowerBound..<place.lowerBound]
    let after = draft[place.upperBound..<line.upperBound]
    var words = fact.split(separator: " ")
    func plain(_ word: Substring) -> String {
      word.trimmingCharacters(in: .punctuationCharacters).lowercased()
    }
    let last = before.split(whereSeparator: \.isWhitespace).last.map(plain)
    // Only in front of a number: a name can have an "is" of its own.
    if let last, ["is", "are", "was", "were"].contains(last), before.last?.isWhitespace == true,
       let verb = words.firstIndex(where: { plain($0) == last }), verb + 1 < words.count,
       words[verb + 1].contains(where: \.isNumber) {
      words.removeFirst(verb + 1)
    }
    let next = after.split(whereSeparator: \.isWhitespace).first.map(plain)
    if let next, !next.isEmpty, next.allSatisfy(\.isLetter), after.first?.isWhitespace == true,
       words.count > 1, words.last.map(plain) == next {
      words.removeLast()
    }
    // "…, Singapore." before the full stop the sentence already has.
    let endsSentence = after.first.map { ".,;:!?".contains($0) } ?? false
    let text = words.joined(separator: " ")
    return endsSentence && text.hasSuffix(".") ? String(text.dropLast()) : text
  }

  /// `draft` with `fact` in place of `gap`, as an edit of the one block the gap is in. Nil when
  /// the gap is not there, or when words in `kept` would not survive.
  static func filling(
    _ gap: String, with fact: String, in draft: String, keeping kept: [String]
  ) -> String? {
    let blocks = CommandDraftBlocks(draft)
    guard let index = blocks.blocks.firstIndex(where: {
      $0.text.range(of: gap, options: .literal) != nil
    }) else { return nil }
    var text = blocks.blocks[index].text
    guard let place = text.range(of: gap, options: .literal) else { return nil }
    text.replaceSubrange(place, with: wording(of: fact, for: gap, in: text))
    let block = (index + 1)...(index + 1)
    guard let filled = try? blocks.applying(
      [CommandEdit(place: .replacing(block), text: text)], within: .blocks([block])
    ).text, kept.allSatisfy({ CommandLockedPhrase.isKept($0, from: draft, to: filled) }) else {
      return nil
    }
    return filled
  }
}

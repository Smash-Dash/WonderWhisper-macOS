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

  /// The first gap that `base` did not have yet.
  static func new(in text: String, since base: String?) -> String? {
    let old = Set(all(in: base ?? ""))
    return all(in: text).first { !old.contains($0) }
  }

  /// What the gap is for, in the words of whoever wrote it.
  static func request(of gap: String) -> String {
    gap.dropFirst(CommandAnswerParser.gapStart.count).dropLast()
      .trimmingCharacters(in: .whitespaces)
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
    // "…, Singapore." before the full stop the sentence already has.
    let endsSentence = text[place.upperBound...].first.map { ".,;:!?".contains($0) } ?? false
    text.replaceSubrange(
      place, with: endsSentence && fact.hasSuffix(".") ? String(fact.dropLast()) : fact
    )
    let block = (index + 1)...(index + 1)
    guard let filled = try? blocks.applying(
      [CommandEdit(place: .replacing(block), text: text)], within: .blocks([block])
    ).text, kept.allSatisfy({ CommandLockedPhrase.isKept($0, from: draft, to: filled) }) else {
      return nil
    }
    return filled
  }
}

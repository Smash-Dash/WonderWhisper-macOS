import Foundation

/// Reads the writer's answer: `<READING>`, `<DRAFT>` and an optional `<LOOKUP>`.
enum CommandAnswerParser {
  enum ParseError: Error, LocalizedError, Equatable {
    case noDraft

    var errorDescription: String? { "The AI provider answered without a draft." }
  }

  /// How a gap for something that has to be looked up starts.
  static let gapStart = "[look up:"

  /// The draft as far as it has arrived; nil until its first character.
  static func partialDraft(in raw: String) -> String? {
    let text = withoutThinking(raw)
    guard let open = text.range(of: "<DRAFT>", options: .caseInsensitive) else { return nil }
    let draft: Substring
    if let close = closingTag("DRAFT", in: text, after: open.upperBound) {
      draft = text[open.upperBound..<close.lowerBound]
    } else {
      draft = droppingPartialTag("</DRAFT>", from: text[open.upperBound...])
    }
    let shown = cleaned(String(draft))
    return shown.isEmpty ? nil : shown
  }

  /// The finished answer. `current` is the draft it was asked to change: a lookup request that
  /// came alone leaves its gap at the end of that.
  static func answer(in raw: String, current: String?) throws -> CommandAnswer {
    let text = withoutThinking(raw)
    let reading = inner("READING", in: text).flatMap {
      CommandReading(rawValue: $0.lowercased())
    }
    let lookup = inner("LOOKUP", in: text)
    var draft = partialDraft(in: text) ?? ""
    if draft.isEmpty, lookup == nil {
      // A model that left the form out altogether still wrote the text.
      guard text.range(of: "<READING>", options: .caseInsensitive) == nil,
            text.range(of: "<DRAFT>", options: .caseInsensitive) == nil else {
        throw ParseError.noDraft
      }
      draft = cleaned(text)
      guard !draft.isEmpty else { throw ParseError.noDraft }
    }
    if let lookup, !draft.contains(gapStart) {
      let gap = "\(gapStart) \(lookup)]"
      let start = draft.isEmpty ? current ?? "" : draft
      draft = start.isEmpty ? gap : start + (start.last?.isWhitespace == true ? "" : " ") + gap
    }
    return CommandAnswer(reading: reading, draft: draft, lookup: lookup)
  }

  /// The answer without the thinking a reasoning model put in front of it. Nothing is left while
  /// that has not ended yet.
  private static func withoutThinking(_ raw: String) -> String {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.range(of: "<think>", options: [.caseInsensitive, .anchored]) != nil else {
      return text
    }
    guard let end = text.range(of: "</think>", options: .caseInsensitive) else { return "" }
    return withoutThinking(String(text[end.upperBound...]))
  }

  private static func inner(_ tag: String, in text: String) -> String? {
    // Outside the draft, which may be about anything.
    var outside = text
    if tag != "DRAFT", let open = text.range(of: "<DRAFT>", options: .caseInsensitive) {
      let end = closingTag("DRAFT", in: text, after: open.upperBound)?.upperBound ?? text.endIndex
      outside = String(text[..<open.lowerBound]) + String(text[end...])
    }
    guard let open = outside.range(of: "<\(tag)>", options: .caseInsensitive),
          let close = closingTag(tag, in: outside, after: open.upperBound) else { return nil }
    let value = cleaned(String(outside[open.upperBound..<close.lowerBound]))
    return value.isEmpty ? nil : value
  }

  private static func closingTag(
    _ tag: String, in text: String, after start: String.Index
  ) -> Range<String.Index>? {
    text.range(of: "</\(tag)>", options: .caseInsensitive, range: start..<text.endIndex)
  }

  /// Text without the start of a closing tag at its end, which is still arriving.
  private static func droppingPartialTag(_ tag: String, from text: Substring) -> Substring {
    for length in stride(from: min(tag.count - 1, text.count), to: 0, by: -1)
    where text.suffix(length).lowercased() == tag.prefix(length).lowercased() {
      return text.dropLast(length)
    }
    return text
  }

  private static func cleaned(_ text: String) -> String {
    PromptBuilder.removingCursorMarker(from: CommandPrompt.tags.unescaping(text))
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

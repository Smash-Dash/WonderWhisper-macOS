import Foundation

/// Reads the writer's answer: a list of tags at the top level, whatever text is between them.
/// What is inside one, such as a draft about these tags, is never read as another. It only takes
/// the answer apart; `CommandAnswerResolver` decides what of it is done.
enum CommandAnswerParser {
  /// An answer taken apart, finished or still arriving.
  struct Parts: Equatable, Sendable {
    var reading: CommandReading?
    /// Nil when the answer does not say, or says it in a way that cannot be read.
    var scope: CommandScope?
    /// The number of the draft the block numbers belong to.
    var draftNumber: Int?
    var draft: String?
    /// Whether the text has no end: it is still being written, or the answer broke off in it.
    var isDraftOpen = false
    var edits: [CommandEdit] = []
    /// Whether the last of `edits` is still being written.
    var isLastEditOpen = false
    /// Whether a text or an edit could not be read. Nothing of `edits` may be used then.
    var isMalformed = false
    /// Whether the scope could not be read, so that nobody knows what may change.
    var hasUnreadableScope = false
    /// Whether words to keep were named in a way that cannot be read.
    var hasUnreadableLock = false
    var locks: [Lock] = []
    var unlocks: [String] = []
    /// The words of the turn that ask to be remembered.
    var remembers: [String] = []
    /// Text without any tag, from a model that left the form out.
    var plainText: String?
  }

  enum Lock: Equatable, Sendable {
    case words(String)
    case blocks(ClosedRange<Int>)
  }

  /// How a gap for something that has to be looked up starts.
  static let gapStart = "[look up:"

  private struct Element {
    /// As the answer wrote it. It only ends at a closing tag written the same way.
    let tag: String
    let attributes: [String: String]
    let content: String
    let isClosed: Bool

    var name: String { tag.uppercased() }
  }

  private static let names = CommandTagPieces.names
  private static let opening = try? NSRegularExpression(
    pattern: "<(" + names.joined(separator: "|") + ")"
      + #"((?:\s+[a-z]+\s*=\s*(?:"[^"<>]*"|'[^'<>]*'|[^\s"'<>/]+))*)\s*(/?)>"#,
    options: .caseInsensitive
  )
  private static let attribute = try? NSRegularExpression(
    pattern: #"([a-z]+)\s*=\s*["']?([^"'<>]*?)["']?(?=\s+[a-z]+\s*=|\s*$)"#, options: .caseInsensitive
  )

  /// `pieces` knows what of a tag may be text. `isArriving`: there is more to come, so what has no
  /// end yet is no mistake.
  static func parts(
    of raw: String, pieces: CommandTagPieces = CommandTagPieces(), isArriving: Bool = false
  ) -> Parts {
    let (text, remembers) = takingOutMarks(
      withoutThinking(isArriving ? CommandTagPieces.settled(raw) : raw)
    )
    var (elements, outside) = elements(in: text)
    if isArriving, let last = elements.last, !last.isClosed,
       !["DRAFT", "EDIT"].contains(last.name) {
      elements.removeLast()
    }
    var parts = Parts(remembers: remembers)
    if elements.isEmpty, !pieces.isIn(text) {
      let plain = cleaned(text)
      parts.plainText = plain.isEmpty ? nil : plain
    }
    for element in elements { read(element, pieces: pieces, into: &parts) }
    // A tag that is there and could not be read as one is a rule nobody knows.
    let unread = CommandTagPieces.names(openedIn: outside)
    if unread.contains("SCOPE") { parts.hasUnreadableScope = true }
    if unread.contains("EDIT") { parts.isMalformed = true }
    if unread.contains("LOCK") { parts.hasUnreadableLock = true }
    // An end too many: the text went on after the first one. In another case it is no end.
    let written = Set(names + elements.map(\.tag))
    let ended = CommandTagPieces.tags(closedIn: outside).filter(written.contains)
      .map { $0.uppercased() }
    if ended.contains("DRAFT") { parts.draft = nil }
    if ended.contains("DRAFT") || ended.contains("EDIT") {
      parts.plainText = nil
      parts.isMalformed = true
    }
    return parts
  }

  /// What the writer marked to be remembered, and the answer without it. It only repeats words of
  /// the turn, so it does no harm wherever it is, also in the text.
  private static func takingOutMarks(_ text: String) -> (text: String, words: [String]) {
    let mark = #/\s*<REMEMBER(?:\s[^<>]*)?>([^<]*)</REMEMBER\s*>/#.ignoresCase()
    let words = text.matches(of: mark).map { cleaned(String($0.output.1)) }
    return (text.replacing(mark, with: ""), words.filter { !$0.isEmpty })
  }

  private static func read(
    _ element: Element, pieces: CommandTagPieces, into parts: inout Parts
  ) {
    guard element.isClosed || element.name == "DRAFT" || element.name == "EDIT" else {
      // Nobody knows where it was to end.
      switch element.name {
      case "SCOPE": parts.hasUnreadableScope = true
      case "LOCK": parts.hasUnreadableLock = true
      default: break
      }
      return
    }
    switch element.name {
    case "READING":
      parts.reading = parts.reading ?? CommandReading(rawValue: cleaned(element.content).lowercased())
    case "SCOPE":
      let scope = CommandScope(element.content)
      // Two of them leave open which one is meant.
      if scope == nil || parts.scope != nil { parts.hasUnreadableScope = true }
      parts.scope = scope
      if let number = element.attributes["draft"] {
        parts.draftNumber = CommandScope.number(number)
        if parts.draftNumber == nil { parts.hasUnreadableScope = true }
      }
    case "DRAFT":
      if !element.isClosed { parts.isDraftOpen = true }
      // Tags belong next to the text. In it they are escaped, or a mistake in the form.
      guard !pieces.isIn(element.content) else {
        parts.isMalformed = true
        return
      }
      let draft = cleaned(element.content)
      if parts.draft == nil, !draft.isEmpty { parts.draft = draft }
    case "EDIT":
      guard let place = place(of: element), !pieces.isIn(element.content) else {
        parts.isMalformed = true
        return
      }
      parts.isLastEditOpen = !element.isClosed
      parts.edits.append(CommandEdit(place: place, text: cleanedBlock(element.content)))
    case "LOCK":
      let words = cleaned(element.content)
      if !words.isEmpty {
        parts.locks.append(.words(words))
      } else if let range = element.attributes["block"].flatMap(CommandScope.range) {
        parts.locks.append(.blocks(range))
      }
    case "UNLOCK":
      let words = cleaned(element.content)
      if !words.isEmpty { parts.unlocks.append(words) }
    // A <LOOKUP> is no part of the form. A model that writes one took it from what it read.
    default: break
    }
  }

  private static func place(of element: Element) -> CommandEdit.Place? {
    switch (element.attributes["block"], element.attributes["after"]) {
    case (let block?, nil): return CommandScope.range(block).map(CommandEdit.Place.replacing)
    case (nil, let after?): return CommandScope.block(after).map(CommandEdit.Place.after)
    default: return nil
    }
  }

  // MARK: - Tags

  /// The tags of the answer, and all the text that is in none of them.
  private static func elements(in text: String) -> (elements: [Element], outside: String) {
    guard let opening else { return ([], text) }
    var elements: [Element] = []
    var outside = ""
    var start = text.startIndex
    while let match = opening.firstMatch(in: text, range: NSRange(start..., in: text)),
          let whole = Range(match.range, in: text), let name = Range(match.range(at: 1), in: text) {
      let tag = String(text[name])
      outside += text[start..<whole.lowerBound] + "\n"
      let attributes = Range(match.range(at: 2), in: text).map { attributes(in: text[$0]) } ?? [:]
      if match.range(at: 3).length > 0 {
        elements.append(Element(tag: tag, attributes: attributes, content: "", isClosed: true))
        start = whole.upperBound
      } else if let close = text.range(
        of: "</\(tag)>", range: whole.upperBound..<text.endIndex
      ) {
        elements.append(Element(
          tag: tag, attributes: attributes,
          content: String(text[whole.upperBound..<close.lowerBound]), isClosed: true
        ))
        start = close.upperBound
      } else if ["DRAFT", "EDIT"].contains(tag.uppercased()) {
        // Still arriving: the rest is its text.
        elements.append(Element(
          tag: tag, attributes: attributes, content: String(text[whole.upperBound...]),
          isClosed: false
        ))
        return (elements, outside)
      } else {
        elements.append(Element(tag: tag, attributes: attributes, content: "", isClosed: false))
        start = whole.upperBound
      }
    }
    return (elements, outside + text[start...])
  }

  private static func attributes(in text: Substring) -> [String: String] {
    let text = String(text)
    var values: [String: String] = [:]
    for match in attribute?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [] {
      guard let name = Range(match.range(at: 1), in: text),
            let value = Range(match.range(at: 2), in: text) else { continue }
      values[text[name].lowercased()] = String(text[value])
    }
    return values
  }

  /// The answer without the thinking a reasoning model put in front of it. Nothing is left while
  /// that has not ended yet.
  static func withoutThinking(_ raw: String) -> String {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.range(of: "<think>", options: [.caseInsensitive, .anchored]) != nil else {
      return text
    }
    guard let end = text.range(of: "</think>", options: .caseInsensitive) else { return "" }
    return withoutThinking(String(text[end.upperBound...]))
  }

  private static func cleaned(_ text: String) -> String {
    unescaped(text).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The same for a block, whose first line keeps its indentation.
  private static func cleanedBlock(_ text: String) -> String {
    var block = unescaped(text)[...]
    while let first = block.firstIndex(where: \.isNewline),
          block[..<first].allSatisfy(\.isWhitespace) {
      block = block[block.index(after: first)...]
    }
    while block.last?.isWhitespace == true { block.removeLast() }
    return String(block)
  }

  private static func unescaped(_ text: String) -> String {
    PromptBuilder.removingCursorMarker(from: CommandPrompt.tags.unescaping(text))
  }
}

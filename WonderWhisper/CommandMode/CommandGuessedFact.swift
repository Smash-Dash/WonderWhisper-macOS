import Foundation

/// Finds a fact that the writer wrote from memory. The user asked to have it inserted, so it is
/// either looked up, with its source, or it is in something the request held. A model that is sure
/// of itself writes "330 metres" all the same, and nothing would say that nobody checked it.
struct CommandGuessedFact: Sendable {
  /// What an answer with such a fact is refused with.
  struct Guess: Error, Equatable {}

  private let isAsked: Bool
  private let base: String
  /// Every word of the request, the instructions included.
  private let given: Set<String>

  init(_ exchange: CommandExchange, messages: [CommandPrompt.Message]) {
    let cue = CommandSpokenCue(turns: exchange.spoken.map(\.transcript))
    isAsked = exchange.readAs != .content && cue.asksForLookup
    base = exchange.start ?? ""
    given = isAsked ? Set(messages.flatMap { Self.words(in: $0.text).map(\.key) }) : []
  }

  /// Throws when `answer` leaves nothing to look up although the turn asks for it, and has a
  /// number or a name that is nowhere in the request. In the second answer only a number counts:
  /// a name can be one the user said and the transcript has wrong, and must not block the turn.
  func check(_ answer: CommandAnswer, isSecond: Bool = false) throws {
    guard isAsked, answer.lookup == nil,
          CommandGap.new(in: answer.draft, since: base) == nil else { return }
    let isGuessed = Self.words(in: answer.draft).contains { word in
      switch word.kind {
      case .number: return !isGiven(word.key)
      case .name: return !isSecond && !given.contains(word.key)
      case .other: return false
      }
    }
    if isGuessed { throw Guess() }
  }

  /// `messages` once more, with the answer and what was wrong with it after them.
  static func correcting(
    _ answer: String, in messages: [CommandPrompt.Message]
  ) -> [CommandPrompt.Message] {
    messages + [
      CommandPrompt.Message(role: .assistant, text: answer),
      CommandPrompt.Message(role: .user, text: """
        That answer holds a fact you were not given. Never write one from memory, even when you \
        are sure of it. Answer the turn again in the same form, with the gap \
        [look up: what is needed] in place of the fact and the <LOOKUP> after it. Only a fact that \
        is in the draft, the turns, the <CONTEXT> or the <NOTES> may stay.
        """)
    ]
  }

  // MARK: - Words

  private struct Word {
    /// In small letters, a number without its separators.
    let key: String
    let kind: Kind
  }

  private enum Kind {
    case number
    /// A capital letter where no sentence starts.
    case name
    case other
  }

  /// Written with a capital wherever they are.
  private static let noNames: Set<String> = ["am", "pm", "ok", "mr", "mrs", "ms", "dr"]

  private static func words(in text: String) -> [Word] {
    text.replacing(#/(\d)[,.](\d{3})(?!\d)/#) { "\($0.output.1)\($0.output.2)" }
      .split(whereSeparator: \.isNewline).flatMap { line -> [Word] in
        // The number of a list item is not a fact.
        let line = line.replacing(#/^\s*(?:\d+[.)]|[-*•])\s+/#, with: "")
        var startsSentence = true
        return line.split(whereSeparator: \.isWhitespace).flatMap { piece -> [Word] in
          let isFirst = startsSentence
          startsSentence = piece.last.map { ".!?:".contains($0) } ?? false
          // Not "I'll", and "Tom's" is Tom.
          let parts = piece.split { !($0.isLetter || $0.isNumber || "'’".contains($0)) }
            .compactMap { $0.split { "'’".contains($0) }.first }
          return parts.enumerated().map { index, part in
            let key = part.lowercased()
            let isName = part.count > 1 && part.first?.isUppercase == true
              && !(isFirst && index == 0) && !noNames.contains(key)
            let isNumber = part.contains(where: \.isNumber)
            return Word(key: key, kind: isNumber ? .number : isName ? .name : .other)
          }
        }
      }
  }

  /// Whether the request has `key`, or the user said it in other words: "q three" for Q3.
  private func isGiven(_ key: String) -> Bool {
    if given.contains(key) { return true }
    let endings: Set<String> = ["am", "pm", "st", "nd", "rd", "th"]
    return key.matches(of: #/\d+|\D+/#).map { String($0.output) }.allSatisfy {
      given.contains($0) || endings.contains($0) || isSpoken($0)
    }
  }

  /// Whether the user said the number in words: "seven", "half past", "the third".
  private func isSpoken(_ digits: String) -> Bool {
    guard let number = Int(digits) else { return false }
    let clock = [15: "quarter", 30: "half", 45: "quarter"]
    if let word = clock[number], given.contains(word) { return true }
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "en_GB")
    formatter.numberStyle = .spellOut
    let words = (formatter.string(from: NSNumber(value: number)) ?? "")
      .split { !$0.isLetter }.map(String.init)
    let ordinals = ["one": "first", "two": "second", "three": "third", "five": "fifth",
                    "eight": "eighth", "nine": "ninth", "twelve": "twelfth"]
    return !words.isEmpty && words.enumerated().allSatisfy { index, word in
      guard !given.contains(word), word != "and" else { return true }
      let ordinal = ordinals[word]
        ?? (word.hasSuffix("y") ? word.dropLast() + "ieth" : word + "th")
      return index == words.count - 1 && given.contains(ordinal)
    }
  }
}

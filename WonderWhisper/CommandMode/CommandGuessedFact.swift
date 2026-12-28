import Foundation

/// Finds a fact that the writer wrote from memory. The user asked to have it inserted, so it is
/// either looked up, with its source, or it is in something the request held. A model that is sure
/// of itself writes "330 metres" all the same, and nothing would say that nobody checked it.
///
/// It is after names, addresses, postcodes, phone numbers and figures that nobody gave. It only
/// asks for a second answer, which is then taken as it is: to be wrong must not cost the user the
/// turn. How a time, a date or an amount is written is up to the writer.
struct CommandGuessedFact: Sendable {
  private let isAsked: Bool
  private let base: String
  /// Every word of the request, the user's rules included, but not our own instructions or the
  /// lines of the default rules, whose "5" is an example.
  private let given: Set<String>
  /// Whether anything but the rules has a time or a date, and the user said an amount that figures
  /// spell in another way. Then what the answer makes of them is not looked at.
  private let hasTime: Bool
  private let hasDate: Bool
  private let hasSpokenAmount: Bool

  init(_ exchange: CommandExchange, messages: [CommandPrompt.Message]) {
    let turns = exchange.spoken.map(\.transcript)
    isAsked = exchange.readAs != .content && CommandSpokenCue(turns: turns).asksForLookup
    base = exchange.start ?? ""
    let held = isAsked
      ? messages.filter { $0.role != .system }.map(\.text).joined(separator: "\n") : ""
    let rules = messages.first { $0.role == .system }?.text
      .components(separatedBy: "<USER_RULES>\n").dropFirst().last ?? ""
    let example = Set([true, false].flatMap {
      DefaultInstructions.text(americanSpelling: $0).components(separatedBy: "\n")
    })
    let own = rules.components(separatedBy: "\n").filter { !example.contains($0) }
      .joined(separator: "\n")
    given = isAsked ? Set(Self.words(in: held + "\n" + own).map(\.key)) : []
    hasTime = Self.has(Self.anyTime, in: held)
    hasDate = Self.has(Self.date, in: held)
    hasSpokenAmount = Self.has(Self.amount, in: turns.joined(separator: "\n"))
  }

  /// Throws when `answer` leaves nothing to look up although the turn asks for it, and has a
  /// number or a name that is nowhere in the request.
  func check(_ answer: CommandAnswer) throws {
    guard isAsked, CommandGap.allNew(in: answer.draft, since: base).isEmpty else { return }
    var draft = answer.draft
    if hasDate { draft = Self.without(Self.date, in: draft) }
    if hasTime { draft = Self.without(Self.time, in: draft) }
    let isGuessed = Self.words(in: draft).contains { word in
      switch word.kind {
      case .number: return !isGiven(word.key) && !(hasSpokenAmount && Self.canBeAmount(word.key))
      case .name: return !given.contains(word.key)
      case .other: return false
      }
    }
    if isGuessed || hasGuessedPhoneNumber(draft) || hasGuessedAddress(draft) { throw Self.guess }
  }

  private static let guess = CommandAnswerSlip(name: "guessedFact", correction: """
    That answer holds a fact you were not given. Never write one from memory, even when you are \
    sure of it. Answer the turn again in the same form, with the gap [look up: what is needed] in \
    place of the fact, in the words of the turn. Only a fact that is in the draft, the turns, the \
    <CONTEXT> or the <NOTES> may stay.
    """)

  // MARK: - Words

  private struct Word {
    /// In small letters; a whole number by its value, "09", "9th" and "1,000" as 9, 9 and 1000.
    let key: String
    let kind: Kind
  }

  private enum Kind {
    case number
    /// A capital letter where no sentence starts, and a small one: not "PM" or "USD".
    case name
    case other
  }

  /// Written with a capital wherever they are.
  private static let noNames: Set<String> = ["mr", "mrs", "ms", "dr"]

  private static func words(in text: String) -> [Word] {
    text.replacingOccurrences(of: thousands, with: "", options: .regularExpression)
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
            let isName = part.first?.isUppercase == true
              && part.contains(where: \.isLowercase)
              && !(isFirst && index == 0) && !noNames.contains(key)
            let isNumber = part.contains(where: \.isNumber)
            let value = Int(key.replacing(#/(?:am|pm|st|nd|rd|th)$/#, with: ""))
            return Word(
              key: value.map { String($0) } ?? key,
              kind: isNumber ? .number : isName ? .name : .other
            )
          }
        }
      }
  }

  /// Whether the request has `key`, or in words: "q three" for Q3, "the third" for 3rd.
  private func isGiven(_ key: String) -> Bool {
    given.contains(key) || key.matches(of: #/\d+|\D+/#).allSatisfy { part in
      guard let value = Int(part.output) else { return given.contains(String(part.output)) }
      return given.contains(String(value)) || isInWords(value)
    }
  }

  /// Whether every word of `number` is there: "forty", "five" and "thousand" for 45000.
  private func isInWords(_ number: Int) -> Bool {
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

  // MARK: - Amounts, times and dates

  /// Whether a number can be how an amount said in words is written. A postcode cannot: it has a
  /// letter before a digit ("WC1B"), or more figures that count than anyone says ("239695").
  private static func canBeAmount(_ key: String) -> Bool {
    let digits = key.prefix(while: \.isNumber)
    return !digits.isEmpty && !key.dropFirst(digits.count).contains(where: \.isNumber)
      && String(digits).replacing(#/0+$/#, with: "").count < 5
  }

  /// Seven digits or more in groups, one of which nobody gave: "22 33 44 55".
  private func hasGuessedPhoneNumber(_ draft: String) -> Bool {
    draft.matches(of: #/\d+(?:[ \-]\(?\d+\)?){2,}/#).contains { match in
      let groups = match.output.split { !$0.isNumber }.map(String.init)
      return groups.joined().count > 6
        && !isGiven(groups.joined()) && !groups.allSatisfy(isGiven)
    }
  }

  /// A number nobody gave before a name: "767 Fifth Avenue", also when the street was said.
  private func hasGuessedAddress(_ draft: String) -> Bool {
    draft.matches(of: #/\b(\d+) \p{Lu}\p{Ll}/#).contains { !isGiven(String($0.output.1)) }
  }

  private static func has(_ pattern: String, in text: String) -> Bool {
    text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
  }

  private static func without(_ pattern: String, in text: String) -> String {
    text.replacingOccurrences(
      of: pattern, with: "then", options: [.regularExpression, .caseInsensitive]
    )
  }

  /// What is between the thousands: "1,000,000", "1.000.000", "1 000 000".
  private static let thousands = #"(?<=\d)(?<!\d{4})[,.'’ \u00A0\u202F](?=\d{3}(?!\d))"#

  /// "7:30", "7 pm" and "7.30 pm", but not "7.30", which can be a price.
  private static let time =
    #"\b\d{1,2}(?::\d{2}(?!\d)(?:\s?[ap]\.?m\b)?|(?:\.\d{2})?\s?[ap]\.?m\b)"#
  private static let hour =
    "(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)"
  private static let anyTime = time + #"|\bo.?clock\b|\b(?:noon|midday|midnight)\b|\b"# + hour
    + #" (?:thirty|[ap]\.?m)\b|\b(?:at|past|to|by) "# + hour + #"\b"#

  /// "May" is one only beside a day or a year.
  private static let month = #"\b(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|june?|"#
    + #"(?<=\d(?:st|nd|rd|th|\.)? |(?:st|nd|rd|th|\d) of )may|may(?= \d)|"#
    + #"july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b\.?"#
  private static let date = #"\b\d{4}([-/.])\d{1,2}\1\d{1,2}\b|\b\d{1,2}([-/.])\d{1,2}\2\d{2,4}\b"#
    + #"|(?:\b\d{1,2}(?:st|nd|rd|th|\.)?(?: of)? )?"# + month
    + #"(?: \d{1,2}(?:st|nd|rd|th)?\b(?!:))?(?:,? \d{4}\b)?"#
  /// The words that figures do not repeat: "a hundred" is 100, "half past" is 30.
  private static let amount =
    #"\b(?:hundred|thousand|[mb]illion|dozen|half|quarter)s?\b"#
}

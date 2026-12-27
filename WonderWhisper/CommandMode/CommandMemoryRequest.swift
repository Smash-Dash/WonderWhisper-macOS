import Foundation

/// What a turn asks to be remembered: "always ...", "never ...", "remember ...", "from now on ...".
/// Only the user's own words are ever saved. The answer to the same turn says how it was read:
/// words to write up are never saved, whatever they say. English only, like every spoken cue.
struct CommandMemoryRequest: Equatable, Sendable {
  /// One such instruction.
  struct Instruction: Equatable, Sendable {
    /// What was said right before it about where it holds: "in Slack", "when I write to Anna".
    let condition: String
    /// The instruction itself, with a capital letter.
    let words: String

    /// Everything that was said, for finding the app it names. The capital letter is not from the
    /// user, and must not look like a name.
    var said: String {
      condition.isEmpty
        ? words : "\(condition), " + words.prefix(1).lowercased() + words.dropFirst()
    }

    /// As it is saved. A condition that is the app is left to the scope of the memory.
    func statement(for place: CommandMemoryPlace) -> String {
      if condition.isEmpty { return words }
      if case .app = place, CommandMemoryPlace.isOnlyAnApp(condition) { return words }
      return condition.prefix(1).uppercased() + condition.dropFirst() + ", "
        + words.prefix(1).lowercased() + words.dropFirst()
    }
  }

  let instructions: [Instruction]

  /// `marked`: what the writer says of the turn is a request like this. It only narrows down what
  /// was found in the turn, and decides where the turn was also words to write up.
  init?(turns: [String], reading: CommandReading?, marked: [String]) {
    guard reading == .instruction || reading == .mixed else { return nil }
    let marked = marked.map(CommandSpokenCue.plain).filter { $0.count > 2 }
    instructions = turns.flatMap(Self.clauses).compactMap { condition, clause -> Instruction? in
      guard let words = Self.kept(clause, after: condition, marked: marked)
              ?? (reading == .instruction ? clause : nil),
            !Self.isAboutThisDraft("\(condition) \(words)") else { return nil }
      return Self.statement(words).map { Instruction(condition: condition, words: $0) }
    }
    guard !instructions.isEmpty else { return nil }
  }

  /// What is saved, as one memory.
  func statement(for place: CommandMemoryPlace) -> String {
    instructions.map { $0.statement(for: place) }.joined(separator: ". ")
  }

  // MARK: - Finding them

  private static let cueWords =
    #"(?:always|never(?!\s+mind)|remember|from now on|from now onwards)\b"#
  private static let joiningWords = "(?:and|but|also|so|then|please|ok|okay|yes|no|well)"
  private static let conditionWords = "(?:in|inside|within|on|for|with|when|whenever|if)"

  private static let cue = try? NSRegularExpression(
    pattern: #"(?:^|[,;:–—]\s*|\b"# + joiningWords + #",?\s+|^"# + conditionWords
      + #"\s+(?:[^\s,;:]+\s+){1,5}?)("# + cueWords + ".*)$",
    options: .caseInsensitive
  )
  private static let condition = try? NSRegularExpression(
    pattern: #"(?:^|[,;:–—]\s*|\b"# + joiningWords + #",?\s+)("# + conditionWords
      // "in Slack, Mail and Notes": names after a comma still say where.
      + #"\s+[^,;:–—]+?(?:,\s*(?:(?:and|or)\s+)?(?-i:\p{Ll}?\p{Lu}|\d)[^,;:–—]*?)*)(?:[\s,;:–—]|\b"# + joiningWords + #"\b)*$"#,
    options: .caseInsensitive
  )

  /// The parts of `turn` from such a word to the end of their sentence, each with its condition.
  private static func clauses(_ turn: String) -> [(condition: String, clause: String)] {
    turn.components(separatedBy: CharacterSet(charactersIn: ".!?\n")).compactMap { part in
      let sentence = part.trimmingCharacters(in: .whitespaces)
      guard let range = group(cue, in: sentence) else { return nil }
      let before = String(sentence[..<range.lowerBound])
      let condition = group(condition, in: before).map { String(before[$0]) } ?? ""
      return (condition, String(sentence[range]))
    }
  }

  private static func group(
    _ expression: NSRegularExpression?, in text: String
  ) -> Range<String.Index>? {
    expression?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
      .flatMap { Range($0.range(at: 1), in: text) }
  }

  /// `clause` as far as the writer marked it, with or without the condition; nil when it did not.
  private static func kept(
    _ clause: String, after condition: String, marked: [String]
  ) -> String? {
    let words = CommandSpokenCue.plain(clause)
    let lead = CommandSpokenCue.plain(condition)
    for mark in marked {
      if words.hasPrefix(mark) || mark.hasPrefix(words) { return cut(clause, to: count(mark)) }
      let whole = String(lead.dropLast()) + words
      if whole.hasPrefix(mark) || mark.hasPrefix(whole), count(mark) > count(lead) {
        return cut(clause, to: count(mark) - count(lead))
      }
    }
    return nil
  }

  private static func count(_ plain: String) -> Int { plain.split(separator: " ").count }

  /// The first `count` words of `clause`.
  private static func cut(_ clause: String, to count: Int) -> String {
    var kept: [Substring] = []
    var words = 0
    for word in clause.split(separator: " ") where words < count {
      kept.append(word)
      words += Self.count(CommandSpokenCue.plain(String(word)))
    }
    return kept.joined(separator: " ")
  }

  /// "Never use emojis in this message" is over with the message.
  private static func isAboutThisDraft(_ words: String) -> Bool {
    CommandSpokenCue.plain(words).range(
      of: " (?:in|for|with) (?:this|that) (?:message|e ?mail|mail|text|draft|one|note|reply|"
        + "answer|letter|post|paragraph|sentence|line|list|case) ",
      options: .regularExpression
    ) != nil
  }

  /// The clause as it is saved: without "remember to", with a capital letter.
  private static func statement(_ clause: String) -> String? {
    let opening = #"^(?:(?:from now onwards|from now on|remember)[,:]?\s+(?:that\s+|to\s+)?)+"#
    let text = clause
      .replacingOccurrences(of: opening, with: "", options: [.regularExpression, .caseInsensitive])
      .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ",;:")))
    let words = CommandSpokenCue.plain(text).split(separator: " ")
      .filter { $0 != "always" && $0 != "never" }
    guard words.count >= 2, let first = text.first else { return nil }
    return first.uppercased() + text.dropFirst()
  }
}

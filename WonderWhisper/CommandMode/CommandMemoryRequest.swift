import Foundation

/// What a turn asks to be remembered: "always ...", "never ...", "remember ...", "from now on ...".
/// Only the user's own words are ever saved. The answer to the same turn says how it was read:
/// words to write up are never saved, whatever they say. English only, like every spoken cue.
struct CommandMemoryRequest: Equatable, Sendable {
  let statement: String
  /// The words name the app the draft is for.
  let isForApp: Bool

  /// `marked`: what the writer says of the turn is a request like this. It only narrows down what
  /// was found in the turn, and decides where the turn was also words to write up.
  init?(
    turns: [String], reading: CommandReading?, marked: [String], appName: String?
  ) {
    guard reading == .instruction || reading == .mixed else { return nil }
    let marked = marked.map(CommandSpokenCue.plain).filter { $0.count > 2 }
    let found = turns.flatMap(Self.clauses).compactMap { clause -> String? in
      let words = CommandSpokenCue.plain(clause)
      if let mark = marked.first(where: { words.hasPrefix($0) || $0.hasPrefix(words) }) {
        return Self.cut(clause, to: mark)
      }
      return reading == .instruction ? clause : nil
    }
    let statements = found.compactMap(Self.statement)
    guard !statements.isEmpty else { return nil }
    statement = statements.joined(separator: ". ")
    isForApp = Self.names(appName, in: CommandSpokenCue.plain(found.joined(separator: " ")))
  }

  private static let cue = [
    #"(?:^|[,;:–—]\s*|\b(?:and|but|also|so|then|please|ok|okay|yes|no|well)[,]?\s+)"#,
    #"((?:always|never(?!\s+mind)|remember|from now on|from now onwards)\b.*)$"#
  ].joined()

  /// The parts of `turn` from such a word to the end of their sentence.
  private static func clauses(_ turn: String) -> [String] {
    guard let cue = try? NSRegularExpression(pattern: cue, options: .caseInsensitive) else {
      return []
    }
    return turn.components(separatedBy: CharacterSet(charactersIn: ".!?\n")).compactMap { part in
      let sentence = part.trimmingCharacters(in: .whitespaces)
      guard let match = cue.firstMatch(
        in: sentence, range: NSRange(sentence.startIndex..., in: sentence)
      ), let range = Range(match.range(at: 1), in: sentence) else { return nil }
      return String(sentence[range])
    }
  }

  /// `clause` up to the last word of `mark`, which it starts with.
  private static func cut(_ clause: String, to mark: String) -> String {
    let count = mark.split(separator: " ").count
    var kept: [Substring] = []
    var words = 0
    for word in clause.split(separator: " ") where words < count {
      kept.append(word)
      words += CommandSpokenCue.plain(String(word)).split(separator: " ").count
    }
    return kept.joined(separator: " ")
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

  private static func names(_ app: String?, in words: String) -> Bool {
    let app = CommandSpokenCue.plain(app ?? "").trimmingCharacters(in: .whitespaces)
    let names = ["this app"] + (app.isEmpty ? [] : [NSRegularExpression.escapedPattern(for: app)])
    return words.range(
      of: " (?:in|for|on|with) (?:\(names.joined(separator: "|"))) ", options: .regularExpression
    ) != nil
  }
}

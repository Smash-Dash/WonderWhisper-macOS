import Foundation

/// Whether two statements ask for the same. The store counts a preference only when it comes out
/// in the same words, and a model does not always say it in the same words.
enum CommandMemorySameness {
  /// The preference as `app` already has it, seen or in use; otherwise as it is.
  static func known(
    _ preference: CommandMemory.Preference, in memory: CommandMemory, app: String
  ) -> CommandMemory.Preference {
    memory.records.filter { $0.scope.includes(.app(app)) }.map(\.preference).first {
      $0.sameTopic(as: preference) && isSame(
        $0.statement, preference.statement, topic: CommandMemoryTopic(rawValue: preference.topic)
      )
    } ?? preference
  }

  /// The same names, numbers and negation, and at least half of the other words that matter. For
  /// a form of dates, times or numbers every mark matters, and the order.
  static func isSame(
    _ one: String, _ other: String, topic: CommandMemoryTopic? = nil
  ) -> Bool {
    if let value = CommandFixedPreference(one), let second = CommandFixedPreference(other) {
      return value == second
    }
    if let topic = topic ?? CommandMemoryTopic.find(in: one),
       [.dates, .times, .numbers].contains(topic) {
      return normalised(one) == normalised(other)
    }
    let first = parts(of: one), second = parts(of: other)
    guard first.exact == second.exact, first.isNegative == second.isNegative else { return false }
    let all = first.words.union(second.words)
    return all.isEmpty || first.words.intersection(second.words).count * 2 >= all.count
  }

  private static func normalised(_ statement: String) -> String {
    let words = statement.lowercased().filter { !"“”\"".contains($0) }.split(separator: " ")
    return words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "."))
  }

  private static let negations: Set<String> = [
    "not", "dont", "never", "no", "without", "avoid", "leave", "remove", "omit", "skip", "drop"
  ]
  private static let fillers: Set<String> = [
    "a", "an", "the", "it", "to", "with", "and", "of", "in", "for", "as", "at", "be", "is", "always",
    "use", "write", "keep", "make", "out", "your", "my", "i", "prefer", "please", "all"
  ]

  private static func parts(
    of statement: String
  ) -> (exact: Set<String>, isNegative: Bool, words: Set<String>) {
    let quoted = statement.matches(of: #/[“"]([^”"]+)[”"]/#).map { String($0.output.1) }
    let names = quoted.flatMap { CommandSpokenCue.plain($0).split(separator: " ").map(String.init) }
    let words = CommandSpokenCue.plain(statement).split(separator: " ").map(String.init)
    let numbers = words.filter { $0.contains(where: \.isNumber) }
    // "Keep it short" and "Keep sentences short" are two things.
    let sentences = words.filter { $0 == "sentence" || $0 == "sentences" }.map { _ in "sentences" }
    let exact = Set(names + numbers + sentences)
    return (
      exact, words.contains(where: negations.contains),
      Set(words.filter { $0 != "sentence" && !negations.union(fillers).union(exact).contains($0) }
        .map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 })
    )
  }
}

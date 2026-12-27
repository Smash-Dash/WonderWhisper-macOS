import Foundation

/// The preferences with only a few possible values. However a model words one of them, it is kept
/// in the same words, so that the store sees the same correction again. Only a statement that says
/// this and nothing more is one of them: "Don’t use emojis in subject lines" stays as it is.
struct CommandFixedPreference: Equatable, Sendable {
  let topic: CommandMemoryTopic
  let statement: String

  init?(_ text: String) {
    // "Figures, not words": the second half may only say what the first one rules out.
    let plain = CommandSpokenCue.plain(text)
      .replacingOccurrences(of: " do not ", with: " dont ")
      .replacingOccurrences(of: " leave out ", with: " omit ")
    let words = plain.components(separatedBy: " instead of ")
      .flatMap { $0.components(separatedBy: " rather than ") }
      .flatMap { $0.components(separatedBy: " and not ") }
      .flatMap { $0.components(separatedBy: " not ") }
      .map { $0.split(separator: " ").map(String.init).filter { !Self.fillers.contains($0) } }
    guard let wanted = words.first, !wanted.isEmpty, words.count <= 2 else { return nil }
    let ruledOut = Set(words.dropFirst().joined())
    let found = Self.rules.compactMap { rule -> CommandFixedPreference? in
      guard ruledOut.isSubset(of: rule.words), let statement = rule.statement(for: wanted) else {
        return nil
      }
      return CommandFixedPreference(topic: rule.topic, statement: statement)
    }
    guard found.count == 1 else { return nil }
    self = found[0]
  }

  private init(topic: CommandMemoryTopic, statement: String) {
    self.topic = topic
    self.statement = statement
  }

  // MARK: - The values

  /// Every value of the list. Tests hold the learning prompt to the same words.
  static let all: [CommandFixedPreference] = rules.flatMap { rule in
    rule.values.map { CommandFixedPreference(topic: rule.topic, statement: $0.statement) }
  }

  private struct Value {
    let statement: String
    /// One of these has to be there.
    let marks: Set<String>
    /// Whether it asks to leave something out; nil when that makes no sense for it.
    var isNegative = false
    /// Words that ask to use the thing itself, such as "add". Not needed where the marks say it.
    var needsVerb = false
    /// What else has to hold for its words.
    var isMeant: @Sendable (Set<String>) -> Bool = { _ in true }
  }

  private struct Rule {
    let topic: CommandMemoryTopic
    /// What it is about; one of these has to be there, unless the marks say it already.
    var subject: Set<String> = []
    /// Other words that change nothing.
    var others: Set<String> = []
    let values: [Value]

    var words: Set<String> { values.reduce(subject.union(others)) { $0.union($1.marks) } }

    func statement(for wanted: [String]) -> String? {
      let given = Set(wanted)
      let rest = given.subtracting(words)
      guard rest.isSubset(of: verbs.union(negations)),
            subject.isEmpty || !given.isDisjoint(with: subject) else { return nil }
      let negative = wanted.filter(negations.contains).count
      guard negative <= 1 else { return nil }
      let fitting = values.filter { value in
        !given.isDisjoint(with: value.marks) && value.isNegative == (negative == 1)
          && (!value.needsVerb || !given.isDisjoint(with: verbs)) && value.isMeant(given)
      }
      return fitting.count == 1 ? fitting[0].statement : nil
    }
  }

  private static func onOff(
    _ topic: CommandMemoryTopic, _ name: String, _ marks: Set<String>, others: Set<String> = []
  ) -> Rule {
    Rule(topic: topic, others: others, values: [
      Value(statement: "Use \(name)", marks: marks, needsVerb: true),
      Value(statement: "Don’t use \(name)", marks: marks, isNegative: true)
    ])
  }

  private static let rules: [Rule] = [
    Rule(topic: .spelling, subject: ["spelling", "spellings", "english"], values: [
      Value(statement: "Use British spelling", marks: ["british", "uk"]),
      Value(statement: "Use American spelling", marks: ["american", "us"])
    ]),
    onOff(.emoji, "emojis", ["emoji", "emojis"]),
    Rule(topic: .times, others: ["hour", "hours", "clock", "time", "times", "format", "and"], values: [
      Value(statement: "Use 12-hour times", marks: ["12", "12h", "am", "pm"]),
      Value(statement: "Use 24-hour times", marks: ["24", "24h"])
    ]),
    Rule(topic: .numbers, subject: ["number", "numbers", "digits", "numerals"],
         others: ["out", "full"], values: [
      Value(statement: "Write numbers as figures", marks: ["figures", "digits", "numerals"]),
      Value(statement: "Write numbers as words", marks: ["words", "spell", "out", "full"])
    ]),
    onOff(.exclamationMarks, "exclamation marks", ["exclamation"],
          others: ["mark", "marks", "point", "points"]),
    onOff(.fullStops, "full stops", ["stop", "stops", "period", "periods"], others: ["full"]),
    // Without "full": contractions in full are none.
    onOff(.contractions, "contractions", ["contraction", "contractions", "contracted"],
          others: ["form", "forms"]),
    Rule(topic: .dashes, subject: ["dash", "dashes"], others: ["em", "en", "or"], values: [
      Value(statement: "Don’t use em dashes", marks: ["em"], isNegative: true,
            isMeant: { !$0.contains("en") }),
      Value(statement: "Don’t use dashes", marks: ["dash", "dashes"], isNegative: true,
            isMeant: { $0.contains("em") == $0.contains("en") })
    ]),
    Rule(topic: .lists, others: ["list", "lists", "point", "points", "format"], values: [
      Value(statement: "Use bullet points for lists", marks: ["bullet", "bullets", "bulleted"]),
      Value(statement: "Use numbered lists", marks: ["numbered"])
    ]),
    Rule(topic: .length, others: ["words", "long"], values: [
      Value(statement: "Keep it short", marks: [
        "short", "shorter", "brief", "briefer", "concise", "fewer", "less"
      ], isMeant: { !$0.contains("words") || $0.contains("fewer") || $0.contains("less") })
    ])
  ]

  private static let verbs: Set<String> = [
    "use", "using", "write", "add", "include", "insert", "put", "keep", "make", "be", "spell",
    "format", "show"
  ]
  private static let negations: Set<String> = [
    "dont", "never", "no", "without", "avoid", "remove", "omit", "skip", "drop"
  ]
  private static let fillers: Set<String> = [
    "always", "please", "the", "a", "an", "any", "all", "in", "for", "of", "as", "with", "to", "it",
    "its", "them", "text", "texts", "message", "messages", "draft", "drafts", "writing", "more",
    "very", "style"
  ]
}

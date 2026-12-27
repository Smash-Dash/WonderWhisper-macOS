import Foundation

/// What a preference is about. The store replaces a memory with a newer one on the same topic, so
/// the topic has to come out the same each time. It is found in the words of the preference, never
/// taken from a model as it is: a name from anywhere else could replace the wrong memory.
enum CommandMemoryTopic: String, CaseIterable, Sendable {
  case spelling
  case signOff = "sign-off"
  case greeting
  case subject = "subject line"
  case emoji
  case lists
  case dates
  case times
  case numbers
  case exclamationMarks = "exclamation marks"
  case fullStops = "full stops"
  case contractions
  case dashes
  case length
  case tone
  case language

  var kind: CommandMemory.Kind {
    switch self {
    case .spelling: return .spelling
    case .lists, .dates, .times, .numbers, .length: return .format
    case .subject: return .appHabit
    case .signOff, .greeting, .emoji, .exclamationMarks, .fullStops, .contractions, .dashes, .tone,
         .language: return .style
    }
  }

  /// The words that name the topic, in the form of `CommandSpokenCue.plain`.
  private var words: String {
    switch self {
    case .spelling: return "spell(?:ing|ings)?"
    case .signOff:
      return "sign(?:ing|ed)? (?:it |them |messages |emails )?off|signoff|sign offs?|closing line|"
        + "regards"
    case .greeting: return "greet(?:ing|ings)?|salutation"
    case .subject: return "subject(?: line)?"
    case .emoji: return "emojis?|smileys?"
    case .lists: return "bullets?|bullet points?|bulleted|numbered lists?|lists?"
    case .dates: return "dates?"
    case .times: return "24 hour|12 hour|times"
    case .numbers: return "numbers?|digits?|numerals?"
    case .exclamationMarks: return "exclamation (?:marks?|points?)"
    case .fullStops: return "full stops?"
    case .contractions: return "contractions?"
    case .dashes: return "(?:em |en )?dash(?:es)?"
    case .length: return "short|shorter|brief|briefer|concise|long|longer|length|sentences"
    case .tone:
      return "tone|formal|informal|formally|casual|casually|friendly|friendlier|polite|warm|warmer|direct"
    case .language: return "(?:in|into) (?:english|german|french|spanish|italian|dutch|portuguese)"
    }
  }

  /// In the order they are looked for. "End with" and "start with" come after the marks and forms:
  /// "never end with a full stop" is no sign-off, and must not replace one.
  private static let patterns: [(topic: CommandMemoryTopic, words: String)] = {
    let what = "(?:it |messages |emails |every email )?with"
    var patterns = allCases.map { (topic: $0, words: $0.words) }
    let end = patterns.firstIndex { $0.topic == .length } ?? patterns.endIndex
    patterns.insert(contentsOf: [
      (.signOff, "end \(what)"), (.greeting, "(?:start|open|begin) \(what)")
    ], at: end)
    return patterns
  }()

  static func find(in statement: String) -> CommandMemoryTopic? {
    let words = CommandSpokenCue.plain(statement)
    return patterns.first {
      words.range(of: " (?:\($0.words)) ", options: .regularExpression) != nil
    }?.topic
  }

  /// The preference `statement` stands for. Without a topic of the list it is about its own text,
  /// so it replaces only itself. `suggested` counts only when it names one of the list.
  static func preference(
    _ statement: String, suggested: String? = nil
  ) -> CommandMemory.Preference {
    let suggested = suggested.flatMap { CommandMemoryTopic(rawValue: $0.lowercased()) }
    // "Spell out numbers" is about numbers.
    let fixed = CommandFixedPreference(statement)?.topic
    guard let topic = fixed ?? find(in: statement) ?? suggested else {
      return .init(.style, topic: CommandMemoryCopy.ownTopic(for: statement), statement: statement)
    }
    return .init(topic.kind, topic: topic.rawValue, statement: statement)
  }

  /// The same for what the learning step found: a value of the list in its fixed words. What the
  /// user said themselves is always kept in their words.
  static func learnt(
    _ statement: String, suggested: String? = nil
  ) -> CommandMemory.Preference {
    preference(CommandFixedPreference(statement)?.statement ?? statement, suggested: suggested)
  }
}

import Foundation
import Testing
@testable import WonderWhisper

/// The same preference in other words comes out in the same words, and nothing else does.
struct CommandFixedPreferenceTests {
  @Test(arguments: [
    ("Use British spelling", ["Use British English spelling", "Always use UK spelling",
                              "Write in British English", "Use British spelling, not American"]),
    ("Use American spelling", ["Use US spelling", "Use American English"]),
    ("Use emojis", ["Add emojis", "Always include emoji in messages"]),
    ("Don’t use emojis", ["Don't use emoji", "Never use emojis", "Avoid emojis",
                          "Do not add any emojis", "Leave out the emojis", "Write without emojis", "No emojis"]),
    ("Use 24-hour times", ["Use the 24-hour clock", "Write times in 24-hour format",
                           "Use 24-hour times instead of 12-hour"]),
    ("Use 12-hour times", ["Use the 12 hour clock", "Write times with am and pm"]),
    ("Write numbers as figures", ["Use digits for numbers", "Use numerals", "Write numbers as digits",
                                  "Write numbers as figures, not words"]),
    ("Write numbers as words", ["Spell out numbers", "Write out numbers", "Write numbers in full",
                                "Use words for numbers"]),
    ("Use contractions", ["Always use contractions", "Use contracted forms"]),
    ("Don’t use contractions", ["Avoid contractions", "Do not use contractions"]),
    ("Don’t use em dashes", ["Avoid em dashes", "Never use the em dash"]),
    ("Don’t use dashes", ["No dashes", "Never use em or en dashes"]),
    ("Use exclamation marks", ["Add exclamation points"]),
    ("Don’t use exclamation marks", ["Avoid exclamation marks", "Never use an exclamation mark"]),
    ("Use full stops", ["Always use a full stop", "Use periods"]),
    ("Don’t use full stops", ["Leave out full stops", "Don’t use periods"]),
    ("Use bullet points for lists", ["Use bullet points", "Write lists as bullet points",
                                     "Use bulleted lists"]),
    ("Use numbered lists", ["Write lists as numbered lists"]),
    ("Keep it short", ["Be concise", "Keep messages short", "Use fewer words", "Make it shorter",
                       "Be brief", "Write shorter messages"])
  ])
  func otherWordsForOneValueAreTheSame(_ statement: String, _ others: [String]) {
    for words in others + [statement] {
      #expect(CommandFixedPreference(words)?.statement == statement, "\(words)")
    }
  }

  /// More than the value, less than it, or the opposite of something that has no opposite here.
  @Test(arguments: [
    "Don’t use emojis in subject lines", "Use fewer emojis", "Use one emoji", "Emojis",
    "Don’t forget emojis", "Never leave out emojis", "Use emojis but not exclamation marks",
    "Don’t use American spelling", "Don’t end with a full stop", "Use full stops only in emails",
    "Don’t use en dashes", "Use em dashes", "Use dashes for lists", "Keep sentences short",
    "Use short words", "Don’t keep it short", "Keep it to 3 sentences", "Sign off with “Thanks”",
    "Write numbers under ten as words", "Don’t use bullet points", "Use a friendly tone",
    "Don’t write in British English", "Use British and American spelling", "",
    "Don’t write without full stops", "Use emojis, not exclamation marks"
  ])
  func anythingElseStaysAsItIs(_ statement: String) {
    #expect(CommandFixedPreference(statement) == nil)
    #expect(CommandMemoryTopic.learnt(statement).statement == statement)
  }

  /// Words that turn a value round. What comes out must not be the value itself.
  @Test func aReversalIsNeverTheValue() {
    let things = [
      "emojis", "exclamation marks", "full stops", "contractions", "dashes", "em dashes",
      "bullet points", "numbered lists", "British spelling", "American spelling", "12-hour times",
      "24-hour times", "figures for numbers"
    ]
    for thing in things {
      let plain = CommandFixedPreference("Use \(thing)")
      let without = CommandFixedPreference("Don’t use \(thing)")
      for words in [
        "Write \(thing) in full", "Spell \(thing) in full", "Write \(thing) in full form",
        "Write \(thing) in their full form", "Write \(thing) spelt out", "Spell out \(thing)",
        "Spell \(thing) out", "Write \(thing) out", "Write without \(thing)",
        "Use full forms instead of \(thing)", "Use words instead of \(thing)",
        "Use nothing instead of \(thing)"
      ] where !words.hasSuffix("full stops in full") {
        let found = CommandFixedPreference(words)
        #expect(found == nil || found != plain, "\(words)")
      }
      for words in [
        "Don’t write without \(thing)", "Never leave out \(thing)", "Don’t avoid \(thing)",
        "Use \(thing) instead of words"
      ] {
        let found = CommandFixedPreference(words)
        #expect(found == nil || found != without, "\(words)")
      }
    }
  }

  /// A memory replaces the one on its topic: "never end with a full stop" is no sign-off.
  @Test(arguments: [
    ("Never end messages with a full stop", "full stops"),
    ("Never end with an exclamation mark", "exclamation marks"),
    ("Never start messages with an emoji", "emoji"),
    ("Always start with a numbered list", "lists"),
    ("Always end with Sam", "sign-off"), ("Always end messages with a short thank you", "sign-off"),
    ("Always sign off with an emoji", "sign-off"),
    ("Always start messages with Hi", "greeting"), ("Always open with a friendly hello", "greeting")
  ])
  func theTopicIsWhatTheMarkIsAbout(_ statement: String, _ topic: String) {
    #expect(CommandMemoryTopic.preference(statement).topic == topic)
    #expect(CommandMemoryTopic.learnt(statement, suggested: topic).topic == topic)
  }

  /// The prompt, the values and the topics are one list.
  @Test func thePromptAsksForTheSameWords() throws {
    var choices: [String: [String]] = [:]
    for line in CommandLearningPrompt.rules.split(separator: "\n") {
      let parts = line.components(separatedBy: ": ")
      guard parts.count == 2, CommandMemoryTopic(rawValue: parts[0]) != nil else { continue }
      choices[parts[0]] = parts[1].components(separatedBy: " | ")
    }
    #expect(Set(choices.keys) == Set(CommandMemoryTopic.allCases.map(\.rawValue)))
    for value in CommandFixedPreference.all {
      #expect(choices[value.topic.rawValue]?.contains(value.statement) == true, "\(value)")
    }
    // Each comes out with the topic it is listed under, whatever the model says of it.
    for (topic, statements) in choices {
      for statement in statements {
        let filled = statement.replacingOccurrences(of: "[words]", with: "Many thanks")
          .replacingOccurrences(of: "[example]", with: "14 December 2026")
          .replacingOccurrences(of: "[number]", with: "3")
          .replacingOccurrences(of: "[language]", with: "German")
        let learnt = CommandMemoryTopic.learnt(filled)
        #expect(learnt.topic == topic && learnt.statement == filled, "\(filled)")
      }
    }
  }

  /// No two of the listed instructions may count as one, or as evidence for each other.
  @Test func theListedInstructionsStayApart() {
    let statements = [
      "Keep it short", "Keep sentences short", "Keep it to 3 sentences", "Keep it to 5 sentences",
      "Use a formal tone", "Use an informal tone", "Use a friendly tone", "Use a direct tone",
      "Start with “Hi”", "Start with “Hi” and the first name", "Leave out the greeting",
      "Include a subject line", "Leave out the subject line", "Write in German", "Write in French"
    ] + Set(CommandFixedPreference.all.map(\.statement))
    for one in statements {
      for other in statements {
        #expect(CommandMemorySameness.isSame(one, other) == (one == other), "\(one) / \(other)")
      }
    }
    #expect(CommandMemorySameness.isSame("Never use emojis in Slack", "Don’t use emojis"))
  }

  /// What the user said is theirs. Only its topic comes from the list.
  @Test func saidWordsAreNotChanged() {
    let said = CommandMemoryTopic.preference("Never use any emojis")
    #expect(said.statement == "Never use any emojis" && said.topic == "emoji")
    #expect(CommandMemoryTopic.preference("Spell out numbers").topic == "numbers")
  }
}

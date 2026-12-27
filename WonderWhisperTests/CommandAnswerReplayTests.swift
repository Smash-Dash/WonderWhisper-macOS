import Foundation
import Testing
@testable import WonderWhisper

/// Whole turns with the exact answers a hands-on check sent, cut where it paused ("§"), and what
/// may be on screen after every character of them.
struct CommandAnswerReplayTests {
  struct Turn: Sendable, CustomTestStringConvertible {
    let name: String
    let base: String
    let words: String
    let answers: [String]
    let expected: String
    let later: [String]
    let locks: [String]
    var testDescription: String { name }

    init(
      _ name: String, _ base: String, _ words: String, _ answers: [String], _ expected: String,
      later: [String] = [], locks: [String] = []
    ) {
      self.name = name
      self.base = base
      self.words = words
      self.answers = answers
      self.expected = expected
      self.later = later
      self.locks = locks
    }
  }

  static let turns: [Turn] = [
    .init("overlap", "Oak\nRain\nRiver", "Only change the second line to Wind, leave the rest alone", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2\">bad</EDIT><EDIT block=\"b2\">duplicate</EDIT>",
      "<SCOPE draft=\"1\">b1-b3</SCOPE><DRAFT>Elm\nWi§nd\nSea</DRAFT>"
    ], "Oak\nWind\nRiver"),
    .init("subset", "Oak\nRain\nRiver", "Only change the second line to Wind, leave the rest alone", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2\">bad</EDIT><EDIT block=\"b2\">duplicate</EDIT>",
      "<SCOPE draft=\"1\">b1-b2</SCOPE><DRAFT>Elm\nWind\nRiver</DRAFT>"
    ], "Oak\nWind\nRiver"),
    .init("several", "Oak\nRain\nRiver\nFrost\nHill", "Change lines two and four to Wind and Ice, leave the rest alone.", [
      "<SCOPE draft=\"1\">b2,b4</SCOPE><EDIT block=\"b2\">Wind</EDIT><EDIT block=\"b2\">Fog</EDIT><EDIT block=\"b4\">Ice</EDIT>",
      "<SCOPE draft=\"1\">b1-b5</SCOPE><DRAFT>Elm\nWind\nSea\nIce\nDune</DRAFT>"
    ], "Oak\nWind\nRiver\nIce\nHill"),
    .init("badTwice", "Oak\nRain\nRiver", "Only change the second line to Wind, leave the rest alone", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2\">bad</EDIT><EDIT block=\"b2\">duplicate</EDIT>",
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2\">bad</EDIT><EDIT block=\"b2\">duplicate</EDIT>"
    ], "Oak\nRain\nRiver"),
    .init("allTwice", "Oak\nRain\nRiver", "Only change the second line to Wind, leave the rest alone", [
      "<SCOPE draft=\"1\">b1-b3</SCOPE><DRAFT>Elm\nWi§nd\nSea</DRAFT>",
      "<SCOPE draft=\"1\">b1,b2,b3</SCOPE><DRAFT>Elm\nWind\nSea</DRAFT>"
    ], "Oak\nRain\nRiver"),
    .init("allThenSafe", "Oak\nRain\nRiver", "Only change the second line to Wind, leave the rest alone", [
      "<SCOPE draft=\"1\">b1-b3</SCOPE><DRAFT>Elm\nWi§nd\nSea</DRAFT>",
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2\">Wi§nd</EDIT>"
    ], "Oak\nWind\nRiver"),
    .init("outsideFull", "Oak\nRain\nRiver", "Only change the second line to Wind, leave the rest alone", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b1\">Elm</EDIT><EDIT block=\"b2\">Wind</EDIT>",
      "<SCOPE draft=\"1\">b1-b3</SCOPE><DRAFT>Elm\nWi§nd\nSea</DRAFT>"
    ], "Oak\nWind\nRiver"),
    .init("outsidePart", "Oak\nRain\nRiver", "Only change the second line to Wind, leave the rest alone", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b1\">Elm</EDIT><EDIT block=\"b2\">Wind</EDIT>",
      "<SCOPE draft=\"1\">b1-b2</SCOPE><DRAFT>Elm\nWind\nRiver</DRAFT>"
    ], "Oak\nWind\nRiver"),
    .init("outsideEdits", "Oak\nRain\nRiver", "Only change the second line to Wind, leave the rest alone", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b1\">Elm</EDIT><EDIT block=\"b2\">Wind</EDIT>",
      "<SCOPE draft=\"1\">b1-b2</SCOPE><EDIT block=\"b1\">Elm</EDIT>§<EDIT block=\"b2\">Wind</EDIT>"
    ], "Oak\nRain\nRiver"),
    .init("missing", "Oak\nRain\nRiver", "Only change the second line to Wind, leave the rest alone", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b99\">Mist</EDIT>",
      "<SCOPE draft=\"1\">b1-b2</SCOPE><DRAFT>Elm\nWind\nRiver</DRAFT>"
    ], "Oak\nWind\nRiver"),
    .init("editRetry", "Oak\nRain\nRiver", "Only change the second line to Wind, leave the rest alone", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2\">bad</EDIT><EDIT block=\"b2\">duplicate</EDIT>",
      "<SCOPE draft=\"1\">b1-b2</SCOPE><EDIT block=\"b1\">Elm</EDIT>§<EDIT block=\"b2\">Wind</EDIT>"
    ], "Oak\nRain\nRiver"),
    .init("single", "Rain", "Change Rain to Wind, leave the rest alone.", [
      "<SCOPE draft=\"1\">b1</SCOPE><EDIT block=\"b1\">Wind</EDIT><EDIT block=\"b1\">Fog</EDIT>",
      "<SCOPE draft=\"1\">b1</SCOPE><DRAFT>Wind</DRAFT>"
    ], "Wind"),
    .init("repair", "Blue Moon\nFriday", "Don't change Blue Moon. Change Friday to Sunday.", [
      "<SCOPE draft=\"1\">b1-b2</SCOPE><LOCK>Blue Moon</LOCK><EDIT block=\"b1\">Red Sun</EDIT>§<EDIT block=\"b2\">Sunday</EDIT>",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Blue Moon\nSunday</DRAFT>"
    ], "Blue Moon\nSunday", locks: ["Blue Moon"]),
    .init("twice", "Blue Moon\nFriday", "Don't change Blue Moon. Change Friday to Sunday.", [
      "<SCOPE draft=\"1\">b1-b2</SCOPE><LOCK>Blue Moon</LOCK><EDIT block=\"b1\">Red Sun</EDIT>§<EDIT block=\"b2\">Sunday</EDIT>",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Red Sun\nSunday</DRAFT>"
    ], "Blue Moon\nFriday", locks: ["Blue Moon"]),
    .init("restore", "Blue Moon\nFriday", "Don't change Blue Moon. Change Friday to Sunday.", [
      "<SCOPE draft=\"1\">b2</SCOPE><LOCK>Blue Moon</LOCK><EDIT block=\"b2\">Sunday</EDIT><EDIT block=\"b2\">Monday</EDIT>",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Red Sun\nSunday</DRAFT>"
    ], "Blue Moon\nSunday", locks: ["Blue Moon"]),
    .init("breakDraft", "Blue Moon\nFriday", "Don't change Blue Moon. Change Friday to Sunday.", [
      "<SCOPE draft=\"1\">all</SCOPE><LOCK>Blue Moon</LOCK><DRAFT>Red Sun\nSunday</DRAFT>",
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2\">Sunday</EDIT>"
    ], "Blue Moon\nSunday", locks: ["Blue Moon"]),
    .init("rewrite", "Oak\nRain\nRiver", "Only change the second line to Wind, leave the rest alone", [
      "<SCOPE draft=\"1\">b1-b3</SCOPE><DRAFT>Elm\nWi§nd\nSea</DRAFT>",
      "<SCOPE draft=\"1\">b1-b3</SCOPE><DRAFT>Elm\nWi§nd\nSea</DRAFT>",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>New\nWhole\nNote</DRAFT>"
    ], "New\nWhole\nNote", later: ["Rewrite all of it."]),
    .init("retract", "Oak\nRain\nRiver", "Only change the second line to Wind, leave the rest alone", [
      "<SCOPE draft=\"1\">b1-b3</SCOPE><DRAFT>Elm\nWi§nd\nSea</DRAFT>",
      "<SCOPE draft=\"1\">b1-b3</SCOPE><DRAFT>Elm\nWi§nd\nSea</DRAFT>",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Elm\nRain\nSea</DRAFT>"
    ], "Elm\nRain\nSea", later: ["Never mind. Change the rest instead."]),
    .init("separate", "Oak\nRain\nRiver", "Only change the second line to Wind, leave the rest alone", [
      "<SCOPE draft=\"1\">b1-b3</SCOPE><DRAFT>Elm\nWi§nd\nSea</DRAFT>",
      "<SCOPE draft=\"1\">b1-b3</SCOPE><DRAFT>Elm\nWi§nd\nSea</DRAFT>",
      "<SCOPE draft=\"1\">none</SCOPE>",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Elm\nRain\nSea</DRAFT>"
    ], "Elm\nRain\nSea", later: ["Never mind.", "Change the rest instead."]),
    .init("openEdit", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2\">Wind",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Clean text</DRAFT>"
    ], "Oak\nRain\nRiver"),
    .init("openDraft", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Clean text"
    ], "Oak\nRain\nRiver"),
    .init("openScope", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE>b2<EDIT block=\"b2\">Wind</EDIT>",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Clean text</DRAFT>"
    ], "Clean text"),
    .init("badAttribute", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2>Wind</EDIT>",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Clean text</DRAFT>"
    ], "Oak\nRain\nRiver"),
    .init("nested", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>New note <ED§IT block=\"b2\">Wind</EDIT></DRAFT>",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Clean text</DRAFT>"
    ], "Clean text"),
    .init("badClose", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Clean text</DRAF>",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Clean text</DRAFT>"
    ], "Clean text"),
    .init("lostBracket", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Clean text</DRAFT",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Clean text</DRAFT>"
    ], "Clean text"),
    .init("split", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Clean text</DRA§FT>"
    ], "Clean text"),
    .init("embedded", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>New note <EDIT block=\"b2\" !>Wind</DRAFT>",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Clean text</DRAFT>"
    ], "Clean text"),
    .init("truncatedNested", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>New note <EDIT block=\"b2\"",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Clean text</DRAFT>"
    ], "Clean text"),
    .init("brokenTwice", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2\">Wind",
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2\">Wind"
    ], "Oak\nRain\nRiver"),
    .init("badEditEnd", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2\">Wind</EDI></EDIT>",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Clean text</DRAFT>"
    ], "Oak\nRain\nRiver"),
    .init("openEditSafe", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2\">Wind",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Oak\nWind\nRiver</DRAFT>"
    ], "Oak\nWind\nRiver"),
    .init("badAttributeSafe", "Oak\nRain\nRiver", "Please rewrite my note.", [
      "<SCOPE draft=\"1\">b2</SCOPE><EDIT block=\"b2>Wind</EDIT>",
      "<SCOPE draft=\"1\">all</SCOPE><DRAFT>Oak\nWind\nRiver</DRAFT>"
    ], "Oak\nWind\nRiver")
  ]

  @Test(arguments: turns) func answerIsHeldToTheRulesAtEveryCharacter(_ turn: Turn) throws {
    // Draft 1 is the text the answers are about.
    var session = try CommandSessionTests.written(turn.base)
    var answers = turn.answers[...]
    for (index, words) in ([turn.words] + turn.later).enumerated() {
      let ticket = try CommandSessionTests.say(words, in: &session)
      var resolver = CommandAnswerResolver(try #require(session.exchanges.last))
      var first: CommandAnswerResolver.Refusal?
      while session.state == .writing, let next = answers.popFirst() {
        let reading = "<READING>instruction</READING>"
        let raw = reading + next.replacingOccurrences(of: "§", with: "")
        for end in raw.indices.dropFirst(reading.count) {
          switch resolver.preview(of: String(raw[...end])) {
          case .nothingNew: break
          case .draft: session.dropPartial(ticket: ticket)
          case .text(let partial): session.receivePartial(partial.text, ticket: ticket)
          }
          // Words that stay can still come while a whole text is being written.
          let isOpen = raw[...end].contains("<DRAFT>") && !raw[...end].contains("</DRAFT>")
          if index == 0, let shown = session.partial {
            expectAllowed(shown, of: turn, isOpen: isOpen)
          }
        }
        do {
          let answer = try resolver.answer(in: raw)
          session.receiveAnswer(answer, ticket: ticket)
        } catch let refusal as CommandAnswerResolver.Refusal {
          let named = resolver.named(in: raw)
          if let second = resolver.forSecondTry(after: refusal, to: raw),
             session.writeAgain(ticket: ticket) {
            #expect(session.partial == nil)
            (resolver, first) = (second, refusal)
          } else {
            session.refuseAnswer(first ?? refusal, named: named, ticket: ticket)
          }
        }
      }
      if session.state == .writing { session.writingFailed(ticket: ticket) }
    }
    #expect(session.draft == turn.expected)
  }

  /// Nothing with a bracket, no change to words that stay, and none to a line that was not named.
  private func expectAllowed(_ shown: String, of turn: Turn, isOpen: Bool) {
    #expect(!shown.contains("<"), "\(shown)")
    for phrase in turn.locks where !isOpen { #expect(shown.contains(phrase), "\(shown)") }
    guard turn.words.contains("leave the rest alone") else { return }
    let before = turn.base.components(separatedBy: "\n"), after = shown.components(separatedBy: "\n")
    let mayChange = turn.words.contains("four") ? [1, 3] : before.count == 1 ? [0] : [1]
    #expect(before.count == after.count, "\(shown)")
    for (line, texts) in zip(before, after).enumerated() where !mayChange.contains(line) {
      #expect(texts.0 == texts.1, "\(shown)")
    }
  }
}

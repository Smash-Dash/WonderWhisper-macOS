import Foundation
import Testing
@testable import WonderWhisper

/// A fact that was to be looked up must not come from the model's memory. The first two drafts are
/// from a run with a real model.
struct CommandGuessedFactTests {
  private static func isGuessed(
    _ draft: String, asking: String, start: String? = nil, references: [CommandReference] = [],
    memories: [String] = [], lookup: String? = nil, readAs: CommandReading? = nil,
    isSecond: Bool = false
  ) -> Bool {
    let exchange = CommandExchange(
      spoken: [CommandTurn(id: 1, transcript: asking)], readAs: readAs, change: .none,
      start: start, draftNumber: start.map { _ in 1 }, locks: [], hint: nil
    )
    let messages = CommandPrompt.messages(
      context: CommandContext(), customRules: nil, memories: memories, references: references,
      exchanges: [exchange]
    )
    do {
      try CommandGuessedFact(exchange, messages: messages)
        .check(CommandAnswer(draft: draft, lookup: lookup), isSecond: isSecond)
      return false
    } catch { return true }
  }

  private static let height = "write that the tower is a bit smaller than the Eiffel Tower and "
    + "insert how tall the Eiffel Tower is"

  @Test func aFactFromMemoryIsFound() {
    #expect(Self.isGuessed(
      "The tower is a bit smaller than the Eiffel Tower, which is 330 metres tall.",
      asking: Self.height
    ))
    #expect(Self.isGuessed(
      "See you in front of the British Museum, Great Russell Street, London WC1B 3DG.",
      asking: "insert the address of the British Museum, leave the rest as it is",
      start: "See you in front of the British Museum."
    ))
    #expect(Self.isGuessed(
      "Write to Emmanuel Macron.", asking: "write to and insert the names of the president"
    ))
  }

  /// What a memory puts in was given, so it costs no second request.
  @Test func whatAMemoryAsksForIsNoGuess() {
    let asking = "insert the opening time of the shop, it is 3 pm"
    let draft = "The shop opens at 15:00.\n\nBest, Priya"
    #expect(!Self.isGuessed(
      draft, asking: asking, memories: ["Use 24-hour times", "Sign off with “Best, Priya”"]
    ))
    #expect(Self.isGuessed(draft, asking: asking, memories: ["Sign off with “Best, Priya”"]))
    #expect(Self.isGuessed(draft, asking: asking, memories: ["Use 24-hour times"]))
    #expect(Self.isGuessed(
      "The shop opens at 16:00.", asking: asking, memories: ["Use 24-hour times"]
    ))
    #expect(!Self.isGuessed(
      "The shop opens at 3 pm.", asking: "insert the opening time of the shop, it is 15 hours",
      memories: ["Use 12-hour times"]
    ))
  }

  @Test func aGapOrALookupIsWhatWasAskedFor() {
    #expect(!Self.isGuessed(
      "The tower is smaller than the Eiffel Tower (300 m), which is [look up: how tall].",
      asking: Self.height
    ))
    #expect(!Self.isGuessed("At 330 metres.", asking: Self.height, lookup: "how tall"))
  }

  @Test func whatTheRequestHoldsIsNoGuess() {
    let asking = "insert the address of the cinema and say we meet at half past seven"
    let draft = "We meet at 7:30 pm at 8 Grange Road, Singapore 239695."
    #expect(Self.isGuessed(draft, asking: asking))
    #expect(!Self.isGuessed(draft, asking: asking, references: [CommandReference(
      kind: .windowText, text: "Cinema\n8 Grange Road\nSingapore 239695"
    )]))
    #expect(!Self.isGuessed(
      "The price is 45,000 crowns for Q3.",
      asking: "add that the price is forty five thousand crowns for q three"
    ))
    #expect(!Self.isGuessed(
      "The opening times change on the 21st.",
      asking: "add that the opening times change on the twenty first"
    ))
    #expect(!Self.isGuessed(
      "1. Call Tom\n2. Include the address of the shop",
      asking: "numbered list call Tom next include the address of the shop"
    ))
  }

  @Test func onlyATurnThatAsksForAFactIsLookedAt() {
    #expect(!Self.isGuessed("It is 330 metres tall.", asking: "say how tall it is"))
    #expect(!Self.isGuessed("It is 330 metres tall.", asking: Self.height, readAs: .content))
  }

  /// "Jon" for "john" is no reason to refuse the turn for good.
  @Test func inTheSecondAnswerOnlyANumberCounts() {
    let asking = "tell john the dates have changed"
    let draft = "Hi Jon, the dates have changed. I told Jon."
    #expect(Self.isGuessed(draft, asking: asking))
    #expect(!Self.isGuessed(draft, asking: asking, isSecond: true))
    #expect(Self.isGuessed("It is 330 metres tall.", asking: Self.height, isSecond: true))
  }
}

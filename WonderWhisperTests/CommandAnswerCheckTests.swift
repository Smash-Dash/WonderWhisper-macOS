import Foundation
import Testing
@testable import WonderWhisper

/// A slip costs the turn its second request, and what is remembered must not.
struct CommandAnswerCheckTests {
  private static func slip(
    _ raw: String, asking: String, in start: String, memories: [String] = []
  ) throws -> String? {
    let exchange = CommandExchange(
      spoken: [CommandTurn(id: 1, transcript: asking)], readAs: nil, change: .none,
      start: start, draftNumber: 1, locks: [], hint: nil
    )
    let messages = CommandPrompt.messages(
      context: CommandContext(), customRules: nil, memories: memories, exchanges: [exchange]
    )
    let answer = try CommandAnswerResolver(exchange).answer(in: raw)
    do {
      try CommandAnswerCheck(exchange, messages: messages).check(answer)
      return nil
    } catch let slip as CommandAnswerSlip { return slip.name }
  }

  /// "Always" in the text of a step is nothing to remember, so the list is still looked at.
  @Test func linesAreOnlyLeftAloneWhenSomethingIsRemembered() throws {
    let asking = "add a step after the second one: always check the tyres"
    let mixed = CommandLostLineTests.shifted.replacing(">instruction<", with: ">mixed<")
    #expect(try Self.slip(mixed, asking: asking, in: CommandLostLineTests.list) == "lostLine")
    #expect(try Self.slip(
      mixed + "<REMEMBER>always check the tyres</REMEMBER>", asking: asking,
      in: CommandLostLineTests.list
    ) == nil)
  }

  @Test func factsAreOnlyLeftAloneWhenSomethingIsRemembered() throws {
    let asking = "insert how tall the Eiffel Tower is and always use metres"
    let mixed = "<READING>mixed</READING><SCOPE>all</SCOPE><DRAFT>It is 330 metres tall.</DRAFT>"
    #expect(try Self.slip(mixed, asking: asking, in: "It is tall.") == "guessedFact")
    #expect(try Self.slip(
      mixed + "<REMEMBER>always use metres</REMEMBER>", asking: asking, in: "It is tall."
    ) == nil)
  }

  /// What a memory from before puts in was given.
  @Test func whatAMemoryPutsInIsNoGuess() throws {
    let asking = "insert the opening time of the shop, it is 3 pm"
    let raw = "<READING>instruction</READING><SCOPE>all</SCOPE>"
      + "<DRAFT>The shop opens at 15:00.\n\nBest, Priya</DRAFT>"
    #expect(try Self.slip(raw, asking: asking, in: "The shop opens.") == "guessedFact")
    #expect(try Self.slip(
      raw, asking: asking, in: "The shop opens.",
      memories: ["Use 24-hour times", "Sign off with “Best, Priya”"]
    ) == nil)
  }
}

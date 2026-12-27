import Foundation
import Testing
@testable import WonderWhisper

/// Edits must not take a line out, or write one twice, when nobody asked for it. The list and its
/// first two answers are from a run with a real model that took list numbers for blocks.
struct CommandLostLineTests {
  static let list = """
    Before you ride:

    1. Charge the battery
    2. Pump up the wheels
    3. Test the brakes
    4. Lock the shed

    Have fun!
    """
  static let asking = "add a step after the second one: check the tyres"
  static let rest = "2. Pump up the wheels\n3. Check the tyres\n4. Test the brakes\n5. Lock the shed"
  /// The first item is gone.
  static let shifted = edits("b2-b5", rest)
  /// The last one is there twice.
  static let doubled = edits("b2-b4", "1. Charge the battery\n" + rest)
  static let right = edits("b2-b5", "1. Charge the battery\n" + rest)

  static func edits(_ scope: String, _ text: String) -> String {
    "<READING>instruction</READING>\n<SCOPE>\(scope)</SCOPE>\n<EDIT block=\"\(scope)\">\(text)</EDIT>"
  }

  private static func slip(
    _ raw: String, in start: String = list, asking: String = asking
  ) throws -> CommandAnswerSlip? {
    let exchange = CommandExchange(
      spoken: [CommandTurn(id: 1, transcript: asking)], readAs: nil, change: .none,
      start: start, draftNumber: 1, locks: [], hint: nil
    )
    let answer = try CommandAnswerResolver(exchange).answer(in: raw)
    do {
      try CommandLostLine(exchange).check(answer)
      return nil
    } catch let slip as CommandAnswerSlip { return slip }
  }

  @Test func whatTheModelDidToTheListIsFound() throws {
    #expect(try Self.slip(Self.shifted)?.correction.contains("nothing in place of b2,") == true)
    #expect(try Self.slip(Self.doubled)?.correction.contains("the same line twice") == true)
    #expect(try Self.slip(Self.right) == nil)
  }

  @Test func anEmptyEditNobodyAskedForIsFound() throws {
    let slip = try Self.slip(Self.edits("b3", ""), asking: "make the brakes come first")
    #expect(slip?.name == "lostLine" && slip?.isScopeInDoubt == true)
    // The same words as in the item before, under its own number.
    #expect(try Self.slip(Self.edits("b3", "2. Charge the battery")) != nil)
  }

  @Test(arguments: [
    "remove the last point", "delete that", "drop the shed", "leave the shed out", "cut the third one",
    "take the shed out", "I don't need the last one", "get rid of the shed", "make it shorter",
    "more concise", "summarise it", "merge the last two", "combine these", "put them in one line",
    "put the last two together", "rewrite the list", "rephrase it", "clean it up", "say it twice"
  ]) func aTurnThatAsksForItIsNotHeldUp(_ asking: String) throws {
    #expect(try Self.slip(Self.edits("b5", ""), asking: asking) == nil)
  }

  @Test(arguments: [
    "don't remove anything, just fix the numbers", "add two steps", "keep everything else as it is",
    "don't forget the lights", "change the third one to check the lights"
  ]) func otherWordsAreNoLeave(_ asking: String) throws {
    #expect(try Self.slip(Self.edits("b5", ""), asking: asking) != nil)
  }

  /// "Always" in the text of a step is nothing to remember, so the list is still looked at.
  @Test func onlyATurnThatIsRememberedIsNotLookedAt() throws {
    let asking = "add a step after the second one: always check the tyres"
    let mixed = Self.shifted.replacing(">instruction<", with: ">mixed<")
    #expect(try Self.slip(mixed, asking: asking)?.name == "lostLine")
    let marked = "<REMEMBER>always check the tyres</REMEMBER>"
    #expect(try Self.slip(mixed + marked, asking: asking) == nil)
  }

  @Test func ordinaryEditsAreLeftAlone() throws {
    for (scope, text) in [
      // Another text, a move with new numbers, a split, one line that takes in the other.
      ("b4", "3. Test both brakes"), ("b2-b3", "1. Pump up the wheels\n2. Charge the battery"),
      ("b1", "Before you ride:\nTake your time."),
      ("b2-b3", "1. Charge the battery and pump up the wheels")
    ] {
      #expect(try Self.slip(Self.edits(scope, text), asking: "change that") == nil, "\(text)")
    }
    // Lines that were the same before, and a whole text, which is about all of it.
    #expect(try Self.slip(
      Self.edits("b3", "Yes!"), in: "No.\nNo.\nYes.", asking: "add an exclamation mark"
    ) == nil)
    #expect(try Self.slip(
      "<SCOPE>all</SCOPE><DRAFT>Charge it and go.</DRAFT>", asking: "more casual"
    ) == nil)
  }

  /// A bare number is what the model got wrong, so it is no name of a block at all.
  @Test func aListNumberIsNoLabel() throws {
    let exchange = CommandExchange(
      spoken: [CommandTurn(id: 1, transcript: Self.asking)], readAs: nil, change: .none,
      start: Self.list, draftNumber: 1, locks: [], hint: nil
    )
    for raw in [Self.edits("2-5", Self.rest), Self.edits("b2-5", Self.rest),
                "<SCOPE>b3</SCOPE><EDIT after=\"3\">3. Check the tyres</EDIT>"] {
      #expect(throws: CommandAnswerResolver.Refusal.unusable) {
        try CommandAnswerResolver(exchange).answer(in: raw)
      }
    }
  }
}

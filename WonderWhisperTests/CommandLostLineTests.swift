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
    let slip = try Self.slip(Self.edits("b3", ""), asking: "mention the lights")
    #expect(slip?.name == "lostLine" && slip?.isScopeInDoubt == true)
  }

  /// Lines that an edit adds next to the ones they are copied from.
  @Test func theNeighbourOfAnEditWrittenAgainIsFound() throws {
    for raw in [
      Self.edits("b4", "2. Pump up the wheels\n3. Check the tyres"),
      Self.edits("b3", "2. Pump up the wheels\n3. Check the tyres\n4. Test the brakes"),
      "<SCOPE>b3+</SCOPE><EDIT after=\"b3\">3. Check the tyres\n4. Test the brakes</EDIT>"
    ] {
      #expect(try Self.slip(raw)?.correction.contains("the same line twice") == true, "\(raw)")
    }
  }

  @Test(arguments: [
    "remove the last point", "delete that", "drop the shed", "leave the shed out", "cut the third one",
    "take the shed out", "I don't need the last one", "get rid of the shed", "make it shorter",
    "more concise", "summarise it", "merge the last two", "combine these", "put them in one line",
    "put the last two together", "rewrite the list", "rephrase it", "clean it up", "say it twice",
    "swap the last two", "move the brakes up", "reorder them", "put the shed first",
    "make the brakes come first", "undo that", "go back to the first version",
    "keep only the brakes",
    "just the first three", "no shed please", "everything but not the shed", "without the shed",
    "more casual", "make it friendlier", "turn it into a paragraph"
  ]) func aTurnThatAsksForItIsNotHeldUp(_ asking: String) throws {
    #expect(try Self.slip(Self.edits("b5", ""), asking: asking) == nil)
  }

  @Test(arguments: [
    "don't remove anything, just fix the numbers", "add two steps", "keep everything else as it is",
    "don't forget the lights", "change the third one to check the lights",
    "put a step after the second one", "add one more step", "add a step without moving the others"
  ]) func otherWordsAreNoLeave(_ asking: String) throws {
    #expect(try Self.slip(Self.edits("b5", ""), asking: asking) != nil)
  }

  /// An ordinary edit is one request, whatever it was asked with: nothing in these words says that
  /// lines may go, so only the lines themselves can tell.
  @Test(arguments: ordinary) func anOrdinaryEditIsOneRequest(_ edit: Ordinary) throws {
    for asking in ["change that", edit.asking] {
      #expect(try Self.slip(edit.raw, in: edit.start, asking: asking) == nil, "\(asking)")
    }
  }

  struct Ordinary: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let asking: String
    var start = CommandLostLineTests.list
    let raw: String
  }

  private static let phases = "Phase 1:\n- Review\n- Test\n\nPhase 2:\n- Review\n- Ship"

  static let ordinary = [
    Ordinary(
      testDescription: "two lines in the other order", asking: "wheels before battery",
      raw: edits("b2-b3", "1. Pump up the wheels\n2. Charge the battery")
    ),
    Ordinary(
      testDescription: "the last line first", asking: "the shed is the first thing",
      raw: edits("b2-b5", """
        1. Lock the shed
        2. Charge the battery
        3. Pump up the wheels
        4. Test the brakes
        """)
    ),
    Ordinary(
      testDescription: "moved and reworded",
      asking: "move test the brakes to the top and say test both brakes",
      raw: edits("b2-b4", "1. Test both brakes\n2. Charge the battery\n3. Pump up the wheels")
    ),
    Ordinary(
      testDescription: "moved and reworded, in another form of the word",
      asking: "start with testing the brakes",
      raw: edits("b2-b4", "1. Brake test\n2. Charge the battery\n3. Pump up the wheels")
    ),
    Ordinary(
      testDescription: "moved by two edits", asking: "brakes at the start",
      raw: "<SCOPE>b1+,b4</SCOPE><EDIT after=\"b1\">1. Test the brakes</EDIT>"
        + "<EDIT block=\"b4\"></EDIT>"
    ),
    Ordinary(
      testDescription: "a word", asking: "say both brakes", raw: edits("b4", "3. Test both brakes")
    ),
    Ordinary(
      testDescription: "nothing of the old line", asking: "say something about the lights instead",
      raw: edits("b4", "3. Check that every lamp works")
    ),
    Ordinary(
      testDescription: "a text that is there already", asking: "change Ship to Test", start: phases,
      raw: edits("b6", "- Test")
    ),
    Ordinary(
      testDescription: "a text that is in the line before", asking: "make it the same as above",
      raw: edits("b3", "2. Charge the battery")
    ),
    Ordinary(
      testDescription: "two lines in one", asking: "battery and wheels are one step",
      raw: edits("b2-b3", "1. Charge the battery and pump up the wheels")
    ),
    Ordinary(
      testDescription: "two lines in one, in other words",
      asking: "battery and wheels are one step",
      raw: edits("b2-b3", "1. Get power and air in")
    ),
    Ordinary(
      testDescription: "three lines in two", asking: "that is only two steps",
      raw: edits("b2-b4", "1. Charge the battery\n2. See to wheels and brakes")
    ),
    Ordinary(
      testDescription: "one line in two", asking: "battery and charger apart",
      raw: edits("b2", "1. Find the charger\n2. Charge the battery")
    ),
    Ordinary(
      testDescription: "a sentence of its own", asking: "add take your time",
      raw: edits("b1", "Before you ride:\nTake your time.")
    ),
    Ordinary(
      testDescription: "another language", asking: "the list in German please",
      raw: edits("b1-b6", """
        Vor der Fahrt:
        1. Akku laden
        2. Reifen aufpumpen
        3. Bremsen testen
        4. Schuppen abschließen
        Viel Spaß!
        """)
    ),
    Ordinary(
      testDescription: "one line in another language", asking: "the last line in German",
      raw: edits("b6", "Viel Spaß!")
    ),
    Ordinary(
      testDescription: "a part with the lines of the others", asking: "add phase 3, review and pay",
      start: phases,
      raw: "<SCOPE>b6+</SCOPE><EDIT after=\"b6\">Phase 3:\n- Review\n- Pay</EDIT>"
    ),
    Ordinary(
      testDescription: "a line that comes back in every part", asking: "ship in phase 1 as well",
      start: phases, raw: "<SCOPE>b3+</SCOPE><EDIT after=\"b3\">- Ship</EDIT>"
    ),
    Ordinary(
      testDescription: "one of two equal lines", asking: "plan in phase 2, not review", start: phases,
      raw: edits("b5", "- Plan")
    ),
    Ordinary(
      testDescription: "a line that is asked for once more", asking: "one more dash below",
      start: "A\n---\nB",
      raw: "<SCOPE>b2+</SCOPE><EDIT after=\"b2\">---</EDIT>"
    )
  ]

  /// Nobody can tell here what a word of the turn asks for.
  @Test(arguments: [
    "lösch den letzten Punkt", "enlève le dernier point", "最後の項目を消して"
  ]) func anotherLanguageIsNotHeldUp(_ asking: String) throws {
    #expect(try Self.slip(Self.edits("b5", ""), asking: asking) == nil)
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

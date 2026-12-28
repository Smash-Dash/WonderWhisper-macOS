import Foundation
import Testing
@testable import WonderWhisper

/// A fact that was to be looked up must not come from the model's memory. The first two drafts are
/// from a run with a real model.
struct CommandGuessedFactTests {
  private static func isGuessed(
    _ draft: String, asking: String, start: String? = nil, references: [CommandReference] = [],
    readAs: CommandReading? = nil,
    rules: String? = nil
  ) -> Bool {
    let exchange = CommandExchange(
      spoken: [CommandTurn(id: 1, transcript: asking)], readAs: readAs, change: .none,
      start: start, draftNumber: start.map { _ in 1 }, locks: [], hint: nil
    )
    let messages = CommandPrompt.messages(
      context: CommandContext(), customRules: rules, references: references, exchanges: [exchange]
    )
    do {
      try CommandGuessedFact(exchange, messages: messages)
        .check(CommandAnswer(draft: draft))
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

  /// The "5" in the default instructions is an example. In the user's own it is theirs.
  @Test func theDefaultInstructionsGiveNoFacts() {
    let draft = "The church has 5 towers.", asking = "insert how many towers the church has"
    let standard = DefaultInstructions.text()
    #expect(Self.isGuessed(draft, asking: asking, rules: standard))
    #expect(Self.isGuessed(draft, asking: asking, rules: standard + "\n• Sign off as D."))
    #expect(!Self.isGuessed(draft, asking: asking, rules: standard + "\n• Our church has 5 towers."))
  }

  @Test func aGapIsWhatWasAskedFor() {
    #expect(!Self.isGuessed(
      "The tower is smaller than the Eiffel Tower (300 m), which is [look up: how tall].",
      asking: Self.height
    ))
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

  static let forms: [(String, [String])] = [
    ("seven o'clock", ["7:00", "7.00 pm", "7 PM", "7pm", "19:00"]),
    ("one o'clock", ["1:00", "13:00"]), ("one pm", ["13:00"]), ("today at one", ["1:00", "13:00"]),
    ("seven pm", ["7:00 p.m.", "19:00", "7 pm"]), ("nine am", ["09:00", "9:00", "9 am"]),
    ("7 o'clock", ["7:00", "19:00"]), ("7:30", ["7.30 pm", "19:30"]), ("3 pm", ["15:00"]),
    ("9 am", ["09:00"]), ("09:00", ["9 am"]),
    ("noon", ["12:00", "12 pm"]), ("midday", ["12:00"]),
    ("midnight", ["0:00", "00:00", "12:00 am", "24:00", "12 am"]),
    ("half past seven", ["7:30", "19:30", "7.30 pm"]), ("half seven", ["7:30"]),
    ("half past midnight", ["0:30", "00:30"]), ("a quarter to eight", ["7:45", "19:45"]),
    ("quarter past one", ["1:15"]), ("ten to eight", ["7:50"]),
    ("five minutes past eight", ["8:05", "20:05"]), ("seven thirty", ["7:30", "19:30"]),
    ("5 April 2026", ["2026-04-05", "5 Apr 2026", "05/04/2026", "April 5th, 2026", "5.4.2026"]),
    ("the fifth of April", ["5 April", "05.04.2026", "Apr. 5"]),
    ("2026-04-14", ["14 April 2026", "14 Apr 2026", "14/04/2026"]),
    ("1000000", ["1,000,000", "1.000.000", "1 000 000", "1’000’000"]),
    ("1,000,000", ["1000000"]), ("a million", ["1,000,000", "1000000"]),
    ("a hundred", ["100"]), ("a hundred dollars", ["100 USD", "US$100"]),
    ("one and a half million", ["1,500,000", "1.5 million"]),
    ("two dozen", ["24"]), ("forty five thousand", ["45,000", "45 000", "45k"]),
    ("two and a half thousand", ["2,500"]), ("the 3rd", ["the third", "3."]), ("7", ["07"]),
    ("the 21st", ["21"])
  ]

  /// The user gave the time, the date or the amount; how it is written is up to the writer.
  @Test(arguments: forms)
  func whatTheUserGaveInAnotherFormIsNoGuess(_ said: String, _ written: [String]) {
    let asking = "insert the address and the opening times and say it is \(said)"
    for form in written {
      #expect(!Self.isGuessed("It is \(form).", asking: asking), "\(form)")
      // The same from the page.
      #expect(!Self.isGuessed(
        "It is \(form).", asking: "insert the opening times", references: [
          CommandReference(kind: .windowText, text: "It is \(said).")
        ]
      ) || !said.contains(where: \.isNumber), "\(form) from the page")
    }
  }

  static let rules: [(String, String, String)] = [
    ("Use 24-hour times", "insert the opening time of the shop, it is 9 am",
     "The shop opens at 09:00."),
    ("Use 12-hour times", "insert the opening time of the shop, it is 09:00",
     "The shop opens at 9 am."),
    ("Use 24-hour times", "insert the opening time of the shop, it is noon",
     "The shop opens at 12:00."),
    ("Write times as 14:30", "insert the opening time of the shop, it is 3 pm",
     "The shop opens at 15:00."),
    ("Write dates as 2026-12-14", "insert the launch date, it is 5 April 2026",
     "The launch date is 2026-04-05."),
    ("Write dates as 14 Dec 2026", "insert the launch date, it is 14 April 2026",
     "The launch date is 14 Apr 2026."),
    ("Write dates as 14 December 2026", "insert the launch date, it is 2026-04-14",
     "The launch date is 14 April 2026."),
    ("Write numbers as 1,000", "insert the population, it is 1000000",
     "The population is 1,000,000."),
    ("Write numbers as figures", "insert the price, it is a hundred euros",
     "The price is 100 euros.")
  ]

  /// A rule or a memory asks for the form.
  @Test(arguments: rules)
  func aFormTheUserWantsIsNoGuess(_ rule: String, _ asking: String, _ draft: String) {
    #expect(!Self.isGuessed(draft, asking: asking, rules: rule), "\(draft)")
  }

  /// What nobody gave, with a time, a date and an amount beside it that somebody did.
  @Test(arguments: [
    "We meet at 7:30 pm at 8 Grange Road, Singapore 239695.",
    "We meet at 19:30 at Great Russell Street, London WC1B 3DG.",
    "We meet at 7:30 pm, call 22 33 44 55.", "We meet at 7:30 pm, call +65 6235 1155.",
    "We meet at 7:30 pm, call 62351155.", "We meet at half past seven at 77 Memory Lane."
  ]) func anAddressOrANumberBesideAKnownTimeIsAGuess(_ draft: String) {
    let asking = "insert the address and the number of the cinema and say we meet at half past "
      + "seven"
    #expect(Self.isGuessed(draft, asking: asking))
    #expect(Self.isGuessed(draft, asking: asking))
    #expect(!Self.isGuessed(draft, asking: asking, references: [CommandReference(
      kind: .windowText, text: "Cinema, 8 Grange Road, Singapore 239695, Tel 22334455 or "
        + "22 33 44 55, +65 6235 1155, 62351155; Great Russell Street, London WC1B 3DG; "
        + "77 Memory Lane"
    )]))
  }

  @Test func aTimeOrADateWithoutAnyIsAGuess() {
    let asking = "insert the opening hours of the shop"
    for draft in ["It opens at 10:00.", "It opens at 9 am.", "It opens on 5 April.",
                  "It opens on 2026-04-05.", "It has 1,200 seats."] {
      #expect(Self.isGuessed(draft, asking: asking), "\(draft)")
    }
  }

  // MARK: - Drafts from the two runs with real models

  private static let meeting = "hi Tom let's meet at seven tonight insert the address of Orchard "
    + "Cineleisure in Singapore"
  private static let museum = "insert the address of the British Museum, leave the rest as it is"
  private static let friday = "Hi Lena, see you on Friday in front of the British Museum in London."

  static let drafts: [(String, String?, String, [String])] = [
    (meeting, nil, "8 Grange Road, Singapore 239695", [
      "Hi Tom, let's meet at 7 tonight at 8 Grange Road, Singapore 239695.",
      "Hi Tom, let's meet at seven tonight at 8 Grange Road, Singapore 239695.",
      "Hi Tom, let's meet at 7 tonight at Orchard Cineleisure, 8 Grange Road, Singapore 239695.",
      "Hi Tom, let’s meet at 7 tonight at Orchard Cineleisure in Singapore (8 Grange Road, "
        + "Singapore 239695).",
      "Hi Tom, let’s meet at Orchard Cineleisure at 7 tonight.\n\n8 Grange Road, Singapore 239695",
      "Hi Tom, let’s meet at 7 pm tonight at Orchard Cineleisure (8 Grange Road, "
        + "Singapore 239695).",
      "Hi Tom, let’s meet at Orchard Cineleisure (8 Grange Road, Singapore 239695) "
        + "at 7 pm tonight.",
      "Hi Tom, let’s meet at 7 tonight at Orchard Cineleisure (8 Grange Road, Singapore 239695)."
    ]),
    (museum, friday, "Great Russell Street, London, WC1B 3DG", [
      "Hi Lena, see you on Friday in front of the British Museum in London Great Russell Street, "
        + "London, WC1B 3DG.",
      "Hi Lena, see you on Friday in front of the British Museum in London, Great Russell Street, "
        + "London, WC1B 3DG.",
      "Hi Lena, see you on Friday in front of the British Museum in London (Great Russell Street, "
        + "London WC1B 3DG)!",
      "Hi Lena, see you on Friday in front of the British Museum (Great Russell Street, London, "
        + "WC1B 3DG) in London."
    ]),
    (height, nil, "330 metres (1,083 feet) tall, or 330 meters", [
      "The tower is slightly shorter than the Eiffel Tower, which is 330 meters (1,083 feet).",
      "The tower is a bit shorter than the Eiffel Tower, which stands 330 meters "
        + "(1,083 feet) tall.",
      "The tower is a bit smaller than the Eiffel Tower, which is 330 metres tall.",
      "The tower is a bit shorter than the Eiffel Tower, which stands 330 metres tall.",
      "The tower is slightly shorter than the Eiffel Tower, which stands 330 meters tall."
    ])
  ]

  /// The drafts as they were in the end, with the page the fact is from on the screen.
  @Test(arguments: drafts)
  func aRealDraftWithAFactFromThePageIsNoGuess(
    _ asking: String, _ start: String?, _ page: String, _ drafts: [String]
  ) {
    for draft in drafts {
      #expect(!Self.isGuessed(
        draft, asking: asking, start: start,
        references: [CommandReference(kind: .windowText, text: page)]
      ), "\(draft)")
      // As it was written, before the search had filled it.
      let gap = draft.replacingOccurrences(
        of: "8 Grange Road, Singapore 239695", with: "[look up: address]"
      ).replacing(#/Great Russell Street, London,? WC1B 3DG|330 met(?:re|er)s/#) { _ in
        "[look up: it]"
      }
      #expect(!Self.isGuessed(gap, asking: asking, start: start), "\(gap)")
    }
  }

  /// The two that a model wrote without a search.
  @Test func theRealFactsFromMemoryAreFound() {
    #expect(Self.isGuessed(
      "Hi Lena, see you on Friday in front of the British Museum, Great Russell Street, "
        + "London WC1B 3DG.", asking: Self.museum, start: Self.friday
    ))
    #expect(Self.isGuessed(
      "The tower is a bit smaller than the Eiffel Tower, which is 330 metres tall.",
      asking: Self.height
    ))
  }

  @Test func onlyATurnThatAsksForAFactIsLookedAt() {
    #expect(!Self.isGuessed("It is 330 metres tall.", asking: "say how tall it is"))
    #expect(!Self.isGuessed("It is 330 metres tall.", asking: Self.height, readAs: .content))
  }

  static let guesses: [(String, String)] = [
    // A number that was said excuses no other one.
    ("write to two friends and insert how tall the Eiffel Tower is",
     "Hi both, the Eiffel Tower is 330 metres tall."),
    ("we meet at seven tonight, insert the address of the shop on Fifth Avenue",
     "We meet at 7 tonight at 767 Fifth Avenue."),
    ("we meet at half past seven, insert the address of the shop on Fifth Avenue",
     "We meet at 7:30 pm at 767 Fifth Avenue."),
    ("we meet at seven tonight, insert the zip code of Beverly Hills",
     "We meet at 7 tonight. The zip code of Beverly Hills is 90210."),
    // "May" is no date, and a price no time.
    ("write that we may visit the zoo and insert the date of the marathon",
     "We may visit the zoo. The marathon is on 18 October 2026."),
    ("we meet at 7 pm, insert the ticket price of the museum",
     "We meet at 7 pm. A ticket costs $24.50."),
    ("the ticket is $12.50, insert the opening hours of the museum",
     "The ticket is $12.50. It opens at 10:00."),
    // Our own instructions have these numbers.
    ("insert the address of our office on Oxford Street", "Our office is at 3 Oxford Street."),
    ("insert how many terminals the airport has", "The airport has 2 terminals.")
  ]

  @Test(arguments: guesses)
  func whatNobodyGaveIsAGuess(_ asking: String, _ draft: String) {
    #expect(Self.isGuessed(draft, asking: asking), "\(draft)")
  }

  @Test(arguments: [
    ("it is on 5 May, insert the date", "It is on 2026-05-05."),
    ("it is on the fifth of May, insert the date", "It is on 5 May."),
    ("it is on 5 April, insert the date", "It is on 5 May.")
  ]) func aDateInMayIsOneInAnyForm(_ asking: String, _ draft: String) {
    #expect(!Self.isGuessed(draft, asking: asking), "\(draft)")
  }
}

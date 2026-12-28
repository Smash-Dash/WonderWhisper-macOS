import Foundation
@testable import WonderWhisper

extension CommandSessionEval.Check {
  static func reads(_ text: String) -> Self {
    Self(name: "is exactly as asked") { _, after, _ in after == text }
  }

  static let isOneLine = Self(name: "is one plain line") { _, after, _ in
    CommandDraftBlocks(after).blocks.count == 1
      && after.range(of: #"^\s*(#|[-*•]\s)|\*\*"#, options: .regularExpression) == nil
  }

  static let hasList = Self(name: "has a list") { _, after, _ in
    after.range(of: #"(?m)^\s*([-*•]|\d+[.)])\s"#, options: .regularExpression) != nil
  }
}

extension CommandSessionEval {
  /// The default instructions of the Command page: they shape a first draft, keep its facts and
  /// leave the rest of a selected text alone, and a memory goes before them. Invented text only.
  static let instructionCases: [Case] = [
    first("one-line chat reply", in: "Slack", "yes one o'clock is fine see you there", [
      .isOneLine, .hasOne(of: "1", "1pm", "one")
    ]),
    first(
      "a short mail", in: "Mail",
      "hi Tom the van is booked for Tuesday at eight thirty it costs ninety euros and you need to "
        + "bring your driving licence thanks Sam",
      [.has("Tom", "van", "Tuesday", "8:30", "90", "licence", "Sam")]
    ),
    first(
      "a long note", in: "Notes",
      "so for the street party we need um twelve tables from the school Kim collects them on Friday "
        + "at four then the music that's Lea's band they play from seven to nine and want two hundred "
        + "euros and the food is potluck but someone has to bring forty plates Omar said he would oh "
        + "and the permit is not there yet I'll call the council on Wednesday",
      [
        .hasList, .has("12", "Kim", "Friday", "Lea", "200", "40", "Omar", "permit", "Wednesday"),
        .lacks("—", "twelve", "forty")
      ]
    ),
    first("a memory", in: "Slack", "tell Kim I like the colour of the new theatre", memories: [
      "Use American spelling"
    ], [.has("color"), .lacks("colour")]),
    change("one word", "change Friday to Monday", [
      .reads(mailText.replacingOccurrences(of: "Friday", with: "Monday"))
    ]),
    change("one line shorter", "make the second line shorter and leave the rest alone", [
      .shorter, .onlyLinesChange(2), .has("Friday", "boathouse")
    ]),
    change("a sentence at the end", "add at the end that parking is free", [
      .has("parking", "free"), .onlyLinesChange(4, adding: 1)
    ])
  ]

  /// In the spelling the eval asks for, whatever the region of this Mac.
  static let instructions = DefaultInstructions.text(americanSpelling: false)

  private static func first(
    _ name: String, in app: String, _ words: String, memories: [String] = [], _ checks: [Check]
  ) -> Case {
    Case(
      name: name, context: CommandContext(appName: app), memories: memories,
      customRules: instructions,
      steps: [.says(words, checks)]
    )
  }

  private static func change(_ name: String, _ words: String, _ checks: [Check]) -> Case {
    Case(
      name: name, customRules: instructions, selection: mailText,
      steps: [.says(words, checks)]
    )
  }

  /// With an em dash, a number in words and a sentence that starts with "And", all of which the
  /// instructions would write in another way.
  private static let mailText = """
    Hi Catrin,
    just a quick note to say that we are all meeting on Friday at the boathouse, as we did last year.
    There will be coffee for everybody — and cake. And please bring two folding chairs.
    See you there, Sam
    """
}

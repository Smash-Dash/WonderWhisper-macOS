import Foundation
import Testing
@testable import WonderWhisper

/// Which screen terms go with a transcript: the ones it says first, then a few others, and
/// never one that belongs to another number or that nobody said and the refiner rejected.
struct ScreenContextTermSelectorTests {
  private typealias Harness = DictationReplayHarness

  /// Names no transcript here says, ranked above everything else.
  private static let others = [
    "Bartholomew", "Quarrystone", "Umberline", "Fennimore", "Glasswing", "Larkspur",
    "Pennywhistle", "Rosalind", "Vandermolen", "Zdenka"
  ]

  private func select(
    _ terms: [String], candidates: [String] = [], for transcript: String
  ) -> [String] {
    ScreenContextTermSelector.select(
      from: ScreenContextPreprocessingResult(
        terms: terms, method: .localKeywords, candidates: candidates
      ),
      transcript: transcript
    )
  }

  // MARK: - What counts as said

  @Test(arguments: [
    ("p95", "the p ninety five is high"),
    ("utf16", "use utf sixteen offsets"),
    ("Qwen3", "run it on quen three"),
    ("OAuth2", "add o auth two"),
    ("snake_case_var", "rename snake underscore case underscore var"),
    ("package.json", "open package dot json"),
    ("StreamParser.swift", "look at the stream parser file"),
    ("LLM", "ask the l l m"),
    ("PgBouncer", "restart pg bouncer"),
    ("Kintsugi", "send the kinsugi frames"),
    ("Kubernetes", "the cooper netties cluster"),
    ("Siobhan", "thanks shivon"),
    ("Saoirse", "thanks sur sha"),
    ("Xiomara", "see oh marra can you look"),
    ("José", "ask jose about it"),
    ("O'Dowd", "forward it to odowd"),
    ("東京", "明日東京に行きます")
  ])
  func aTermTheTranscriptSaysComesFirst(term: String, transcript: String) {
    // Last on the screen and outside the best terms: only the transcript can bring it in.
    let sent = select(Self.others, candidates: Self.others + [term], for: transcript)
    #expect(sent.first == term, "\(sent)")
  }

  @Test func anotherNumberIsAnotherThing() {
    for (term, transcript) in [
      ("GPT-4o", "use gpt five o"), ("Phase 12", "start phase thirteen"),
      ("ORB-1187", "close orb eleven eighty eight"), ("Phase 11", "start phase one"),
      ("Release 1", "ship release eleven")
    ] {
      #expect(!select(Self.others, candidates: [term], for: transcript).contains(term), "\(term)")
    }
  }

  @Test func bothSpellingsOfALookalikeNameAreOffered() {
    let sent = select(Self.others + ["Groq", "Grok"], for: "send it to grok")
    #expect(sent.prefix(2) == ["Grok", "Groq"], "\(sent)")
  }

  @Test func ordinaryWordsAreNotMisheardNames() {
    let sent = select(
      Self.others, candidates: ["Theo", "Wanda", "Anders", "Halle"],
      for: "then we want them and have the other half with their help"
    )
    #expect(sent == Array(Self.others.prefix(8)), "\(sent)")
  }

  @Test func aPhraseIsCutToThePartThatWasSaid() {
    let sent = select(
      Self.others, candidates: ["Labels Weather Meridian Cutover Cycle"],
      for: "is the meridian cut over ready"
    )
    #expect(sent.first == "Meridian Cutover", "\(sent)")
  }

  @Test func aFullNameSaidInPartIsSentWhole() {
    let sent = select(
      Self.others, candidates: ["Ruaridh McAllister"], for: "ask rory mcalister"
    )
    #expect(sent.first == "Ruaridh McAllister", "\(sent)")
  }

  // MARK: - The quota and the limits

  @Test func aFewUnsaidTermsStayForNamesHeardTooDifferently() {
    let sent = select(Self.others, for: "nothing on screen")
    #expect(sent == Array(Self.others.prefix(ScreenContextTermSelector.unmatchedQuota)))
    // Names go before units and codes, whatever their rank.
    #expect(select(["PM", "KB", "Wojciech"], for: "ask voy check").first == "Wojciech")
  }

  @Test func aTermTheRefinerLeftOutIsOnlySentWhenItIsSaid() {
    let refined = ScreenContextPreprocessingResult(
      terms: ["Tamsin Okafor"], method: .appleIntelligence,
      candidates: ["Tamsin Okafor", "Sidebar Toggle", "Velmora"]
    )
    #expect(ScreenContextTermSelector.select(from: refined, transcript: "good morning")
      == ["Tamsin Okafor"])
    #expect(ScreenContextTermSelector.select(from: refined, transcript: "open vel mora")
      == ["Velmora", "Tamsin Okafor"])
  }

  @Test func theLimitHoldsHoweverMuchIsSaid() {
    let names = (0..<60).map { "\(["Bram", "Dorn", "Feld", "Kest", "Lund"][$0 % 5])\($0 + 10)" }
    let everything = names.joined(separator: " ")
    for count in [1, 5, 12, 60] {
      let sent = select(Array(names.prefix(count)), candidates: names, for: everything)
      #expect(sent.count <= ScreenContextTermSelector.termLimit)
      #expect(Set(sent).count == sent.count)
    }
    // One word that resembles half the screen does not take every place.
    let alike = ["Marta", "Marten", "Martha", "Martin", "Marina", "Martina"]
    let sent = select(Self.others, candidates: alike, for: "ask marta")
    #expect(sent.filter(alike.contains).count <= 3, "\(sent)")
  }

  @Test func theOlderGoldenSetKeepsEveryScreenTermItNeeds() {
    for item in GoldenTranscriptSet.cases where !item.screenTerms.isEmpty {
      let sent = select(item.screenTerms, for: item.spoken).joined(separator: ", ")
      let onScreen = item.screenTerms.joined(separator: ", ")
      for spelling in item.mustSpell where onScreen.contains(spelling) {
        #expect(sent.contains(spelling), "\(item.id): \(spelling) not in \(sent)")
      }
    }
  }

  // MARK: - In a dictation

  /// The live prompt gets the selection; History keeps the rest of the window's best terms, and
  /// Reprocess chooses from them again for the new transcript.
  @Test func theLivePromptAndReprocessBothSelect() async throws {
    let filler = ["Mill", "Row", "Bay", "End"].flatMap { place in
      Self.others.map { "\($0) \(place)" }
    }
    var script = Harness.Script()
    script.keepsHistory = true
    script.transcript = "ask shivon about it"
    script.llmAnswer = "Ask Siobhan about it."
    script.screen.enabled = true
    script.screen.terms = filler + ["Siobhan", "Velmora"]
    script.delays.asr = 0.15
    let harness = try await Harness.make(script, pace: .real)
    defer { harness.cleanUp() }

    await harness.dictate()
    let live = try Self.sentTerms(harness.chat.userMessages.first?.first)
    #expect(live.first == "Siobhan")
    #expect(!live.contains("Velmora"))
    #expect(live.count <= ScreenContextTermSelector.termLimit)

    let saved = try #require(await harness.newestHistoryEntry())
    let kept = try #require(saved.screenContext).components(separatedBy: ", ")
    #expect(Array(kept.prefix(live.count)) == live)
    #expect(Set(kept) == Set(filler + ["Siobhan", "Velmora"]))

    harness.transcriber.setReply("ask vel mora about it")
    await harness.controller.reprocess(entry: saved, userPrompt: "")
    let again = try Self.sentTerms(harness.chat.userMessages.last?.first)
    #expect(again.first == "Velmora")
    #expect(again.count <= ScreenContextTermSelector.termLimit)
  }

  private static func sentTerms(_ message: String?) throws -> [String] {
    let parts = try #require(message).components(separatedBy: "SCREEN_CONTEXT_TERMS>")
    try #require(parts.count == 3)
    return parts[1].dropLast(2).trimmingCharacters(in: .whitespacesAndNewlines)
      .components(separatedBy: ", ")
  }
}

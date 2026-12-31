import Foundation
import Testing
@testable import WonderWhisper

/// From the library's JSON to text: events, the live transcript, and speech it left out.
struct TinyASRTranscriptTests {
  // MARK: - Events

  @Test func everyKindOfEventIsRead() throws {
    let events = try TinyASREvent.parse("""
      [{"type":"partial","open":[{"text":"Send","start":0.5,"end":0.7}],
        "tail":[{"text":"the","start":0.7,"end":0.8}]},
       {"type":"eou","p":0.93,"t":2.1},
       {"type":"commit","words":[{"text":"Send","start":0.5,"end":0.7}]},
       {"type":"replace","words":[{"text":"Send","start":0.5,"end":0.7},
        {"text":"\\n\\n","start":0.7,"end":0.7,"join":true}]},
       {"type":"something new","words":[]}]
      """)
    let send = TinyASRWord("Send", start: 0.5, end: 0.7)
    #expect(events == [
      .partial([send, TinyASRWord("the", start: 0.7, end: 0.8)]),
      .endOfUtterance(probability: 0.93),
      .commit([send]),
      .replace([send, TinyASRWord("\n\n", start: 0.7, end: 0.7, joinsPrevious: true)])
    ])
    #expect(try TinyASREvent.parse("[]").isEmpty)
  }

  /// The decoder's own error would quote the text it stumbled over.
  @Test(arguments: ["", "{", "[{\"type\":1}]", "[{\"type\":\"commit\",\"words\":[{\"secret\":1}]}]"])
  func unreadableAnswersFailWithoutQuotingThem(json: String) {
    #expect(throws: TinyASRError.badOutput) { try TinyASREvent.parse(json) }
    #expect(throws: TinyASRError.badOutput) { try TinyASRWord.parse("[\(json)") }
  }

  private func words(_ text: String) -> [TinyASRWord] {
    text.split(separator: " ").map { TinyASRWord(String($0)) }
  }

  @Test func partialsAreReplacedCommitsStayAndTheLastPassWins() {
    var transcript = TinyASRTranscript()
    func text(_ event: TinyASREvent) -> String {
      transcript.apply([event])
      return TinyASRTranscript.text(of: transcript.words)
    }
    #expect(text(.partial(words("send"))) == "send")
    #expect(text(.partial(words("Send the"))) == "Send the")
    #expect(text(.endOfUtterance(probability: 0.2)) == "Send the")
    transcript.apply([.commit(words("Send the draft.")), .partial([])])
    #expect(text(.partial(words("Thanks"))) == "Send the draft. Thanks")
    transcript.apply([.commit(words("Thanks.")), .partial([])])
    let paragraphs = words("Send the draft.")
      + [TinyASRWord("\n\n", joinsPrevious: true), TinyASRWord("Thanks.", joinsPrevious: true)]
    #expect(text(.replace(paragraphs)) == "Send the draft.\n\nThanks.")
  }

  @Test func wordsAreJoinedAsTheLanguageWritesThem() {
    #expect(TinyASRTranscript.text(of: []) == "")
    let japanese = ["今日", "は", "。"].map { TinyASRWord($0, joinsPrevious: true) } + words("明日")
    #expect(TinyASRTranscript.text(of: japanese) == "今日は。明日")
  }

  /// The library ends speech it takes for unfinished with "...", a short "Yes" included.
  @Test func theDotsForUnfinishedSpeechAreLeftOutAtTheEndOnly() {
    #expect(TinyASRTranscript.finalText(of: words("Yes...")) == "Yes")
    #expect(TinyASRTranscript.finalText(of: words("Well... yes.")) == "Well... yes.")
  }

  // MARK: - Bias

  @Test func termsAreKeptApartAndEmptyOnesLeftOut() {
    let bias = TinyASRBias(vocabulary: ["Wonder Whisper", " ", "Priya\nShah"], screenTerms: ["Q3"])
    #expect(bias.title == "Wonder Whisper · Priya Shah")
    #expect(bias.caption == "Q3" && !bias.isEmpty)
    #expect(TinyASRBias(vocabulary: [""]).isEmpty && TinyASRBias.none.title == nil)
  }

  // MARK: - Speech without words

  /// Quiet, 2 s of sound, quiet, 2 s of sound, quiet: sound at 1 to 3 and 5 to 7 seconds.
  private static let twoSentences: [Float] = {
    let quiet = DictationAudioFixtures.sine(seconds: 1, rmsDBFS: -70)
    let sound = DictationAudioFixtures.sine(seconds: 2, rmsDBFS: -22)
    return quiet + sound + quiet + quiet + sound + quiet
  }()

  private let first = TinyASRWord("First.", start: 1, end: 3)
  private let second = TinyASRWord("Second.", start: 5, end: 7)

  @Test func onlySoundThatNoWordCoversIsMissed() throws {
    let audio = Self.twoSentences
    #expect(TinyASRCoverage.missedSpans(in: audio, words: [first, second]).isEmpty)
    let begin = try #require(TinyASRCoverage.missedSpans(in: audio, words: [second]).first)
    #expect(begin.index == 0 && begin.samples.lowerBound == 0)
    let end = try #require(TinyASRCoverage.missedSpans(in: audio, words: [first]).first)
    #expect(end.index == 1 && end.samples == 48_000..<audio.count)
    #expect(TinyASRCoverage.missedSpans(in: audio, words: []).count == 1)
    // A line break has no sound of its own.
    let broken = [first, TinyASRWord("\n\n", start: 3, end: 7, joinsPrevious: true)]
    #expect(TinyASRCoverage.missedSpans(in: audio, words: broken).map(\.index) == [2])
  }

  @Test func silenceNoiseAndShortSoundsAreNotMissedSpeech() {
    let quiet = DictationAudioFixtures.sine(seconds: 3, rmsDBFS: -70)
    let click = DictationAudioFixtures.sine(seconds: 0.3, rmsDBFS: -22)
    for audio in [[], [0.1], DictationAudioFixtures.silence(seconds: 3), quiet, quiet + click + quiet] {
      #expect(TinyASRCoverage.missedSpans(in: audio, words: []).isEmpty, "\(audio.count) samples")
    }
  }

  /// Hardly any of the recording is background: only what follows the last word.
  @Test(arguments: [1.5, 4, 20])
  func evenSpeechWithoutPausesIsNotTakenForTheRoom(seconds: Double) {
    let speech = DictationAudioFixtures.sine(seconds: seconds, rmsDBFS: -22)
    for background in [-70.0, -45] {
      let audio = speech + DictationAudioFixtures.sine(seconds: 0.2, rmsDBFS: background)
      #expect(TinyASRCoverage.missedSpans(in: audio, words: []).map(\.samples) == [0..<audio.count])
      let covered = TinyASRWord("All.", start: 0, end: seconds)
      #expect(TinyASRCoverage.missedSpans(in: audio, words: [covered]).isEmpty)
    }
    // A steady noise has no such quiet moment, however loud it is.
    #expect(TinyASRCoverage.missedSpans(in: speech, words: []).isEmpty)
  }

  @Test func missedSpeechIsDecodedByItselfAndPutInItsPlace() throws {
    var asked: [(count: Int, isGreedy: Bool)] = []
    let result = try TinyASRRepair.fill([second], samples: Self.twoSentences) { part, isGreedy in
      asked.append((part.count, isGreedy))
      // Blank until the third way, which puts 0.6 s of silence ahead.
      return asked.count < 3 ? [] : [TinyASRWord("First...", start: 1.6, end: 3.6)]
    }
    #expect(result.repaired == 1)
    #expect(result.words.map(\.text) == ["First.", "Second."], "more was said, so no dots")
    let start = try #require(result.words.first?.start)
    #expect(abs(start - 1) < 0.001, "on the clock of the whole recording")
    #expect(asked.map(\.isGreedy) == [false, true, false])
    #expect(asked[2].count == asked[0].count + 9_600)
  }

  @Test func soundThatStaysBlankChangesNothingAndErrorsPassThrough() throws {
    var tries = 0
    let result = try TinyASRRepair.fill([first], samples: Self.twoSentences) { _, _ in
      tries += 1
      return []
    }
    #expect(result.words == [first] && result.repaired == 0 && tries == 5)
    #expect(throws: CancellationError.self) {
      try TinyASRRepair.fill([], samples: Self.twoSentences) { _, _ in throw CancellationError() }
    }
  }
}

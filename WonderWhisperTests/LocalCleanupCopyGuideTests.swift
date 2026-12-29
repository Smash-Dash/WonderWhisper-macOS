import Testing
@testable import WonderWhisper

/// The words guessed ahead from the dictation. A wrong guess costs time and never changes an
/// answer; these keep the guesses good.
struct LocalCleanupCopyGuideTests {
  private static let words = ["we", "need", "um", "nine", "chairs", "and", "a", "table"]

  /// One token for each word: its place, and 100 more at the start of a sentence.
  private func guide() -> LocalCleanupCopyGuide {
    LocalCleanupCopyGuide(source: Self.words.enumerated().map {
      .init(token: $0, word: $1, sentenceStart: 100 + $0, lineStart: 200 + $0)
    })
  }

  @Test func theAnswerIsExpectedToGoOnAsItWasSaid() {
    var guide = guide()
    #expect(guide.guess(3) == [200, 1, 2])
    guide.follow(token: 200, text: "We")
    #expect(guide.guess(3) == [1, 2, 3])
    guide.follow(token: 1, text: " need")
    // "um" is left out by the answer: the place moves on.
    guide.follow(token: 3, text: " nine")
    #expect(guide.guess(9) == [4, 5, 6, 7])
  }

  @Test func aNewSentenceStartsWithACapital() {
    var guide = guide()
    guide.follow(token: 4, text: " chairs")
    guide.follow(token: 9, text: ".")
    #expect(guide.guess(2) == [105, 6])
    guide.follow(token: 10, text: "\n")
    #expect(guide.guess(2) == [205, 6])
  }

  @Test func afterAWordThatWasNotSaidNothingIsGuessed() {
    var guide = guide()
    guide.follow(token: 0, text: "We")
    guide.follow(token: 50, text: " require")
    #expect(guide.guess(3).isEmpty)
    guide.follow(token: 3, text: " nine")
    #expect(guide.guess(1) == [4])
  }

  @Test func afterTwoWrongGuessesAWordHasToMatchFirst() {
    var guide = guide()
    guide.follow(token: 0, text: "We")
    guide.noteGuess(right: 0)
    #expect(!guide.guess(2).isEmpty)
    guide.noteGuess(right: 0)
    #expect(guide.guess(2).isEmpty)
    guide.follow(token: 1, text: " need")
    #expect(!guide.guess(2).isEmpty)
  }
}

import Foundation
import Testing
@testable import WonderWhisper

struct CommandLockTests {
  @Test func wordsAreFoundAsWritten() {
    func count(_ phrase: String, _ text: String) -> Int {
      CommandLockedPhrase.ranges(of: phrase, in: text).count
    }
    #expect(count("slate", "Slate is not slate.") == 1)
    #expect(count("cat", "The cat in the category.") == 1)
    #expect(count("cat", "category") == 1)
    #expect(count("Acme Ltd", "Acme Ltd pays Acme Ltd.") == 2)
    #expect(count("aa", "aaaa") == 3)
    #expect(count("世界", "你好世界。") == 1)
    #expect(count("", "x") == 0)
    // One letter as two characters looks the same and is not.
    #expect(count("caf\u{E9}", "cafe\u{301}") == 0)
    #expect(count("cafe", "cafe\u{301}") == 0)
    #expect(count("👩", "👩‍💻") == 0)
    #expect(count("👍", "👍🏽") == 0)
    #expect(count("👩‍💻", "a 👩‍💻 b") == 1)
  }

  @Test func everyPlaceHasToStay() {
    func kept(_ phrase: String, _ old: String, _ new: String) -> Bool {
      CommandLockedPhrase.isKept(phrase, from: old, to: new)
    }
    #expect(kept("Monday", "On Monday or Monday.", "Monday, or on Monday"))
    #expect(!kept("Monday", "On Monday or Monday.", "On Monday."))
    #expect(!kept("cat", "The cat.", "The category."))
    #expect(!kept("Best,\nSam", "Hi\n\nBest,\nSam", "Hi\n\nBest, Sam"))
    #expect(kept("gone", "not here", "nor here"))
  }

  @Test func onlyTheUsersOwnWordsAskToKeep() {
    func asks(_ said: String, _ phrase: String = "before the film") -> Bool {
      CommandSpokenCue(said).asksToKeep(phrase)
    }
    for said in [
      "don't change before the film", "Don’t change this phrase.", "do not touch the second paragraph",
      "make it shorter, but leave the first line as it is", "Keep the words \"before the film\".",
      "lock before the film", "before the film has to stay, make the rest formal",
      "shorter without changing the second paragraph"
    ] { #expect(asks(said), "\(said)") }
    for said in [
      "make it shorter", "keep it short", "leave a line for the date", "before the film", "",
      "keep the film"
    ] { #expect(!asks(said), "\(said)") }
  }

  @Test func theRestStaysUntilALaterTurnSaysOtherwise() {
    let first = "change paragraph 2 and leave the rest alone"
    for later in ["never mind, rewrite the whole thing", "Never mind.", "no, forget that",
                  "make all of it shorter", "start over", "rewrite everything", "make the entire email formal",
                  "don't worry, okay, translate the whole text"] {
      #expect(!CommandSpokenCue(turns: [first, later]).protectsTheRest, "\(later)")
    }
    for later in ["make it a question", "shorter", "but don't rewrite the whole thing", "not the whole text",
                  "say never mind the weather", "rewrite the whole paragraph", "change everything in it",
                  "say it will not be the whole text"] {
      #expect(CommandSpokenCue(turns: [first, later]).protectsTheRest, "\(later)")
    }
    // The last word counts, also within one turn.
    #expect(CommandSpokenCue(turns: ["rewrite the whole thing", first]).protectsTheRest)
    #expect(CommandSpokenCue("rewrite the whole text of 2 but leave the rest alone").protectsTheRest)
  }

  @Test func onlyTheUsersOwnWordsLetGo() {
    for said in ["you can change it now", "Okay, you may change that.", "unlock before the film",
                 "you don't need to keep that any more"] {
      #expect(CommandSpokenCue(said).allowsChange, "\(said)")
    }
    for said in ["make it shorter", "you can't change it", "you cannot change it", "change the date",
                 "you need to keep that"] {
      #expect(!CommandSpokenCue(said).allowsChange, "\(said)")
    }
  }

  @Test func leavingTheRestAloneIsHeard() {
    for said in ["fix the date and leave the rest alone", "Don't touch the rest!",
                 "only change the second paragraph", "change nothing else", "keep the rest as it is",
                 "make 2 shorter without changing anything else"] {
      #expect(CommandSpokenCue(said).protectsTheRest, "\(said)")
    }
    for said in ["make it shorter", "keep the greeting short and make the rest formal",
                 "leave the rest to me", "make everything else shorter", "keep the rest short",
                 "only change the tone", "change only the spelling please"] {
      #expect(!CommandSpokenCue(said).protectsTheRest, "\(said)")
    }
  }
}

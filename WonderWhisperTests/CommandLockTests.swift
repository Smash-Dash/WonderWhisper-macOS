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

/// How locks live in a session.
struct CommandSessionLockTests {
  private typealias Base = CommandSessionTests

  private static func answer(
    _ draft: String, reading: CommandReading = .instruction, locks: [String] = [],
    releases: [String] = [], ticket: CommandTicket, in session: inout CommandSession
  ) {
    check(session.receiveAnswer(
      CommandAnswer(reading: reading, draft: draft, locks: locks, releases: releases),
      ticket: ticket
    ))
  }

  /// "One two." with "two" locked by its second turn, which changed nothing else.
  private static func locked(_ draft: String = "One two.") throws -> CommandSession {
    var session = try Base.written("One two.")
    let ticket = try Base.say("don't change two", in: &session)
    answer(draft, locks: ["two"], ticket: ticket, in: &session)
    return session
  }

  @Test func lockHoldsForEveryLaterRequest() throws {
    var session = try Self.locked()
    #expect(session.lockedPhrases == ["two"])
    let ticket = try Base.say("shorter", in: &session)
    #expect(session.exchanges.last?.locks == ["two"])
    Self.answer("two", ticket: ticket, in: &session)
    #expect(session.lockedPhrases == ["two"])
    _ = try Base.say("longer", in: &session)
    #expect(session.exchanges.last?.locks == ["two"])
  }

  @Test func lockCanBeTakenOffInThePanelAtRest() throws {
    var session = try Self.locked()
    _ = session.beginTurn()
    session.unlock("two")
    #expect(session.lockedPhrases == ["two"])
    session.cancelRecording()
    session.unlock("two")
    #expect(session.lockedPhrases.isEmpty)
    _ = try Base.say("shorter", in: &session)
    #expect(session.exchanges.last?.locks == [])
  }

  @Test func spokenReleaseEndsTheLockAndItCanBeSetAgain() throws {
    var session = try Self.locked()
    var ticket = try Base.say("you can change it now", in: &session)
    Self.answer("One 2.", releases: ["two"], ticket: ticket, in: &session)
    #expect(session.lockedPhrases.isEmpty)
    session.undo()
    // Back at the draft before the change. What was said about the lock holds there too.
    #expect(session.draft == "One two.")
    #expect(session.lockedPhrases.isEmpty)
    ticket = try Base.say("lock two again", in: &session)
    Self.answer("One two.", locks: ["two"], ticket: ticket, in: &session)
    #expect(session.lockedPhrases == ["two"])
  }

  @Test func aLockHoldsInEveryDraftUnlessItWasAllTheTurnDid() throws {
    var changed = try Self.locked("Just two.")
    changed.undo()
    #expect(changed.draft == "One two.")
    #expect(changed.lockedPhrases == ["two"])

    var only = try Self.locked()
    only.undo()
    #expect(only.lockedPhrases.isEmpty)
    only.redo()
    #expect(only.lockedPhrases == ["two"])
  }

  @Test func handEditOfLockedWordsWinsAndUndoBringsThemBack() throws {
    var session = try Self.locked()
    session.edit("One 2.")
    #expect(session.lockedPhrases.isEmpty)
    _ = try Base.say("shorter", in: &session)
    #expect(session.exchanges.last?.locks == [])
    session.stopWriting()
    session.undo()
    #expect(session.lockedPhrases == ["two"])
  }

  @Test func wordsUsedAsTextLockNothing() throws {
    var session = try Self.locked()
    var ticket = try need(session.flipReading())
    // The request that reads them as text does not carry the lock they made.
    #expect(session.exchanges.last?.locks == [])
    Self.answer("One two. Don't change two.", reading: .content, ticket: ticket, in: &session)
    #expect(session.lockedPhrases.isEmpty)
    ticket = try need(session.flipReading())
    Self.answer("One two.", locks: ["two"], ticket: ticket, in: &session)
    #expect(session.lockedPhrases == ["two"])
  }

  @Test func releaseReadAsTextIsNoRelease() throws {
    var session = try Self.locked()
    var ticket = try Base.say("you can change two now", in: &session)
    Self.answer("One 2.", releases: ["two"], ticket: ticket, in: &session)
    ticket = try need(session.flipReading())
    #expect(session.exchanges.last?.locks == ["two"])
    Self.answer("One two. You can change two now.", reading: .content, ticket: ticket, in: &session)
    #expect(session.lockedPhrases == ["two"])
  }

  @Test func closedSessionReopensWithItsLocks() throws {
    var session = try Self.locked()
    session.close()
    check(session.reopen())
    #expect(session.lockedPhrases == ["two"])
  }

  @Test func refusedAnswerKeepsDraftWordsAndWhatWasAskedToBeKept() throws {
    var session = try Base.written("One two.")
    let ticket = try Base.say("don't change two and make it shorter", in: &session)
    session.refuseAnswer(.brokenLock(["two"], asked: ["two"]), ticket: ticket)
    #expect(session.state == .failed(.lock(["two"])))
    #expect(session.draft == "One two.")
    #expect(session.versions.count == 1)
    #expect(session.lockedPhrases == ["two"])
    #expect(session.canRetry && session.canPaste && session.canEdit)
    // "Try again" after the lock is off asks for the same words without it.
    session.unlock("two")
    let again = try need(session.retry())
    #expect(session.exchanges.last?.locks == [])
    #expect(session.exchanges.last?.spoken.map(\.transcript) == ["don't change two and make it shorter"])
    Self.answer("One.", ticket: again, in: &session)
    #expect(session.state == .ready)
  }

  @Test func refusedAnswerTellsTheNextRequestWhy() throws {
    var session = try Base.written("One two.")
    var ticket = try Base.say("shorter", in: &session)
    session.refuseAnswer(.unusable, ticket: ticket)
    #expect(session.state == .failed(.writing))
    ticket = try need(session.retry())
    #expect(session.exchanges.last?.hint == .wholeText)
    // A failed connection does not lose it.
    session.writingFailed(ticket: ticket)
    ticket = try need(session.retry())
    #expect(session.exchanges.last?.hint == .wholeText)
    session.refuseAnswer(.outsideScope, ticket: ticket)
    #expect(session.state == .failed(.outsideScope))
    ticket = try need(session.retry())
    #expect(session.exchanges.last?.hint == .onlyEdits)
    Self.answer("One.", ticket: ticket, in: &session)
    _ = try Base.say("longer", in: &session)
    #expect(session.exchanges.last?.hint == nil)
  }

  @Test func aTurnIsAskedForAgainOnceWithoutTheUser() throws {
    var session = try Base.written("One two.")
    var ticket = try Base.say("shorter", in: &session)
    session.receivePartial("One", ticket: ticket)
    var allowed = [session.writeAgain(ticket: ticket)]
    #expect(session.state == .writing)
    #expect(session.partial == "One")
    allowed.append(session.writeAgain(ticket: ticket))
    session.refuseAnswer(.unusable, ticket: ticket)
    let old = ticket
    ticket = try need(session.retry())
    allowed.append(session.writeAgain(ticket: ticket))
    Self.answer("One.", ticket: ticket, in: &session)
    ticket = try Base.say("longer", in: &session)
    allowed.append(session.writeAgain(ticket: old))
    allowed.append(session.writeAgain(ticket: ticket))
    // The first time, the second, after "Try again", for an old turn, for the next one.
    #expect(allowed == [true, false, false, false, true])
  }

  @Test func lateRefusalChangesNothing() throws {
    var session = try Base.written("One two.")
    let old = try Base.say("shorter", in: &session)
    session.stopWriting()
    session.refuseAnswer(.brokenLock(["two"], asked: ["two"]), ticket: old)
    #expect(session.state == .failed(.stopped))
    #expect(session.lockedPhrases.isEmpty)
  }

  @Test func rereadThatIsRefusedLeavesTheFirstReading() throws {
    var session = try Self.locked("Just two.")
    let ticket = try need(session.flipReading())
    session.refuseAnswer(.unusable, ticket: ticket)
    #expect(session.draft == "Just two.")
    #expect(session.canRetry)
    #expect(session.lockedPhrases == ["two"])
    session.undo()
    #expect(session.state == .ready)
    session.redo()
    #expect(session.state == .failed(.writing) && session.canRetry)
  }
}
